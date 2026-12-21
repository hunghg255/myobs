//! Video files and "Chat" sources in the stream itself: a file's sound
//! reaches the recording through the aux mixer. Skipped where ffmpeg is
//! missing.
const std = @import("std");
const t = @import("../config/types.zig");
const Pipeline = @import("pipeline.zig").Pipeline;
const Plan = @import("plan.zig").Plan;
const ffmpeg = @import("ffmpeg.zig");

/// The loudest level near `hz` in `file`, in dB, as ffmpeg measures it.
fn toneLevel(gpa: std.mem.Allocator, io: std.Io, exe: []const u8, file: []const u8, hz: u32) !f32 {
    var buf: [96]u8 = undefined;
    const af = try std.fmt.bufPrint(&buf, "bandpass=f={d}:width_type=q:w=20,volumedetect", .{hz});
    const r = try std.process.run(gpa, io, .{ .argv = &.{ exe, "-hide_banner", "-nostdin", "-i", file, "-vn", "-af", af, "-f", "null", "-" } });
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    const key = "max_volume: ";
    const at = std.mem.indexOf(u8, r.stderr, key) orelse return error.NoLevel;
    const rest = r.stderr[at + key.len ..];
    const end = std.mem.indexOf(u8, rest, " dB") orelse return error.NoLevel;
    return std.fmt.parseFloat(f32, rest[0..end]);
}

test "a video file's sound is mixed into the stream" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pb: [128]u8 = undefined;
    const video = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}/clip.mp4", .{tmp.sub_path});
    // Three seconds of pictures with a 1 kHz tone.
    const made = try std.process.run(gpa, io, .{ .argv = &.{
        exe,      "-hide_banner", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=15",
        "-f",     "lavfi",        "-i",       "sine=f=1000:r=48000", "-t", "3", "-c:v", "libx264", "-c:a",
        "aac",    video,
    } });
    gpa.free(made.stdout);
    gpa.free(made.stderr);
    try std.testing.expect(ffmpeg.fileHasAudio(gpa, io, exe, video));

    var sources = [_]t.Source{.{ .id = 1, .kind = .{ .video = .{ .path = video } }, .w = 160, .h = 90 }};
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 160, .height = 90, .fps = 15 };
    cfg.output.encoder = .h264_software;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);
    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true });
    try p.startRecording(tmp.dir, "out.flv");
    var waited: u32 = 0;
    while (p.packets.load(.monotonic) < 60 and waited < 100) : (waited += 1) try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    p.destroy();

    var ob: [128]u8 = undefined;
    const out = try std.fmt.bufPrint(&ob, ".zig-cache/tmp/{s}/out.flv", .{tmp.sub_path});
    // The file's tone is there, well above the noise floor; the fake
    // microphone's 440 Hz is mixed in too.
    try std.testing.expect(try toneLevel(gpa, io, exe, out, 1000) > -40);
    try std.testing.expect(try toneLevel(gpa, io, exe, out, 440) > -40);
}


test "a Chat source is drawn into the stream" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    @import("../ui/icons.zig").install();
    const model = @import("../chat/model.zig");
    var chat: model.Chat = .init(gpa, io);
    defer chat.deinit();
    chat.push(.{ .source = .twitch, .author = "Ada", .text = "hello from the stream", .color = 0x1E90FF });
    chat.push(.{ .source = .youtube, .author = "Cleo", .text = "great stream!", .amount = "$5.00" });
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var sources = [_]t.Source{
        .{ .id = 1, .kind = .{ .color = .{ .rgb = 0x203040 } }, .w = 640, .h = 360 },
        .{ .id = 2, .kind = .{ .chat_feed = .{ .size = 22 } }, .x = 20, .y = 20, .w = 300, .h = 320 },
    };
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 640, .height = 360, .fps = 15 };
    cfg.output.encoder = .h264_software;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);
    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true, .chat = &chat });
    try p.startRecording(tmp.dir, "out.flv");
    var waited: u32 = 0;
    while (p.packets.load(.monotonic) < 40 and waited < 100) : (waited += 1) try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    // The last composited frame: the feed's boxes over the background.
    p.layers_mutex.lockUncancelable(io);
    var lit: usize = 0;
    var y: usize = 200;
    while (y < 340) : (y += 1) for (30..300) |x| {
        const px = p.frame[(y * 640 + x) * 4 ..][0..3];
        if (px[0] > 0x80 or px[1] > 0x80) lit += 1;
    };
    p.layers_mutex.unlock(io);
    p.destroy();
    try std.testing.expect(lit > 300);
    if (std.c.getenv("MYOBS_FEED_SHOT")) |shot| {
        var ob: [128]u8 = undefined;
        const out = try std.fmt.bufPrint(&ob, ".zig-cache/tmp/{s}/out.flv", .{tmp.sub_path});
        const r = try std.process.run(gpa, io, .{ .argv = &.{ exe, "-y", "-loglevel", "error", "-sseof", "-0.5", "-i", out, "-frames:v", "1", std.mem.span(shot) } });
        gpa.free(r.stdout);
        gpa.free(r.stderr);
    }
}

