//! The whole pipeline against a loopback RTMP server, with test patterns
//! and silence in place of devices. Skipped where ffmpeg is missing.
const std = @import("std");
const t = @import("../config/types.zig");
const Pipeline = @import("pipeline.zig").Pipeline;
const Plan = @import("plan.zig").Plan;
const ffmpeg = @import("ffmpeg.zig");
const rtmp_server = @import("rtmp_server.zig");
const flv_reader = @import("flv_reader.zig");

fn serve(s: *rtmp_server.Server, gpa: std.mem.Allocator, io: std.Io) void {
    s.serveOne(gpa, io) catch {};
}

test "streams and records a scene through ffmpeg" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;

    var server = try rtmp_server.Server.listen(io);
    defer server.deinit(io);
    const th = try std.Thread.spawn(.{}, serve, .{ &server, gpa, io });

    var sources = [_]t.Source{
        .{ .id = 1, .kind = .{ .color = .{ .rgb = 0x203040 } }, .w = 320, .h = 180 },
        .{ .id = 2, .kind = .{ .display = .{} }, .x = 40, .y = 20, .w = 160, .h = 90 },
    };
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video.width = 320;
    cfg.video.height = 180;
    cfg.video.fps = 15;
    cfg.output.encoder = .h264_software;
    cfg.output.video_bitrate_kbps = 500;
    cfg.output.keyframe_interval_sec = 1;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true });
    var url_buf: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "rtmp://127.0.0.1:{d}/live", .{server.port()});
    try p.addDestination(.{ .id = 7, .server = url, .key = "test" });
    try p.startRecording(tmp.dir, "out.flv");

    // Up to ten seconds for two seconds of video.
    var waited: u32 = 0;
    while (server.counts.video.load(.monotonic) < 30 and waited < 100) : (waited += 1) {
        try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    }
    const live = p.status(7);
    p.destroy();
    th.join();

    try std.testing.expect(server.counts.published.load(.acquire));
    try std.testing.expectEqual(@as(?@import("session.zig").DestState, .live), live);
    try std.testing.expect(server.counts.keyframes.load(.monotonic) >= 2);
    try std.testing.expect(server.counts.audio.load(.monotonic) > 0);
    try std.testing.expect(server.counts.metadata.load(.monotonic) >= 1);

    // The recording is an FLV ffmpeg itself can read back.
    const data = try tmp.dir.readFileAlloc(io, "out.flv", gpa, .limited(64 << 20));
    defer gpa.free(data);
    var in: std.Io.Reader = .fixed(data);
    var fr: flv_reader.Reader = .{ .gpa = gpa, .in = &in };
    var videos: u32 = 0;
    while (try fr.next()) |tag| {
        defer gpa.free(tag.data);
        if (tag.kind == .video) videos += 1;
    }
    try std.testing.expect(videos > 10);
}

test "text and countdowns are drawn by ffmpeg at the box's size" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    const Capture = @import("capture.zig").Capture;
    const kinds = [_]t.SourceKind{
        .{ .text = .{ .text = "Hi: 100%", .size = 40 } },
        .{ .countdown = .{ .duration_secs = 90, .style = .{ .size = 40, .prefix = "Start: " } } },
    };
    for (kinds) |kind| {
        const cap = (try Capture.start(gpa, io, exe, 1, kind, 240, 60, 10, .{}, false, null)).?;
        defer cap.destroy();
        var waited: u32 = 0;
        while (waited < 50) : (waited += 1) {
            cap.slot.mutex.lockUncancelable(io);
            const n = cap.slot.frames;
            cap.slot.mutex.unlock(io);
            if (n > 0) break;
            try std.Io.sleep(io, .fromMilliseconds(100), .awake);
        }
        cap.slot.mutex.lockUncancelable(io);
        defer cap.slot.mutex.unlock(io);
        try std.testing.expect(cap.slot.frames > 0);
        // Some pixels drawn, the rest clear.
        var drawn: usize = 0;
        var i: usize = 3;
        while (i < cap.slot.pixels.len) : (i += 4) drawn += @intFromBool(cap.slot.pixels[i] > 0);
        try std.testing.expect(drawn > 100 and drawn < 240 * 60 / 2);
    }
}

test "records fragmented MP4 through ffmpeg" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    var sources = [_]t.Source{.{ .id = 1, .kind = .{ .display = .{} }, .w = 320, .h = 180 }};
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 320, .height = 180, .fps = 15 };
    cfg.output.encoder = .h264_software;
    cfg.output.keyframe_interval_sec = 1;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true });
    try p.startRecording(tmp.dir, "out.mp4");
    var waited: u32 = 0;
    while (p.packets.load(.monotonic) < 40 and waited < 100) : (waited += 1) try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    p.destroy();
    const data = try tmp.dir.readFileAlloc(io, "out.mp4", gpa, .limited(64 << 20));
    defer gpa.free(data);
    try std.testing.expect(data.len > 1000);
    try std.testing.expectEqualStrings("ftyp", data[4..8]);
    try std.testing.expect(std.mem.indexOf(u8, data, "moof") != null);
}

test "volumes change while the encoder runs" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe) or !ffmpeg.hasFilter(gpa, io, exe, "azmq")) return error.SkipZigTest;

    var sources = [_]t.Source{.{ .id = 1, .kind = .{ .color = .{ .rgb = 0x203040 } }, .w = 64, .h = 64 }};
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 64, .height = 64, .fps = 15 };
    cfg.output.encoder = .h264_software;
    // The microphone starts muted: it is captured all the same.
    cfg.audio.mic_muted = true;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);

    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true, .live_volume = true });
    defer p.destroy();
    try std.testing.expect(p.liveVolume());
    try std.testing.expectEqual(@as(usize, 2), p.meter_inputs.len);

    cfg.audio.mic_muted = false;
    cfg.audio.mic_volume = 0.25;
    cfg.audio.system_volume = 0.5;
    cfg.audio.voice_processing = true;
    p.setAudio(cfg.audio);
    // ffmpeg answers each once it listens: up to five seconds.
    const c = &p.control.?;
    var waited: u32 = 0;
    while (waited < 50) : (waited += 1) {
        c.mutex.lockUncancelable(io);
        const done = std.mem.eql(f32, &c.sent, &.{ 0.25, 0.5, 1 });
        c.mutex.unlock(io);
        if (done) break;
        try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    }
    try std.testing.expect(waited < 50);
}
