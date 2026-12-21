//! ffmpeg as the capture and encoding backend of Linux and Windows: the
//! command lines for each source and for the encoder, built here as pure
//! functions (tested for both systems from any one), and the process.
const std = @import("std");
const builtin = @import("builtin");
const t = @import("../config/types.zig");

pub const Os = enum {
    linux,
    windows,
    other,

    pub fn native() Os {
        return switch (builtin.os.tag) {
            .linux => .linux,
            .windows => .windows,
            else => .other,
        };
    }
};

/// The ffmpeg to run: `MYOBS_FFMPEG`, else `ffmpeg` on the PATH.
pub fn exe(environ: ?*const std.process.Environ.Map) []const u8 {
    if (environ) |env| if (env.get("MYOBS_FFMPEG")) |p| if (p.len > 0) return p;
    return if (builtin.os.tag == .windows) "ffmpeg.exe" else "ffmpeg";
}

/// Whether `ffmpeg -version` runs.
pub fn available(gpa: std.mem.Allocator, io: std.Io, path: []const u8) bool {
    const r = std.process.run(gpa, io, .{ .argv = &.{ path, "-hide_banner", "-version" } }) catch return false;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
    return r.term == .exited and r.term.exited == 0;
}

/// Whether this ffmpeg has the filter `name` (builds differ: `azmq`
/// needs libzmq).
pub fn hasFilter(gpa: std.mem.Allocator, io: std.Io, path: []const u8, name: []const u8) bool {
    const r = std.process.run(gpa, io, .{ .argv = &.{ path, "-hide_banner", "-filters" } }) catch return false;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    return filterListed(r.stdout, name);
}

/// Whether this ffmpeg has the encoder `name` (`h264_vaapi`, ...).
pub fn hasEncoder(gpa: std.mem.Allocator, io: std.Io, path: []const u8, name: []const u8) bool {
    const r = std.process.run(gpa, io, .{ .argv = &.{ path, "-hide_banner", "-encoders" } }) catch return false;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    return filterListed(r.stdout, name);
}

fn filterListed(list: []const u8, name: []const u8) bool {
    var lines = std.mem.splitScalar(u8, list, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        _ = words.next() orelse continue;
        if (std.mem.eql(u8, words.next() orelse continue, name)) return true;
    }
    return false;
}

test "a filter in ffmpeg's list" {
    const list = " ... asendcmd          A->A       Send commands to filters.\n T.C volume            A->A       Change input volume.\n";
    try testing.expect(filterListed(list, "volume"));
    try testing.expect(!filterListed(list, "azmq"));
}

/// The X display captures read (`DISPLAY`), set at startup.
pub var x11_display: []const u8 = ":0.0";

/// Arguments built in an arena.
pub const Args = struct {
    list: std.ArrayList([]const u8) = .empty,
    arena: std.mem.Allocator,

    pub fn add(a: *Args, items: []const []const u8) !void {
        try a.list.appendSlice(a.arena, items);
    }

    pub fn fmt(a: *Args, comptime f: []const u8, args: anytype) !void {
        try a.list.append(a.arena, try std.fmt.allocPrint(a.arena, f, args));
    }
};

