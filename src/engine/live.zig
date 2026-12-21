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

/// One canvas's pipeline and the plan it was last given.
const Run = struct {
    pipeline: ?*Pipeline = null,
    plan_hash: u64 = 0,
    /// The scene on air: changing it runs the transition.
    scene_id: u64 = 0,
};

pub const Live = struct {
    gpa: std.mem.Allocator,
    io: Io,
    /// Indexed by `t.Canvas`: the main canvas, then the vertical one, each
    /// with its own encoder.
    runs: [2]Run = .{ .{}, .{} },
    streaming: bool = false,
    recording: bool = false,
    /// The meters: the main canvas's encoder measures the audio.
    levels: ?*@import("levels.zig").Levels = null,
    /// The audio the main encoder sends: what it started with, then the
    /// volumes and mutes `setAudio` changes where ffmpeg can.
    audio: t.AudioSettings = .{},
    /// What "Chat" sources show.
    chat: ?*@import("../chat/model.zig").Chat = null,
    alerts: ?*@import("../chat/alerts.zig").Queue = null,

    pub fn deinit(l: *Live) void {
        for (&l.runs) |*r| stop(r);
    }

    fn stop(r: *Run) void {
        if (r.pipeline) |p| p.destroy();
        r.* = .{};
    }

    pub fn pipeline(l: *Live, canvas: t.Canvas) ?*Pipeline {
        return l.runs[@intFromEnum(canvas)].pipeline;
    }

    fn ensure(l: *Live, cfg: t.Config, scene: ?*const t.Scene, canvas: t.Canvas) !*Pipeline {
        const r = &l.runs[@intFromEnum(canvas)];
        if (r.pipeline) |p| return p;
        const plan = try Plan.build(l.gpa, cfg, scene, canvas);
        defer plan.deinit(l.gpa);
        const p = try Pipeline.start(l.gpa, l.io, Plan.settings(cfg, canvas), plan, .{ .ffmpeg = backend.ffmpeg_path, .fake = backend.fake_capture, .levels = if (canvas == .main) l.levels else null, .live_volume = backend.capabilities.live_volume, .chat = l.chat, .alerts = l.alerts, .vaapi = backend.vaapi });
        if (canvas == .main) l.audio = cfg.audio;
        r.* = .{ .pipeline = p, .plan_hash = hashPlan(plan), .scene_id = if (scene) |sc| sc.id else 0 };
        return p;
    }

    /// Volumes and mutes from now on, on every running encoder that can
    /// change them. Devices and enabled inputs wait for the next start.
    pub fn setAudio(l: *Live, a: t.AudioSettings) void {
        for (l.runs) |r| if (r.pipeline) |p| p.setAudio(a);
        const main = l.runs[0].pipeline orelse return;
        if (!main.liveVolume()) return;
        l.audio.mic_volume = a.mic_volume;
        l.audio.mic_muted = a.mic_muted;
        l.audio.system_volume = a.system_volume;
        l.audio.system_muted = a.system_muted;
        l.audio.voice_processing = a.voice_processing;
    }

    /// Some encoder runs (it has the audio devices).
    pub fn active(l: *const Live) bool {
        return l.runs[0].pipeline != null or l.runs[1].pipeline != null;
    }

    /// Stops the pipelines nothing uses: the main one serves recording too.
    fn release(l: *Live) void {
        if (!l.streaming) stop(&l.runs[1]);
        if (!l.streaming and !l.recording) stop(&l.runs[0]);
    }

    /// Sends to every destination `Session.eligible` takes, each from its
    /// canvas. A canvas no destination uses is not encoded.
    pub fn startStreaming(l: *Live, cfg: t.Config, scene: ?*const t.Scene) !void {
        l.streaming = true;
        errdefer l.stopStreaming();
        for (cfg.destinations) |d| if (Session.eligible(cfg, d)) {
            const p = try l.ensure(cfg, scene, d.canvas);
            try p.addDestination(d);
        };
    }

    pub fn stopStreaming(l: *Live) void {
        for (&l.runs) |*r| if (r.pipeline) |p| p.removeDestinations();
        l.streaming = false;
        l.release();
    }

    /// Records the main canvas into the settings' folder, or the user's
    /// videos folder.
    pub fn startRecording(l: *Live, cfg: t.Config, scene: ?*const t.Scene, wall_s: i64) !void {
        const dir_path = if (cfg.output.record_dir.len > 0) cfg.output.record_dir else backend.videos_dir;
        if (dir_path.len == 0) return error.NoRecordFolder;
        try Io.Dir.cwd().createDirPath(l.io, dir_path);
        var dir = try Io.Dir.cwd().openDir(l.io, dir_path, .{});
        defer dir.close(l.io);
        var name_buf: [64]u8 = undefined;
        const name = try recordName(&name_buf, wall_s, cfg.output.record_format);
        const p = try l.ensure(cfg, scene, .main);
        l.recording = true;
        errdefer l.stopRecording();
        try p.startRecording(dir, name);
    }

    pub fn stopRecording(l: *Live) void {
        if (l.runs[0].pipeline) |p| p.stopRecording();
        l.recording = false;
        l.release();
    }

    /// Composites what the scene shows now on each canvas, where it changed.
    pub fn update(l: *Live, cfg: t.Config, scene: ?*const t.Scene) void {
        for (&l.runs, 0..) |*r, i| {
            const p = r.pipeline orelse continue;
            const plan = Plan.build(l.gpa, cfg, scene, @enumFromInt(i)) catch continue;
            defer plan.deinit(l.gpa);
            const h = hashPlan(plan);
            if (h == r.plan_hash) continue;
            const id = if (scene) |sc| sc.id else 0;
            p.setPlanWith(plan, if (id != r.scene_id) cfg.transition else .{ .kind = .cut }) catch continue;
            r.plan_hash = h;
            r.scene_id = id;
        }
    }

    pub fn status(l: *Live, id: u64) ?DestState {
        for (l.runs) |r| if (r.pipeline) |p| if (p.status(id)) |s| return s;
        return null;
    }
};

