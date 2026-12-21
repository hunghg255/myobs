//! A recording at its own quality: a second encoder, fed the frames the
//! compositor sends the stream's, and the stream's mixed audio through a
//! `Tap` on the loopback. It writes the file itself (MP4 or FLV), so it can
//! use HEVC, which FLV in ffmpeg 6 cannot carry. Used when the settings'
//! recording quality is not "same as the stream"; that one records the
//! stream's packets (`recorder.zig`). After midulive's recording quality
//! and codec options.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const ffmpeg = @import("ffmpeg.zig");
const wake = @import("aux_audio.zig").wake;

/// The stream encoder's mixed audio (f32le, 48 kHz stereo): it connects
/// to `in_port` while it runs; a recording encoder connects to `out_port`
/// and gets the same bytes. Without one, they are read and dropped, so
/// the stream encoder never waits.
pub const Tap = struct {
    gpa: std.mem.Allocator,
    io: Io,
    in_server: Io.net.Server,
    out_server: Io.net.Server,
    in_port: u16,
    out_port: u16,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    in_stream: ?Io.net.Stream = null,
    out: ?Io.net.Stream = null,
    /// Audio waiting for the recording encoder: the pump never waits on
    /// it, so the stream never does; what does not fit is dropped.
    ring: []u8,
    head: usize = 0,
    len: usize = 0,
    stop: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,
    send_thread: ?std.Thread = null,
    /// No recording encoder: the pump drops what it reads.
    detaching: bool = true,

    /// About 2.7 s of audio.
    const ring_len = 1 << 20;

    pub fn start(gpa: std.mem.Allocator, io: Io) !*Tap {
        const tp = try gpa.create(Tap);
        errdefer gpa.destroy(tp);
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var in_server = try addr.listen(io, .{ .reuse_address = true });
        errdefer in_server.deinit(io);
        var out_server = try addr.listen(io, .{ .reuse_address = true });
        errdefer out_server.deinit(io);
        const ring = try gpa.alloc(u8, ring_len);
        errdefer gpa.free(ring);
        tp.* = .{
            .ring = ring,
            .gpa = gpa,
            .io = io,
            .in_server = in_server,
            .out_server = out_server,
            .in_port = in_server.socket.address.getPort(),
            .out_port = out_server.socket.address.getPort(),
        };
        tp.thread = try std.Thread.spawn(.{}, pump, .{tp});
        return tp;
    }

    pub fn destroy(tp: *Tap) void {
        tp.detach();
        tp.stop.store(true, .release);
        tp.mutex.lockUncancelable(tp.io);
        if (tp.in_stream) |s| s.shutdown(tp.io, .both) catch {};
        tp.mutex.unlock(tp.io);
        wake(tp.io, tp.in_port);
        tp.thread.join();
        if (tp.in_stream) |s| s.close(tp.io);
        tp.in_server.deinit(tp.io);
        tp.out_server.deinit(tp.io);
        tp.gpa.free(tp.ring);
        tp.gpa.destroy(tp);
    }

    /// Cuts the stream encoder's audio output: it has no end of its own
    /// (only the stream's output stops with the video), so without this
    /// that encoder would never exit.
    pub fn endInput(tp: *Tap) void {
        tp.mutex.lockUncancelable(tp.io);
        defer tp.mutex.unlock(tp.io);
        if (tp.in_stream) |s| s.shutdown(tp.io, .both) catch {};
    }

    /// Waits for a recording encoder on `out_port`, then sends it the audio.
    pub fn attach(tp: *Tap) !void {
        tp.detach();
        tp.mutex.lockUncancelable(tp.io);
        tp.detaching = false;
        tp.len = 0;
        tp.mutex.unlock(tp.io);
        tp.send_thread = try std.Thread.spawn(.{}, send, .{tp});
    }

    /// Stops sending to the recording encoder.
    pub fn detach(tp: *Tap) void {
        const th = tp.send_thread orelse return;
        tp.mutex.lockUncancelable(tp.io);
        tp.detaching = true;
        if (tp.out) |o| o.shutdown(tp.io, .both) catch {};
        tp.cond.broadcast(tp.io);
        tp.mutex.unlock(tp.io);
        wake(tp.io, tp.out_port);
        th.join();
        tp.send_thread = null;
        if (tp.out) |o| o.close(tp.io);
        tp.out = null;
    }

    fn send(tp: *Tap) void {
        const conn = tp.out_server.accept(tp.io) catch return;
        tp.mutex.lockUncancelable(tp.io);
        defer tp.mutex.unlock(tp.io);
        if (tp.detaching) return conn.close(tp.io);
        tp.out = conn;
        var chunk: [16 * 1024]u8 = undefined;
        var wbuf: [1]u8 = undefined;
        var w = conn.writer(tp.io, &wbuf);
        while (!tp.detaching) {
            if (tp.len == 0) {
                tp.cond.waitUncancelable(tp.io, &tp.mutex);
                continue;
            }
            const start_i = (tp.head + ring_len - tp.len) % ring_len;
            const n = @min(tp.len, chunk.len, ring_len - start_i);
            @memcpy(chunk[0..n], tp.ring[start_i..][0..n]);
            tp.len -= n;
            // Written outside the lock: the pump goes on meanwhile.
            tp.mutex.unlock(tp.io);
            const ok = if (w.interface.writeAll(chunk[0..n])) |_| true else |_| false;
            tp.mutex.lockUncancelable(tp.io);
            if (!ok) return;
        }
    }

    fn pump(tp: *Tap) void {
        const conn = tp.in_server.accept(tp.io) catch return;
        tp.mutex.lockUncancelable(tp.io);
        if (tp.stop.load(.acquire)) {
            tp.mutex.unlock(tp.io);
            return conn.close(tp.io);
        }
        tp.in_stream = conn;
        tp.mutex.unlock(tp.io);
        var rbuf: [16 * 1024]u8 = undefined;
        var r = conn.reader(tp.io, &rbuf);
        var block: [16 * 1024]u8 = undefined;
        while (!tp.stop.load(.acquire)) {
            const n = r.interface.readSliceShort(block[0..4096]) catch return;
            if (n == 0) return;
            tp.mutex.lockUncancelable(tp.io);
            defer tp.mutex.unlock(tp.io);
            if (tp.detaching or tp.len + n > ring_len) continue;
            for (block[0..n]) |b| {
                tp.ring[tp.head] = b;
                tp.head = (tp.head + 1) % ring_len;
            }
            tp.len += n;
            tp.cond.signal(tp.io);
        }
    }
};