/// What a capture reads, when ffmpeg can read it on `os`; null when not.
/// `fake` replaces live devices with ffmpeg's test pattern (selftests).
pub fn sourceInput(a: *Args, os: Os, kind: t.SourceKind, w: u32, h: u32, fps: u32, fake: bool) !bool {
    const live = switch (kind) {
        .display, .window, .camera => true,
        else => false,
    };
    if (live and fake) {
        // `-re`: a test pattern comes at the frame rate, as a device does.
        try a.add(&.{ "-re", "-f", "lavfi", "-i" });
        try a.fmt("testsrc2=size=1280x720:rate={d}", .{fps});
        return true;
    }
    switch (kind) {
        .display => switch (os) {
            .linux => {
                try a.add(&.{ "-f", "x11grab", "-draw_mouse" });
                try a.add(&.{if (kind.display.show_cursor) "1" else "0"});
                try a.add(&.{"-framerate"});
                try a.fmt("{d}", .{fps});
                try a.add(&.{ "-i", x11_display });
            },
            .windows => {
                try a.add(&.{ "-f", "gdigrab", "-draw_mouse" });
                try a.add(&.{if (kind.display.show_cursor) "1" else "0"});
                try a.add(&.{"-framerate"});
                try a.fmt("{d}", .{fps});
                try a.add(&.{ "-i", "desktop" });
            },
            .other => return false,
        },
        .window => |win| switch (os) {
            .windows => {
                if (win.title.len == 0) return false;
                try a.add(&.{ "-f", "gdigrab", "-framerate" });
                try a.fmt("{d}", .{fps});
                try a.add(&.{"-i"});
                try a.fmt("title={s}", .{win.title});
            },
            .linux => {
                if (win.window_id == 0) return false;
                try a.add(&.{ "-f", "x11grab", "-window_id" });
                try a.fmt("0x{x}", .{win.window_id});
                try a.add(&.{"-framerate"});
                try a.fmt("{d}", .{fps});
                try a.add(&.{ "-i", x11_display });
            },
            .other => return false,
        },
        .camera => |cam| switch (os) {
            .linux => try a.add(&.{ "-f", "v4l2", "-i", if (cam.device_id.len > 0) cam.device_id else "/dev/video0" }),
            .windows => {
                if (cam.device_id.len == 0) return false;
                try a.add(&.{ "-f", "dshow", "-i" });
                try a.fmt("video={s}", .{cam.device_id});
            },
            .other => return false,
        },
        .image => |img| {
            if (img.path.len == 0) return false;
            try a.add(&.{ "-i", img.path });
        },
        .video => |v| {
            if (v.path.len == 0) return false;
            try a.add(&.{"-re"});
            if (v.looping) try a.add(&.{ "-stream_loop", "-1" });
            try a.add(&.{ "-i", v.path });
        },
        .text => |tx| {
            try a.add(&.{ "-f", "lavfi", "-i" });
            try a.fmt("color=c=black@0.0:s={d}x{d},format=rgba,drawtext=expansion=none:text='{s}':fontsize={d}:fontcolor=0x{x:0>6}{s}", .{
                w, h, try escapeDrawtext(a.arena, tx.text, false), @as(u32, @intFromFloat(@max(tx.size, 4))), tx.rgb, fontFile(os),
            });
        },
        .countdown => |cd| {
            // mm:ss of what is left, counted by ffmpeg from the start of
            // the capture; the end text once it reaches zero.
            const st = cd.style;
            const d = cd.duration_secs;
            const size: u32 = @intFromFloat(@max(st.size, 4));
            const box = if (st.background) ":box=1:boxcolor=black@0.55:boxborderw=12" else "";
            // `-re`: one frame per frame time, or the clock runs fast.
            try a.add(&.{ "-re", "-f", "lavfi", "-i" });
            try a.fmt("color=c=black@0.0:s={d}x{d}:r={d},format=rgba," ++
                "drawtext=text='{s}%{{eif\\:trunc(max(0\\,{d}-t)/60)\\:d\\:2}}\\:%{{eif\\:mod(trunc(max(0\\,{d}-t))\\,60)\\:d\\:2}}'" ++
                ":fontsize={d}:fontcolor=0x{x:0>6}{s}{s}:enable='lt(t\\,{d})'" ++
                ",drawtext=text='{s}':fontsize={d}:fontcolor=0x{x:0>6}{s}{s}:enable='gte(t\\,{d})'", .{
                w,                                            h,      fps,
                try escapeDrawtext(a.arena, st.prefix, true), d,      d,
                size,                                         st.rgb, box,
                fontFile(os),                                 d,      try escapeDrawtext(a.arena, if (st.end_text.len > 0) st.end_text else "00:00", true),
                size,                                         st.rgb, box,
                fontFile(os),                                 d,
            });
        },
        else => return false,
    }
    return true;
}

fn fontFile(os: Os) []const u8 {
    return if (os == .windows) ":fontfile='C\\:/Windows/Fonts/segoeui.ttf'" else "";
}

/// Text for drawtext, between single quotes in a filter graph. With
/// `expansion=none` a `%` is plain; where `%{...}` expands (countdowns) it
/// becomes a full-width ％, as ffmpeg has no escape for it there.
pub fn escapeDrawtext(arena: std.mem.Allocator, s: []const u8, expands: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| switch (ch) {
        '\'' => try out.appendSlice(arena, "\u{2019}"),
        '%' => if (expands) try out.appendSlice(arena, "\u{FF05}") else try out.append(arena, '%'),
        '\\', ':', ',', ';', '[', ']', '=' => {
            try out.append(arena, '\\');
            try out.append(arena, ch);
        },
        '\n', '\r' => try out.append(arena, ' '),
        else => try out.append(arena, ch),
    };
    return out.items;
}