/// `myobs-2026-12-21_14-05-09.mp4`, in UTC.
pub fn recordName(buf: []u8, wall_s: i64, format: t.RecordFormat) ![]const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(wall_s, 0)) };
    const day = es.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "myobs-{d}-{d:0>2}-{d:0>2}_{d:0>2}-{d:0>2}-{d:0>2}.{t}", .{
        day.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(), format,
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
    try std.testing.expectEqualStrings("myobs-2026-12-21_14-05-09.mp4", try recordName(&buf, 1797861909, .mp4));
}

test "each canvas streams to its own destinations" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const ffmpeg = @import("ffmpeg.zig");
    const rtmp_server = @import("rtmp_server.zig");
    if (!ffmpeg.available(gpa, io, backend.ffmpeg_path)) return error.SkipZigTest;
    backend.fake_capture = true;
    defer backend.fake_capture = false;

    var servers: [2]rtmp_server.Server = .{ try .listen(io), try .listen(io) };
    defer for (&servers) |*s| s.deinit(io);
    var threads: [2]std.Thread = undefined;
    for (&servers, &threads) |*s, *th| th.* = try std.Thread.spawn(.{}, serveTest, .{ s, gpa, io });

    var sources = [_]t.Source{.{ .id = 1, .kind = .{ .display = .{} }, .w = 320, .h = 180 }};
    var scenes = [_]t.Scene{.{ .id = 1, .sources = &sources }};
    var urls: [2][64]u8 = undefined;
    var dests = [_]t.Destination{
        .{ .id = 1, .server = try std.fmt.bufPrint(&urls[0], "rtmp://127.0.0.1:{d}/live", .{servers[0].port()}), .key = "a" },
        .{ .id = 2, .server = try std.fmt.bufPrint(&urls[1], "rtmp://127.0.0.1:{d}/live", .{servers[1].port()}), .key = "b", .canvas = .vertical },
    };
    var cfg: t.Config = .{ .scenes = &scenes, .destinations = &dests };
    cfg.video = .{ .width = 320, .height = 180, .fps = 15 };
    cfg.vertical = .{ .enabled = true, .width = 180, .height = 320, .bitrate_kbps = 400 };
    cfg.output.encoder = .h264_software;
    cfg.output.video_bitrate_kbps = 500;

    var l: Live = .{ .gpa = gpa, .io = io };
    try l.startStreaming(cfg, &scenes[0]);
    var waited: u32 = 0;
    while (waited < 100 and (servers[0].counts.video.load(.monotonic) < 10 or servers[1].counts.video.load(.monotonic) < 10)) : (waited += 1) {
        try Io.sleep(io, .fromMilliseconds(100), .awake);
    }
    try std.testing.expect(l.pipeline(.vertical) != null);
    l.stopStreaming();
    try std.testing.expect(l.pipeline(.main) == null and l.pipeline(.vertical) == null);
    for (threads) |th| th.join();

    try std.testing.expectEqual(@as(u32, 320), servers[0].counts.width.load(.acquire));
    try std.testing.expectEqual(@as(u32, 180), servers[1].counts.width.load(.acquire));
    try std.testing.expectEqual(@as(u32, 320), servers[1].counts.height.load(.acquire));
    for (servers) |s| try std.testing.expect(s.counts.video.load(.monotonic) >= 10);
}

fn serveTest(s: *@import("rtmp_server.zig").Server, gpa: std.mem.Allocator, io: Io) void {
    s.serveOne(gpa, io) catch {};
}
