//! `myobs --selftest`: checks, without a window, that this machine can
//! stream and record, and prints one line per check. Exit code 0 when
//! every check passed (warnings allowed). The stream goes to a loopback
//! RTMP server with test patterns and tones, through the encoder chosen
//! in the settings, so a hardware encoder that fails shows here. After
//! midulive's `src/selftest.rs`.
const std = @import("std");
const Io = std.Io;
const t = @import("config/types.zig");
const ffmpeg = @import("engine/ffmpeg.zig");
const Pipeline = @import("engine/pipeline.zig").Pipeline;
const Plan = @import("engine/plan.zig").Plan;
const rtmp_server = @import("engine/rtmp_server.zig");

pub const Status = enum { ok, warn, fail };

pub const Report = struct {
    out: *Io.Writer,
    failed: u32 = 0,
    warned: u32 = 0,

    pub fn line(r: *Report, s: Status, name: []const u8, comptime fmt: []const u8, args: anytype) void {
        switch (s) {
            .ok => {},
            .warn => r.warned += 1,
            .fail => r.failed += 1,
        }
        const tag = switch (s) {
            .ok => "ok  ",
            .warn => "warn",
            .fail => "FAIL",
        };
        r.out.print("{s} {s}: " ++ fmt ++ "\n", .{ tag, name } ++ args) catch {};
        r.out.flush() catch {};
        std.log.info("selftest {s} {s}: " ++ fmt, .{ tag, name } ++ args);
    }
};

pub const Options = struct {
    ffmpeg: []const u8,
    /// The encoder and its options, from the settings.
    output: t.OutputSettings = .{},
    vaapi: bool = false,
    /// A folder to write the test recording into (deleted after).
    scratch: Io.Dir,
    /// How long the stream may take to start.
    timeout_ms: u32 = 15_000,
};

/// Runs every check; true when none failed.
pub fn run(gpa: std.mem.Allocator, io: Io, o: Options, out: *Io.Writer) bool {
    var r: Report = .{ .out = out };
    if (o.output.encoder == .h264_hardware and ffmpeg.Os.native() == .linux and !o.vaapi)
        r.line(.warn, "hardware encoder", "no VA-API device or h264_vaapi: libx264 encodes instead", .{});
    if (!checkFfmpeg(gpa, io, o.ffmpeg, &r)) {
        r.line(.fail, "stream", "skipped: no ffmpeg", .{});
    } else {
        if (ffmpeg.hasFilter(gpa, io, o.ffmpeg, "azmq"))
            r.line(.ok, "live volume", "ffmpeg has azmq", .{})
        else
            r.line(.warn, "live volume", "ffmpeg has no azmq: volume changes wait for the next start", .{});
        checkStream(gpa, io, o, &r) catch |e| r.line(.fail, "stream", "{t}", .{e});
    }
    checkCertificates(gpa, io, &r);
    checkFolder(io, o.scratch, &r);
    r.out.print("{d} failed, {d} warnings\n", .{ r.failed, r.warned }) catch {};
    r.out.flush() catch {};
    return r.failed == 0;
}

fn checkFfmpeg(gpa: std.mem.Allocator, io: Io, exe: []const u8, r: *Report) bool {
    const res = std.process.run(gpa, io, .{ .argv = &.{ exe, "-hide_banner", "-version" } }) catch |e| {
        r.line(.fail, "ffmpeg", "{s} does not run ({t}); install ffmpeg or set MYOBS_FFMPEG", .{ exe, e });
        return false;
    };
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    const first = std.mem.sliceTo(res.stdout, '\n');
    r.line(.ok, "ffmpeg", "{s}", .{first[0..@min(first.len, 80)]});
    return true;
}

fn serve(s: *rtmp_server.Server, gpa: std.mem.Allocator, io: Io) void {
    s.serveOne(gpa, io) catch {};
}