pub const Hardware = enum { none, vaapi, mf };

pub const Plan = struct {
    width: u32,
    height: u32,
    fps: u32,
    out: t.OutputSettings,
    /// Which hardware encoder this machine has, for a hardware choice.
    hardware: Hardware = .none,
    audio_port: u16,
    name: []const u8,
};

/// The codec the recording gets: HEVC only into MP4 (FLV in ffmpeg 6
/// carries H.264 only).
pub fn codecOf(p: Plan) t.RecordCodec {
    if (std.ascii.endsWithIgnoreCase(p.name, ".flv")) return .h264;
    return p.out.record_codec;
}

/// The recording encoder: RGBA on stdin, the tap's audio, the file.
pub fn args(a: *ffmpeg.Args, exe: []const u8, p: Plan) !void {
    try a.add(&.{ exe, "-hide_banner", "-loglevel", "error", "-nostdin" });
    if (p.hardware == .vaapi and p.out.encoder != .h264_software) try a.add(&.{ "-vaapi_device", "/dev/dri/renderD128" });
    try a.add(&.{ "-use_wallclock_as_timestamps", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-s" });
    try a.fmt("{d}x{d}", .{ p.width, p.height });
    try a.add(&.{"-framerate"});
    try a.fmt("{d}", .{p.fps});
    try a.add(&.{ "-i", "pipe:0", "-f", "f32le", "-ar", "48000", "-ac", "2", "-i" });
    try a.fmt("tcp://127.0.0.1:{d}", .{p.audio_port});
    // Frames come by the clock (some are dropped): a constant rate out.
    try a.add(&.{ "-map", "0:v", "-map", "1:a", "-fps_mode", "cfr", "-r" });
    try a.fmt("{d}", .{p.fps});
    const hevc = codecOf(p) == .hevc;
    const hw: Hardware = if (p.out.encoder == .h264_software) .none else p.hardware;
    const q = p.out.record_quality;
    switch (hw) {
        .none => {
            try a.add(&.{ "-c:v", if (hevc) "libx265" else "libx264", "-pix_fmt", "yuv420p", "-preset" });
            try a.add(&.{if (q == .lossless) "ultrafast" else "veryfast"});
            if (q == .lossless) {
                if (hevc) try a.add(&.{ "-x265-params", "lossless=1:log-level=error" }) else try a.add(&.{ "-qp", "0" });
            } else {
                // x265's scale sits about 4 above x264's for the same look.
                const crf: u32 = (if (q == .very_high) @as(u32, 14) else 18) + @as(u32, if (hevc) 4 else 0);
                try a.add(&.{"-crf"});
                try a.fmt("{d}", .{crf});
                if (hevc) try a.add(&.{ "-x265-params", "log-level=error" });
            }
        },
        .vaapi => {
            try a.add(&.{ "-vf", "format=nv12,hwupload", "-c:v", if (hevc) "hevc_vaapi" else "h264_vaapi", "-qp" });
            try a.add(&.{switch (q) {
                .lossless => "1",
                .very_high => "16",
                else => "20",
            }});
        },
        .mf => {
            try a.add(&.{ "-pix_fmt", "nv12", "-c:v", if (hevc) "hevc_mf" else "h264_mf", "-hw_encoding", "1", "-b:v" });
            // Media Foundation takes a bitrate: a multiple of the stream's.
            const k: u32 = switch (q) {
                .lossless => 10,
                .very_high => 5,
                else => 3,
            };
            try a.fmt("{d}k", .{p.out.video_bitrate_kbps * k});
        },
    }
    if (hevc) try a.add(&.{ "-tag:v", "hvc1" });
    try a.add(&.{"-g"});
    try a.fmt("{d}", .{p.fps * @max(p.out.keyframe_interval_sec, 1)});
    try a.add(&.{ "-c:a", "aac", "-b:a", "320k", "-shortest" });
    if (std.ascii.endsWithIgnoreCase(p.name, ".flv")) {
        try a.add(&.{ "-f", "flv" });
    } else try a.add(&.{ "-movflags", "+frag_keyframe+empty_moov+default_base_moof", "-f", "mp4" });
    try a.add(&.{ "-y", p.name });
}

/// The recording encoder's process, and a thread that writes it the
/// frames: the compositor hands each over and never waits; a frame that
/// comes while the last is still being written is dropped.
pub const RecEncoder = struct {
    gpa: std.mem.Allocator,
    io: Io,
    child: std.process.Child,
    tap: *Tap,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    pending: []u8,
    has: bool = false,
    stop: bool = false,
    dropped: std.atomic.Value(u32) = .init(0),
    thread: std.Thread = undefined,

    pub fn start(gpa: std.mem.Allocator, io: Io, exe: []const u8, p: Plan, dir: Io.Dir, tap: *Tap) !*RecEncoder {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var a: ffmpeg.Args = .{ .arena = arena.allocator() };
        try args(&a, exe, p);
        try tap.attach();
        errdefer tap.detach();
        const r = try gpa.create(RecEncoder);
        errdefer gpa.destroy(r);
        const pending = try gpa.alloc(u8, @as(usize, p.width) * p.height * 4);
        errdefer gpa.free(pending);
        var child = try std.process.spawn(io, .{
            .argv = a.list.items,
            .cwd = .{ .dir = dir },
            .stdin = .pipe,
            .stdout = .ignore,
            .stderr = .ignore,
            .create_no_window = true,
        });
        errdefer child.kill(io);
        r.* = .{ .gpa = gpa, .io = io, .child = child, .tap = tap, .pending = pending };
        r.thread = try std.Thread.spawn(.{}, run, .{r});
        return r;
    }

    /// Hands over a frame; dropped when the last is still being written.
    pub fn offer(r: *RecEncoder, frame: []const u8) void {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        if (r.has) {
            _ = r.dropped.fetchAdd(1, .monotonic);
            return;
        }
        @memcpy(r.pending, frame);
        r.has = true;
        r.cond.signal(r.io);
    }

    /// Ends the file: the frames stop, ffmpeg finishes it and exits.
    pub fn close(r: *RecEncoder) void {
        r.mutex.lockUncancelable(r.io);
        r.stop = true;
        r.cond.signal(r.io);
        r.mutex.unlock(r.io);
        r.thread.join();
        if (r.child.stdin) |f| f.close(r.io);
        r.child.stdin = null;
        // The audio ends too, or ffmpeg would wait for more of it.
        r.tap.detach();
        _ = r.child.wait(r.io) catch {};
        r.gpa.free(r.pending);
        r.gpa.destroy(r);
    }

    fn run(r: *RecEncoder) void {
        var buf: [256 * 1024]u8 = undefined;
        var w = r.child.stdin.?.writerStreaming(r.io, &buf);
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        while (!r.stop) {
            if (!r.has) {
                r.cond.waitUncancelable(r.io, &r.mutex);
                continue;
            }
            // Written outside the lock: `offer` meanwhile drops.
            r.mutex.unlock(r.io);
            const ok = if (w.interface.writeAll(r.pending)) |_| (if (w.interface.flush()) |_| true else |_| false) else |_| false;
            r.mutex.lockUncancelable(r.io);
            r.has = false;
            if (!ok) return;
        }
    }
};

test "the recording encoder's arguments follow quality and codec" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const base: Plan = .{ .width = 1280, .height = 720, .fps = 30, .out = .{ .encoder = .h264_software, .record_quality = .high, .record_codec = .hevc }, .audio_port = 5000, .name = "a.mp4" };
    var a: ffmpeg.Args = .{ .arena = arena.allocator() };
    try args(&a, "ffmpeg", base);
    const s = try std.mem.join(arena.allocator(), " ", a.list.items);
    try std.testing.expect(std.mem.indexOf(u8, s, "-i tcp://127.0.0.1:5000 -map 0:v -map 1:a -fps_mode cfr -r 30 -c:v libx265") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "-crf 22") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "-tag:v hvc1") != null);
    try std.testing.expect(std.mem.endsWith(u8, s, "-f mp4 -y a.mp4"));
    // FLV: H.264, whatever the codec chosen.
    var b: ffmpeg.Args = .{ .arena = arena.allocator() };
    var p = base;
    p.name = "a.flv";
    p.out.record_quality = .lossless;
    try args(&b, "ffmpeg", p);
    const f = try std.mem.join(arena.allocator(), " ", b.list.items);
    try std.testing.expect(std.mem.indexOf(u8, f, "-c:v libx264") != null);
    try std.testing.expect(std.mem.indexOf(u8, f, "-qp 0") != null);
    // VA-API with the hardware encoder.
    var c: ffmpeg.Args = .{ .arena = arena.allocator() };
    p = base;
    p.out.encoder = .h264_hardware;
    p.hardware = .vaapi;
    try args(&c, "ffmpeg", p);
    const v = try std.mem.join(arena.allocator(), " ", c.list.items);
    try std.testing.expect(std.mem.indexOf(u8, v, "-c:v hevc_vaapi -qp 20") != null);
}
