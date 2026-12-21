//! The audio of video files: each file's ffmpeg sends its sound as PCM
//! (48 kHz stereo f32) to an `Input` on the loopback, and the `Mixer`
//! sends the sum, paced by the clock, to the encoder, which reads it as
//! one more audio input. Silence when no video plays, so videos can come
//! and go while live. After midulive's `src/engine/media.rs`, where a
//! file's audio enters the mixer at the picture's clock.
const std = @import("std");
const Io = std.Io;

pub const rate = 48_000;
pub const channels = 2;
/// Samples (both channels) per write: 10 ms.
const chunk = rate / 100 * channels;
/// What an input may hold before its oldest samples go: 250 ms. A file
/// that runs ahead of the clock is cut back rather than drifting.
const max_buffered = rate / 4 * channels;
/// How far ahead of the clock the mixer writes: 60 ms.
const lead = rate * 6 / 100 * channels;

pub const Input = struct {
    mixer: *Mixer,
    server: Io.net.Server,
    port: u16,
    thread: std.Thread = undefined,
    /// Guarded by the mixer's mutex.
    ring: std.ArrayList(f32) = .empty,
    stop: std.atomic.Value(bool) = .init(false),
    stream: ?Io.net.Stream = null,

    fn run(in: *Input) void {
        const io = in.mixer.io;
        const conn = in.server.accept(io) catch return;
        in.mixer.mutex.lockUncancelable(io);
        if (in.stop.load(.acquire)) {
            in.mixer.mutex.unlock(io);
            conn.close(io);
            return;
        }
        in.stream = conn;
        in.mixer.mutex.unlock(io);
        var buf: [16 * 1024]u8 = undefined;
        var r = conn.reader(io, &buf);
        var block: [4096]u8 align(4) = undefined;
        while (!in.stop.load(.acquire)) {
            // What has come, in whole samples: a file sends in bursts.
            if (r.interface.bufferedLen() < 4) r.interface.fillMore() catch return;
            const avail = r.interface.buffered();
            const n = @min(avail.len - avail.len % 4, block.len);
            if (n == 0) continue;
            @memcpy(block[0..n], avail[0..n]);
            r.interface.toss(n);
            const samples: []const f32 = @alignCast(std.mem.bytesAsSlice(f32, block[0..n]));
            in.mixer.mutex.lockUncancelable(io);
            defer in.mixer.mutex.unlock(io);
            in.ring.appendSlice(in.mixer.gpa, samples) catch return;
            if (in.ring.items.len > max_buffered) {
                const drop = in.ring.items.len - max_buffered;
                std.mem.copyForwards(f32, in.ring.items, in.ring.items[drop..]);
                in.ring.shrinkRetainingCapacity(max_buffered);
            }
        }
    }
};

