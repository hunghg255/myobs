//! The running pipeline behind the session: started by the first of Go
//! live and Record, stopped after the last, told of scene changes.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const backend = @import("backend.zig");
const Pipeline = @import("pipeline.zig").Pipeline;
const Plan = @import("plan.zig").Plan;
const Session = @import("session.zig").Session;
const DestState = @import("session.zig").DestState;

pub const Live = struct {
    gpa: std.mem.Allocator,
    io: Io,
    pipeline: ?*Pipeline = null,
    /// The plan last given, by its hash.
    plan_hash: u64 = 0,
    streaming: bool = false,
    recording: bool = false,

    pub fn deinit(l: *Live) void {
        if (l.pipeline) |p| p.destroy();
        l.pipeline = null;
    }

    fn ensure(l: *Live, cfg: t.Config, scene: ?*const t.Scene) !*Pipeline {
        if (l.pipeline) |p| return p;
        const plan = try Plan.build(l.gpa, cfg, scene, .main);
        defer plan.deinit(l.gpa);
        const p = try Pipeline.start(l.gpa, l.io, cfg, plan, .{ .ffmpeg = backend.ffmpeg_path, .fake = backend.fake_capture });
        l.pipeline = p;
        l.plan_hash = hashPlan(plan);
        return p;
    }

    fn release(l: *Live) void {
        if (l.streaming or l.recording) return;
        l.deinit();
    }

    /// Sends to every destination `Session.eligible` takes. Vertical
    /// destinations wait for the vertical canvas's port.
    pub fn startStreaming(l: *Live, cfg: t.Config, scene: ?*const t.Scene) !void {
        const p = try l.ensure(cfg, scene);
        l.streaming = true;
        errdefer l.stopStreaming();
        for (cfg.destinations) |d| if (Session.eligible(cfg, d) and d.canvas == .main) try p.addDestination(d);
    }

    pub fn stopStreaming(l: *Live) void {
        if (l.pipeline) |p| p.removeDestinations();
        l.streaming = false;
        l.release();
    }

    /// Records into the settings' folder, or the user's videos folder.
    pub fn startRecording(l: *Live, cfg: t.Config, scene: ?*const t.Scene, wall_s: i64) !void {
        const dir_path = if (cfg.output.record_dir.len > 0) cfg.output.record_dir else backend.videos_dir;
        if (dir_path.len == 0) return error.NoRecordFolder;
        try Io.Dir.cwd().createDirPath(l.io, dir_path);
        var dir = try Io.Dir.cwd().openDir(l.io, dir_path, .{});
        defer dir.close(l.io);
        var name_buf: [64]u8 = undefined;
        const name = try recordName(&name_buf, wall_s);
        const p = try l.ensure(cfg, scene);
        l.recording = true;
        errdefer l.stopRecording();
        try p.startRecording(dir, name);
    }

    pub fn stopRecording(l: *Live) void {
        if (l.pipeline) |p| p.stopRecording();
        l.recording = false;
        l.release();
    }

    /// Composites what the scene shows now, when it changed.
    pub fn update(l: *Live, cfg: t.Config, scene: ?*const t.Scene) void {
        const p = l.pipeline orelse return;
        const plan = Plan.build(l.gpa, cfg, scene, .main) catch return;
        defer plan.deinit(l.gpa);
        const h = hashPlan(plan);
        if (h == l.plan_hash) return;
        p.setPlan(plan) catch return;
        l.plan_hash = h;
    }

    pub fn status(l: *Live, id: u64) ?DestState {
        const p = l.pipeline orelse return null;
        return p.status(id);
    }
};

/// `myobs-2026-12-21_14-05-09.flv`, in UTC.
pub fn recordName(buf: []u8, wall_s: i64) ![]const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(wall_s, 0)) };
    const day = es.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "myobs-{d}-{d:0>2}-{d:0>2}_{d:0>2}-{d:0>2}-{d:0>2}.flv", .{
        day.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    });
}

fn hashPlan(p: Plan) u64 {
    var h: std.hash.Wyhash = .init(0);
    h.update(std.mem.asBytes(&[3]u32{ p.width, p.height, p.fps }));
    for (p.sources) |s| {
        h.update(std.mem.asBytes(&s.id));
        h.update(std.mem.asBytes(&[4]i64{ s.x, s.y, s.w, s.h }));
        h.update(std.mem.asBytes(&s.opacity));
        h.update(std.mem.asBytes(&s.crop));
        h.update(@tagName(s.kind));
        switch (s.kind) {
            .color => |c| h.update(std.mem.asBytes(&c.rgb)),
            .text => |x| {
                h.update(x.text);
                h.update(std.mem.asBytes(&x.rgb));
                h.update(std.mem.asBytes(&x.size));
            },
            .image => |x| h.update(x.path),
            .video => |x| h.update(x.path),
            .camera => |x| h.update(x.device_id),
            .window => |x| {
                h.update(std.mem.asBytes(&x.window_id));
                h.update(x.title);
            },
            .display => |x| h.update(std.mem.asBytes(&x.show_cursor)),
            else => {},
        }
    }
    return h.final();
}

test "recordings are named by the time" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("myobs-2026-12-21_14-05-09.flv", try recordName(&buf, 1797861909));
}