test "an Alerts source is drawn into the stream" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    @import("../ui/icons.zig").install();
    const alerts = @import("../chat/alerts.zig");
    var q: alerts.Queue = .init(io);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var sources = [_]t.Source{
        .{ .id = 1, .kind = .{ .color = .{ .rgb = 0x203040 } }, .w = 640, .h = 360 },
        .{ .id = 2, .kind = .{ .alerts = .{ .size = 26 } }, .x = 40, .y = 40, .w = 560, .h = 220 },
    };
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 640, .height = 360, .fps = 15 };
    cfg.output.encoder = .h264_software;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);
    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true, .alerts = &q });
    try p.startRecording(tmp.dir, "out.flv");
    q.push(alerts.sample(4));
    // Two seconds in: the alert is fully shown.
    var waited: u32 = 0;
    while (p.packets.load(.monotonic) < 40 and waited < 100) : (waited += 1) try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    p.layers_mutex.lockUncancelable(io);
    var lit: usize = 0;
    var y: usize = 60;
    while (y < 240) : (y += 1) for (60..580) |x| {
        const px = p.frame[(y * 640 + x) * 4 ..][0..3];
        // The card's border and icon: Twitch's purple; its text: white.
        if (px[2] > 0xC0) lit += 1;
    };
    p.layers_mutex.unlock(io);
    p.destroy();
    try std.testing.expect(lit > 500);
    if (std.c.getenv("MYOBS_ALERT_SHOT")) |shot| {
        var ob: [128]u8 = undefined;
        const out = try std.fmt.bufPrint(&ob, ".zig-cache/tmp/{s}/out.flv", .{tmp.sub_path});
        const r = try std.process.run(gpa, io, .{ .argv = &.{ exe, "-y", "-loglevel", "error", "-sseof", "-0.5", "-i", out, "-frames:v", "1", std.mem.span(shot) } });
        gpa.free(r.stdout);
        gpa.free(r.stderr);
    }
}

test "a recording at its own quality: HEVC in MP4, with the stream's sound" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe) or !ffmpeg.hasEncoder(gpa, io, exe, "libx265")) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var sources = [_]t.Source{.{ .id = 1, .kind = .{ .color = .{} }, .w = 160, .h = 90 }};
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.video = .{ .width = 160, .height = 90, .fps = 15 };
    cfg.output.encoder = .h264_software;
    cfg.output.record_quality = .high;
    cfg.output.record_codec = .hevc;
    const plan = try Plan.build(gpa, cfg, &scene, .main);
    defer plan.deinit(gpa);
    const p = try Pipeline.start(gpa, io, cfg, plan, .{ .ffmpeg = exe, .fake = true });
    try std.testing.expect(p.tap != null);
    try p.startRecording(tmp.dir, "out.mp4");
    try std.testing.expect(p.rec != null);
    try std.Io.sleep(io, .fromMilliseconds(3000), .awake);
    p.destroy();

    var ob: [128]u8 = undefined;
    const out = try std.fmt.bufPrint(&ob, ".zig-cache/tmp/{s}/out.mp4", .{tmp.sub_path});
    const r = try std.process.run(gpa, io, .{ .argv = &.{ exe, "-hide_banner", "-nostdin", "-i", out } });
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "Video: hevc") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "Audio: aac") != null);
    // The fake microphone's tone came through the tap.
    try std.testing.expect(try toneLevel(gpa, io, exe, out, 440) > -40);
}