pub const Mixer = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    inputs: std.ArrayList(*Input) = .empty,
    /// Where the encoder connects.
    server: Io.net.Server,
    port: u16,
    thread: std.Thread = undefined,
    stop: std.atomic.Value(bool) = .init(false),
    out: ?Io.net.Stream = null,

    pub fn start(gpa: std.mem.Allocator, io: Io) !*Mixer {
        const m = try gpa.create(Mixer);
        errdefer gpa.destroy(m);
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try addr.listen(io, .{ .reuse_address = true });
        errdefer server.deinit(io);
        m.* = .{ .gpa = gpa, .io = io, .server = server, .port = server.socket.address.getPort() };
        m.thread = try std.Thread.spawn(.{}, run, .{m});
        return m;
    }

    /// Stops sending (the encoder sees its input end) and frees the inputs.
    pub fn destroy(m: *Mixer) void {
        m.stop.store(true, .release);
        // Wakes an accept that no encoder answered.
        wake(m.io, m.port);
        m.thread.join();
        while (m.inputs.items.len > 0) m.removeInput(m.inputs.items[0]);
        m.inputs.deinit(m.gpa);
        m.server.deinit(m.io);
        m.gpa.destroy(m);
    }

    /// A new input, listening; give its `port` to the file's ffmpeg.
    pub fn addInput(m: *Mixer) !*Input {
        const in = try m.gpa.create(Input);
        errdefer m.gpa.destroy(in);
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try addr.listen(m.io, .{ .reuse_address = true });
        errdefer server.deinit(m.io);
        in.* = .{ .mixer = m, .server = server, .port = server.socket.address.getPort() };
        m.mutex.lockUncancelable(m.io);
        try m.inputs.append(m.gpa, in);
        m.mutex.unlock(m.io);
        in.thread = try std.Thread.spawn(.{}, Input.run, .{in});
        return in;
    }

    pub fn removeInput(m: *Mixer, in: *Input) void {
        m.mutex.lockUncancelable(m.io);
        in.stop.store(true, .release);
        if (std.mem.indexOfScalar(*Input, m.inputs.items, in)) |i| _ = m.inputs.swapRemove(i);
        // Unblocks its read: the file's ffmpeg is gone or going.
        if (in.stream) |s| s.shutdown(m.io, .both) catch {};
        m.mutex.unlock(m.io);
        wake(m.io, in.port);
        in.thread.join();
        if (in.stream) |s| s.close(m.io);
        in.server.deinit(m.io);
        in.ring.deinit(m.gpa);
        m.gpa.destroy(in);
    }

    fn run(m: *Mixer) void {
        const conn = m.server.accept(m.io) catch return;
        defer conn.close(m.io);
        if (m.stop.load(.acquire)) return;
        var wbuf: [chunk * 4 * 2]u8 = undefined;
        var w = conn.writer(m.io, &wbuf);
        const t0 = Io.Clock.awake.now(m.io).nanoseconds;
        var written: u64 = 0;
        var mix: [chunk]f32 = undefined;
        while (!m.stop.load(.acquire)) {
            const now = Io.Clock.awake.now(m.io).nanoseconds;
            const due: u64 = @intCast(@divTrunc((now - t0) * rate, std.time.ns_per_s) * channels + lead);
            while (written < due) {
                m.fill(&mix);
                w.interface.writeAll(std.mem.sliceAsBytes(&mix)) catch return;
                written += chunk;
            }
            w.interface.flush() catch return;
            Io.sleep(m.io, .fromMilliseconds(5), .awake) catch {};
        }
    }

    /// The next `chunk` of the sum, clipped to ±1; silence where an input
    /// has nothing yet.
    fn fill(m: *Mixer, out: *[chunk]f32) void {
        @memset(out, 0);
        m.mutex.lockUncancelable(m.io);
        defer m.mutex.unlock(m.io);
        for (m.inputs.items) |in| {
            const n = @min(in.ring.items.len, chunk);
            for (out[0..n], in.ring.items[0..n]) |*o, s| o.* += s;
            std.mem.copyForwards(f32, in.ring.items, in.ring.items[n..]);
            in.ring.shrinkRetainingCapacity(in.ring.items.len - n);
        }
        for (out) |*o| o.* = std.math.clamp(o.*, -1, 1);
    }
};

/// Connects to `port` and hangs up, to end a pending accept.
pub fn wake(io: Io, port: u16) void {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const s = addr.connect(io, .{ .mode = .stream }) catch return;
    s.close(io);
}

test "inputs are summed and paced into one stream" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const m = try Mixer.start(gpa, io);
    defer m.destroy();
    const in = try m.addInput();
    // A file's ffmpeg: a burst of 0.25 at once.
    const src_addr: Io.net.IpAddress = .{ .ip4 = .loopback(in.port) };
    const src = try src_addr.connect(io, .{ .mode = .stream });
    defer src.close(io);
    var sb: [4096]u8 = undefined;
    var sw = src.writer(io, &sb);
    const quarter: [chunk]f32 = @splat(0.25);
    for (0..5) |_| try sw.interface.writeAll(std.mem.sliceAsBytes(&quarter));
    try sw.interface.flush();
    try Io.sleep(io, .fromMilliseconds(100), .awake);
    // The encoder reads; it gets the samples, then silence.
    const enc_addr: Io.net.IpAddress = .{ .ip4 = .loopback(m.port) };
    const enc = try enc_addr.connect(io, .{ .mode = .stream });
    defer enc.close(io);
    var rb: [4096]u8 = undefined;
    var r = enc.reader(io, &rb);
    var got: [chunk * 8]f32 = undefined;
    try r.interface.readSliceAll(std.mem.sliceAsBytes(&got));
    var quarters: usize = 0;
    for (got) |s| {
        if (s == 0.25) quarters += 1 else try std.testing.expectEqual(@as(f32, 0), s);
    }
    try std.testing.expectEqual(@as(usize, chunk * 5), quarters);
    m.removeInput(in);
}