/// A capture: `input` scaled to `w`×`h` RGBA frames on stdout. Text is
/// drawn once (a still), as images are.
pub fn captureArgs(a: *Args, os: Os, path: []const u8, kind: t.SourceKind, w: u32, h: u32, fps: u32, crop: t.Crop, fake: bool) !bool {
    try a.add(&.{ path, "-hide_banner", "-loglevel", "error", "-nostdin" });
    if (!try sourceInput(a, os, kind, w, h, fps, fake)) return false;
    const still = kind == .image or kind == .text;
    if (kind == .text or kind == .countdown) {
        // Drawn at the box's size already.
        if (kind == .countdown) try a.add(&.{ "-vf", try std.fmt.allocPrint(a.arena, "fps={d}", .{fps}) });
    } else {
        try a.add(&.{"-vf"});
        const cl: u32 = @intFromFloat(@max(crop.left, 0));
        const ct: u32 = @intFromFloat(@max(crop.top, 0));
        const cr: u32 = @intFromFloat(@max(crop.right, 0));
        const cb: u32 = @intFromFloat(@max(crop.bottom, 0));
        try a.fmt("crop=iw-{d}:ih-{d}:{d}:{d},scale={d}:{d}:flags=bilinear,fps={d}", .{ cl + cr, ct + cb, cl, ct, w, h, fps });
    }
    if (still) try a.add(&.{ "-frames:v", "1" });
    try a.add(&.{ "-an", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1" });
    return true;
}

/// A second output for a video file's sound: PCM to the aux mixer's input
/// on `port` (`aux_audio.zig`).
pub fn videoAudioArgs(a: *Args, port: u16) !void {
    try a.add(&.{ "-map", "0:a:0", "-vn", "-f", "f32le", "-ar", "48000", "-ac", "2" });
    try a.fmt("tcp://127.0.0.1:{d}", .{port});
}

/// Whether the file at `file` has a sound track, as ffmpeg reads it.
pub fn fileHasAudio(gpa: std.mem.Allocator, io: std.Io, path: []const u8, file: []const u8) bool {
    const r = std.process.run(gpa, io, .{ .argv = &.{ path, "-hide_banner", "-nostdin", "-i", file } }) catch return false;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    return std.mem.indexOf(u8, r.stderr, ": Audio:") != null;
}

var unused_inputs: @import("audio_args.zig").Inputs = .{ .first = 1 };

pub const EncoderPlan = struct {
    width: u32,
    height: u32,
    fps: u32,
    out: t.OutputSettings,
    audio: t.AudioSettings,
    os: Os,
    /// No live audio devices: silence (selftests, machines without them).
    silent: bool = false,
    /// Test tones in place of the devices (fake captures).
    tones: bool = false,
    /// Set to the measured inputs, in the order of the meters' channels.
    meter_channels: *@import("audio_args.zig").Inputs = &unused_inputs,
    /// The aux mixer's port: the sound of video files, as one more input.
    aux_port: ?u16 = null,
    /// The recording tap's port (`rec_encoder.zig`): the mixed audio goes
    /// there too, as PCM, for a recording at its own quality.
    tap_port: ?u16 = null,
    /// The loopback port of an `azmq` filter that takes volume changes
    /// while the encoder runs; null where ffmpeg has none.
    control_port: ?u16 = null,
    /// /dev/dri/renderD128 exists (VA-API).
    vaapi: bool = false,
};

/// The encoder: RGBA frames on stdin, the audio devices, FLV on stdout.
pub fn encoderArgs(a: *Args, path: []const u8, p: EncoderPlan) !void {
    try a.add(&.{ path, "-hide_banner", "-loglevel", "error" });
    if (p.out.encoder == .h264_hardware and p.os == .linux and p.vaapi) try a.add(&.{ "-vaapi_device", "/dev/dri/renderD128" });
    // Frames are stamped as they arrive, so a late compositor drops or
    // repeats frames rather than drifting from the audio.
    try a.add(&.{ "-use_wallclock_as_timestamps", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-s" });
    try a.fmt("{d}x{d}", .{ p.width, p.height });
    try a.add(&.{"-r"});
    try a.fmt("{d}", .{p.fps});
    try a.add(&.{ "-i", "pipe:0" });

    // Audio: each live input split, one copy measured for the meters,
    // the other at its volume into the mix; silence without any.
    const aa = @import("audio_args.zig");
    var in: aa.Inputs = .{ .first = 1 };
    if (!p.silent) in = try aa.addInputs(a, .{ .audio = p.audio, .os = p.os, .fake = p.tones, .keep_muted = p.control_port != null }, 1);
    // The aux input (videos' sound) comes after the devices.
    const aux_index = in.first + in.len;
    if (p.aux_port) |port| {
        try a.add(&.{ "-f", "f32le", "-ar", "48000", "-ac", "2", "-i" });
        try a.fmt("tcp://127.0.0.1:{d}", .{port});
    }
    const voice = @import("voice.zig");
    // With a tap, the mix is split: one copy for the stream, one tapped.
    const split = if (p.tap_port != null) ",asplit=2[aout][atap]" else "[aout]";
    if (in.len == 0 and p.aux_port != null) {
        try a.add(&.{"-filter_complex"});
        try a.fmt("[{d}:a]{s}{s}", .{ aux_index, voice.limiter, split });
        try a.add(&.{ "-map", "0:v", "-map", "[aout]" });
    } else if (in.len == 0) {
        try a.add(&.{ "-re", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo" });
        if (p.tap_port != null) {
            try a.add(&.{ "-filter_complex", "[1:a]anull,asplit=2[aout][atap]", "-map", "0:v", "-map", "[aout]" });
        } else try a.add(&.{ "-map", "0:v", "-map", "1:a" });
    } else {
        var filter: std.ArrayList(u8) = .empty;
        try aa.meterFilter(&filter, a.arena, in, .sink);
        const g = @import("volume_control.zig").gains(p.audio);
        for (in.slice(), 0..) |ch, i| {
            try filter.print(a.arena, "[r{d}]", .{in.first + i});
            // One azmq passes commands to every filter of the graph.
            if (i == 0) if (p.control_port) |port|
                try filter.print(a.arena, "azmq=bind_address=tcp\\\\://127.0.0.1\\\\:{d},", .{port});
            // The voice chain: always there when it can be turned on live.
            if (ch == .mic and (p.audio.voice_processing or p.control_port != null))
                try voice.chain(&filter, a.arena, p.audio.voice_processing);
            try filter.print(a.arena, "volume@{t}={d:.3}[a{d}];", .{ ch, g[@intFromEnum(ch)], i });
        }
        for (0..in.len) |i| try filter.print(a.arena, "[a{d}]", .{i});
        const n = in.len + @intFromBool(p.aux_port != null);
        if (p.aux_port != null) try filter.print(a.arena, "[{d}:a]", .{aux_index});
        try filter.print(a.arena, "amix=inputs={d}:normalize=0:dropout_transition=0,{s}{s}", .{ n, voice.limiter, split });
        try a.add(&.{ "-filter_complex", filter.items, "-map", "0:v", "-map", "[aout]" });
    }
    p.meter_channels.* = in;

    const kbps = p.out.video_bitrate_kbps;
    const gop = p.fps * @max(p.out.keyframe_interval_sec, 1);
    switch (videoEncoder(p)) {
        .x264 => {
            try a.add(&.{ "-c:v", "libx264", "-preset", "veryfast", "-tune", "zerolatency", "-pix_fmt", "yuv420p", "-profile:v" });
            try a.add(&.{@tagName(p.out.profile)});
        },
        .vaapi => try a.add(&.{ "-vf", "format=nv12,hwupload", "-c:v", "h264_vaapi" }),
        .mf => try a.add(&.{ "-pix_fmt", "nv12", "-c:v", "h264_mf", "-hw_encoding", "1" }),
    }
    try a.add(&.{ "-fps_mode", "cfr", "-r" });
    try a.fmt("{d}", .{p.fps});
    try a.add(&.{"-b:v"});
    try a.fmt("{d}k", .{kbps});
    if (p.out.rate_control == .cbr) {
        try a.add(&.{"-maxrate"});
        try a.fmt("{d}k", .{kbps});
    }
    try a.add(&.{"-bufsize"});
    try a.fmt("{d}k", .{kbps * 2});
    try a.add(&.{"-g"});
    try a.fmt("{d}", .{gop});
    try a.add(&.{ "-c:a", "aac", "-ar", "48000", "-ac", "2", "-b:a" });
    try a.fmt("{d}k", .{p.out.audio_bitrate_kbps});
    // `-shortest`: closing the frames' pipe ends the stream, though audio
    // inputs never end.
    try a.add(&.{ "-shortest", "-f", "flv", "-flvflags", "no_duration_filesize", "pipe:1" });
    if (p.tap_port) |port| {
        try a.add(&.{ "-map", "[atap]", "-c:a", "pcm_f32le", "-f", "f32le", "-ar", "48000", "-ac", "2" });
        try a.fmt("tcp://127.0.0.1:{d}", .{port});
    }
}

pub const VideoEncoder = enum { x264, vaapi, mf };

/// Hardware where the system has a known one, else x264. HEVC streaming
/// is not offered yet: it encodes H.264.
pub fn videoEncoder(p: EncoderPlan) VideoEncoder {
    if (p.out.encoder == .h264_software) return .x264;
    return switch (p.os) {
        .linux => if (p.vaapi) .vaapi else .x264,
        .windows => .mf,
        .other => .x264,
    };
}

const testing = std.testing;

fn joined(a: *Args) ![]const u8 {
    return std.mem.join(a.arena, " ", a.list.items);
}

test "captures per system" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var a: Args = .{ .arena = arena.allocator() };
    try testing.expect(try captureArgs(&a, .linux, "ffmpeg", .{ .display = .{} }, 640, 360, 30, .{}, false));
    const lin = try joined(&a);
    try testing.expect(std.mem.indexOf(u8, lin, "-f x11grab -draw_mouse 1 -framerate 30 -i :0.0") != null);
    try testing.expect(std.mem.indexOf(u8, lin, "scale=640:360") != null);
    try testing.expect(std.mem.endsWith(u8, lin, "-f rawvideo -pix_fmt rgba pipe:1"));
    var w: Args = .{ .arena = arena.allocator() };
    try testing.expect(try captureArgs(&w, .windows, "ffmpeg.exe", .{ .display = .{ .show_cursor = false } }, 640, 360, 30, .{}, false));
    try testing.expect(std.mem.indexOf(u8, try joined(&w), "-f gdigrab -draw_mouse 0 -framerate 30 -i desktop") != null);
    var cam: Args = .{ .arena = arena.allocator() };
    try testing.expect(!try captureArgs(&cam, .windows, "ffmpeg", .{ .camera = .{} }, 64, 64, 30, .{}, false));
}

test "the encoder mixes audio and picks the encoder" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var a: Args = .{ .arena = arena.allocator() };
    try encoderArgs(&a, "ffmpeg", .{ .width = 1280, .height = 720, .fps = 30, .out = .{ .encoder = .h264_software }, .audio = .{}, .os = .linux });
    const s = try joined(&a);
    try testing.expect(std.mem.indexOf(u8, s, "-f pulse -i default -f pulse -i @DEFAULT_MONITOR@") != null);
    try testing.expect(std.mem.indexOf(u8, s, "amix=inputs=2") != null);
    // Each input is split: one copy measured for the meters, before its volume.
    try testing.expect(std.mem.indexOf(u8, s, "[1:a]asplit=2[r1][s1]") != null);
    try testing.expect(std.mem.indexOf(u8, s, "astats=metadata=1") != null);
    try testing.expect(std.mem.indexOf(u8, s, "[r1]volume@mic=1.000[a0]") != null);
    try testing.expect(std.mem.indexOf(u8, s, "azmq") == null);
    try testing.expect(std.mem.indexOf(u8, s, "-c:v libx264") != null);
    try testing.expect(std.mem.indexOf(u8, s, "-g 60") != null);
    var b: Args = .{ .arena = arena.allocator() };
    try encoderArgs(&b, "ffmpeg", .{ .width = 1280, .height = 720, .fps = 30, .out = .{}, .audio = .{}, .os = .windows });
    const w = try joined(&b);
    try testing.expect(std.mem.indexOf(u8, w, "anullsrc") != null);
    try testing.expect(std.mem.indexOf(u8, w, "h264_mf") != null);
    // With live volumes: a muted input stays, silenced, and azmq listens.
    var c: Args = .{ .arena = arena.allocator() };
    try encoderArgs(&c, "ffmpeg", .{ .width = 64, .height = 64, .fps = 30, .out = .{}, .audio = .{ .mic_muted = true, .system_volume = 0.5 }, .os = .linux, .control_port = 4000 });
    const l = try joined(&c);
    try testing.expect(std.mem.indexOf(u8, l, "[r1]azmq=bind_address=tcp\\\\://127.0.0.1\\\\:4000,highpass@voice=f=80:enable=0,") != null);
    try testing.expect(std.mem.indexOf(u8, l, "ratio=1:makeup=1,volume@mic=0.000[a0];[r2]volume@system=0.500[a1];") != null);
    // The mix is limited to −1 dBFS.
    try testing.expect(std.mem.indexOf(u8, l, "dropout_transition=0,alimiter=limit=0.891") != null);
    // Voice processing without live volumes: the chain, on.
    var d: Args = .{ .arena = arena.allocator() };
    try encoderArgs(&d, "ffmpeg", .{ .width = 64, .height = 64, .fps = 30, .out = .{}, .audio = .{ .voice_processing = true }, .os = .linux });
    try testing.expect(std.mem.indexOf(u8, try joined(&d), "[r1]highpass@voice=f=80:enable=1,") != null);
}

test "drawtext escaping" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("a\\:b\\,c’d", try escapeDrawtext(arena.allocator(), "a:b,c'd", false));
}