fn checkStream(gpa: std.mem.Allocator, io: Io, o: Options, r: *Report) !void {
    var server = try rtmp_server.Server.listen(io);
    defer server.deinit(io);
    const th = try std.Thread.spawn(.{}, serve, .{ &server, gpa, io });

    var sources = [_]t.Source{
        .{ .id = 1, .kind = .{ .color = .{ .rgb = 0x203040 } }, .w = 640, .h = 360 },
        .{ .id = 2, .kind = .{ .display = .{} }, .x = 40, .y = 20, .w = 320, .h = 180 },
    };
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 640, .height = 360, .fps = 30 };
    cfg.output = o.output;
    cfg.output.video_bitrate_kbps = 1500;
    cfg.output.keyframe_interval_sec = 1;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);

    const p = Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = o.ffmpeg, .fake = true, .vaapi = o.vaapi }) catch |e| {
        // Nothing will connect: let the server's accept go.
        wake(io, server.port());
        th.join();
        return e;
    };
    var url_buf: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "rtmp://127.0.0.1:{d}/live", .{server.port()});
    try p.addDestination(.{ .id = 1, .server = url, .key = "selftest" });
    const rec_name = "myobs-selftest.flv";
    const recording = if (p.startRecording(o.scratch, rec_name)) true else |_| false;

    const start = Io.Clock.awake.now(io);
    var waited: u32 = 0;
    while (server.counts.keyframes.load(.monotonic) < 2 and waited < o.timeout_ms) : (waited += 100) {
        try Io.sleep(io, .fromMilliseconds(100), .awake);
    }
    const ms = start.durationTo(Io.Clock.awake.now(io)).toMilliseconds();
    p.destroy();
    th.join();

    const c = &server.counts;
    const video = c.video.load(.monotonic);
    const audio = c.audio.load(.monotonic);
    if (!c.published.load(.acquire)) {
        r.line(.fail, "stream", "the encoder never reached the RTMP server; see the log", .{});
    } else if (c.keyframes.load(.monotonic) < 2) {
        r.line(.fail, "stream", "{d} video packets in {d} ms, too slow for {s}", .{ video, ms, encoderName(o) });
    } else {
        r.line(.ok, "stream", "{s}: {d} video and {d} audio packets in {d} ms", .{ encoderName(o), video, audio, ms });
        if (audio == 0) r.line(.fail, "audio", "no audio packets", .{});
    }
    if (!recording) return r.line(.fail, "recording", "could not open a file", .{});
    defer o.scratch.deleteFile(io, rec_name) catch {};
    const f = try o.scratch.openFile(io, rec_name, .{});
    defer f.close(io);
    const size = try f.length(io);
    if (size > 1000) r.line(.ok, "recording", "{d} KB of FLV", .{size / 1024}) else r.line(.fail, "recording", "the file is empty", .{});
}

/// The ffmpeg encoder the settings come to on this machine.
fn encoderName(o: Options) []const u8 {
    const plan: ffmpeg.EncoderPlan = .{ .width = 0, .height = 0, .fps = 0, .out = o.output, .audio = .{}, .os = ffmpeg.Os.native(), .vaapi = o.vaapi };
    return switch (ffmpeg.videoEncoder(plan)) {
        .x264 => "libx264",
        .vaapi => "h264_vaapi",
        .mf => "h264_mf",
    };
}

fn wake(io: Io, port: u16) void {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const s = addr.connect(io, .{ .mode = .stream }) catch return;
    s.close(io);
}

fn checkCertificates(gpa: std.mem.Allocator, io: Io, r: *Report) void {
    var b: std.crypto.Certificate.Bundle = .empty;
    defer b.deinit(gpa);
    b.rescan(gpa, io, Io.Clock.real.now(io)) catch |e| return r.line(.warn, "certificates", "none found ({t}): RTMPS destinations will fail", .{e});
    if (b.map.count() == 0) return r.line(.warn, "certificates", "none found: RTMPS destinations will fail", .{});
    r.line(.ok, "certificates", "{d} for RTMPS", .{b.map.count()});
}

fn checkFolder(io: Io, dir: Io.Dir, r: *Report) void {
    const name = "myobs-selftest.tmp";
    dir.writeFile(io, .{ .sub_path = name, .data = "ok" }) catch |e| return r.line(.fail, "settings folder", "not writable ({t})", .{e});
    dir.deleteFile(io, name) catch {};
    r.line(.ok, "settings folder", "writable", .{});
}

test "the selftest passes with ffmpeg" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    const ok = run(gpa, io, .{ .ffmpeg = exe, .output = .{ .encoder = .h264_software }, .scratch = tmp.dir }, &w);
    const text = w.buffered();
    if (!ok) std.debug.print("{s}", .{text});
    try std.testing.expect(ok);
    try std.testing.expect(std.mem.indexOf(u8, text, "ok   stream: libx264:") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "ok   recording:") != null);
    // The recording was deleted.
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "myobs-selftest.flv", .{}));
}

test "without ffmpeg, the selftest fails and says why" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try std.testing.expect(!run(gpa, io, .{ .ffmpeg = "/nonexistent/ffmpeg", .scratch = tmp.dir }, &w));
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "FAIL ffmpeg:") != null);
}
