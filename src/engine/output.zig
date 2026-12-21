//! Multistream fan-out: one sender thread per destination, each with its
//! own queue, connection and reconnection, fed the same packets. After
//! midulive's `src/engine/output.rs`.
const std = @import("std");
const Io = std.Io;
const flv = @import("flv.zig");
const net = @import("rtmp_net.zig");
const t = @import("../config/types.zig");
const DestState = @import("session.zig").DestState;
const Session = @import("session.zig").Session;

/// Packets queued past this (about 20 s at 30 fps) are dropped up to the
/// next keyframe: a destination that cannot keep up falls behind no more.
const max_queue = 1200;
/// With "skip ahead when the network lags" (`dynamic_bitrate`), a
/// destination more than this behind drops its queue and goes on from the
/// next keyframe: the viewers see a jump, not an ever-growing delay. The
/// encoder's bitrate stays: ffmpeg cannot change it while it runs.
const max_lag_ms = 2000;

/// How far the queue's oldest packet is behind one at `ts_ms`.
fn lagMs(queue: []const flv.MediaPacket, ts_ms: u32) u32 {
    if (queue.len == 0 or ts_ms < queue[0].ts_ms) return 0;
    return ts_ms - queue[0].ts_ms;
}

const Owned = struct { pkt: flv.MediaPacket };

pub const Sender = struct {
    gpa: std.mem.Allocator,
    io: Io,
    id: u64,
    server: []const u8,
    key: []const u8,
    out: t.OutputSettings,
    state: std.atomic.Value(u8) = .init(@intFromEnum(DestState.connecting)),
    attempts: std.atomic.Value(u32) = .init(0),
    /// Wraps at 4 GiB: 32-bit systems have no 64-bit atomics.
    bytes_sent: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    queue: std.ArrayList(flv.MediaPacket) = .empty,
    /// Sequence headers and metadata, sent first on every connection.
    headers: std.ArrayList(flv.MediaPacket) = .empty,
    /// Video waits for a keyframe (a new connection, dropped packets).
    need_key: bool = true,
    /// Times the queue was dropped to catch up.
    skips: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,
    last_error: [128]u8 = undefined,
    last_error_len: std.atomic.Value(usize) = .init(0),

    pub fn create(gpa: std.mem.Allocator, io: Io, d: t.Destination, out: t.OutputSettings) !*Sender {
        const s = try gpa.create(Sender);
        errdefer gpa.destroy(s);
        s.* = .{
            .gpa = gpa,
            .io = io,
            .id = d.id,
            .server = try gpa.dupe(u8, std.mem.trim(u8, d.server, " ")),
            .key = try gpa.dupe(u8, std.mem.trim(u8, d.key, " ")),
            .out = out,
        };
        s.thread = try std.Thread.spawn(.{}, run, .{s});
        return s;
    }

    /// Stops the thread (after what is queued, best effort) and frees it.
    pub fn destroy(s: *Sender) void {
        s.stop.store(true, .release);
        s.mutex.lockUncancelable(s.io);
        s.cond.broadcast(s.io);
        s.mutex.unlock(s.io);
        if (s.thread) |th| th.join();
        for (s.queue.items) |p| s.gpa.free(p.data);
        for (s.headers.items) |p| s.gpa.free(p.data);
        s.queue.deinit(s.gpa);
        s.headers.deinit(s.gpa);
        s.gpa.free(s.server);
        s.gpa.free(s.key);
        s.gpa.destroy(s);
    }

    pub fn status(s: *const Sender) DestState {
        return @enumFromInt(s.state.load(.acquire));
    }

    pub fn lastError(s: *const Sender) []const u8 {
        return s.last_error[0..s.last_error_len.load(.acquire)];
    }

    /// Queues a copy of `pkt`. Headers replace the earlier one of their kind.
    pub fn push(s: *Sender, pkt: flv.MediaPacket) !void {
        var copy = pkt;
        copy.data = try s.gpa.dupe(u8, pkt.data);
        errdefer s.gpa.free(copy.data);
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (pkt.header) {
            for (s.headers.items) |*h| if (h.kind == pkt.kind) {
                s.gpa.free(h.data);
                h.* = copy;
                return;
            };
            try s.headers.append(s.gpa, copy);
            return;
        }
        const lag = lagMs(s.queue.items, pkt.ts_ms);
        if (s.queue.items.len >= max_queue or (s.out.dynamic_bitrate and lag > max_lag_ms)) {
            if (s.skips.fetchAdd(1, .monotonic) % 30 == 0) log.info("destination {d} ({s}): {d} ms behind, skipping ahead", .{ s.id, host(s.server), lag });
            for (s.queue.items) |p| s.gpa.free(p.data);
            s.queue.clearRetainingCapacity();
            s.need_key = true;
        }
        try s.queue.append(s.gpa, copy);
        s.cond.signal(s.io);
    }

    fn setState(s: *Sender, st: DestState) void {
        s.state.store(@intFromEnum(st), .release);
    }

    fn noteError(s: *Sender, e: anyerror) void {
        log.warn("destination {d} ({s}): {t}", .{ s.id, host(s.server), e });
        const msg = std.fmt.bufPrint(&s.last_error, "{s}", .{@errorName(e)}) catch return;
        s.last_error_len.store(msg.len, .release);
    }

    fn run(s: *Sender) void {
        while (!s.stop.load(.acquire)) {
            const conn = net.Connection.open(s.gpa, s.io, s.server, s.key, false) catch |e| {
                s.noteError(e);
                if (!s.waitToRetry()) return;
                continue;
            };
            s.attempts.store(0, .release);
            s.setState(.live);
            log.info("destination {d} ({s}): live", .{ s.id, host(s.server) });
            s.mutex.lockUncancelable(s.io);
            s.need_key = true;
            s.mutex.unlock(s.io);
            s.pump(conn) catch |e| s.noteError(e);
            conn.destroy();
            if (s.stop.load(.acquire)) return;
            if (!s.waitToRetry()) return;
        }
    }

    /// After a failure: false when it gives up (or is stopped).
    fn waitToRetry(s: *Sender) bool {
        const n = s.attempts.fetchAdd(1, .acq_rel) + 1;
        if (!s.out.auto_reconnect or n > s.out.max_reconnect_attempts) {
            s.setState(.failed);
            log.warn("destination {d} ({s}): gave up after {d} attempts", .{ s.id, host(s.server), n - 1 });
            return false;
        }
        s.setState(.reconnecting);
        const ms = Session.backoffMs(n);
        log.info("destination {d}: retrying in {d} ms (attempt {d})", .{ s.id, ms, n });
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        s.cond.waitTimeout(s.io, &s.mutex, .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } }) catch {};
        return !s.stop.load(.acquire);
    }

    /// Sends the headers, then packets as they come, until stopped or an
    /// error.
    fn pump(s: *Sender, conn: *net.Connection) !void {
        var batch: std.ArrayList(flv.MediaPacket) = .empty;
        defer batch.deinit(s.gpa);
        var sent_headers = false;
        while (true) {
            s.mutex.lockUncancelable(s.io);
            while (s.queue.items.len == 0 and !s.stop.load(.acquire)) s.cond.waitUncancelable(s.io, &s.mutex);
            const stopping = s.stop.load(.acquire);
            if (!sent_headers and s.headers.items.len > 0) {
                // Metadata first, then the sequence headers.
                for (s.headers.items) |h| if (h.kind == .script) try conn.client.sendMedia(h);
                for (s.headers.items) |h| if (h.kind != .script) try conn.client.sendMedia(h);
                sent_headers = true;
            }
            std.mem.swap(std.ArrayList(flv.MediaPacket), &batch, &s.queue);
            s.mutex.unlock(s.io);
            defer {
                for (batch.items) |p| s.gpa.free(p.data);
                batch.clearRetainingCapacity();
            }
            for (batch.items) |p| {
                if (p.kind == .video and s.need_key) {
                    if (!p.keyframe) continue;
                    s.need_key = false;
                }
                try conn.client.sendMedia(p);
            }
            try conn.client.flush();
            s.bytes_sent.store(@truncate(conn.client.bytes_sent), .release);
            if (stopping) return;
        }
    }
};

/// Every destination's sender, fed together.
pub const Fanout = struct {
    gpa: std.mem.Allocator,
    senders: std.ArrayList(*Sender) = .empty,

    pub fn deinit(f: *Fanout) void {
        for (f.senders.items) |s| s.destroy();
        f.senders.deinit(f.gpa);
    }

    pub fn add(f: *Fanout, io: Io, d: t.Destination, out: t.OutputSettings) !void {
        const s = try Sender.create(f.gpa, io, d, out);
        errdefer s.destroy();
        try f.senders.append(f.gpa, s);
    }

    pub fn push(f: *Fanout, pkt: flv.MediaPacket) void {
        for (f.senders.items) |s| s.push(pkt) catch {};
    }

    pub fn status(f: *const Fanout, id: u64) ?DestState {
        for (f.senders.items) |s| if (s.id == id) return s.status();
        return null;
    }
};

const log = std.log.scoped(.output);

/// The server's host, for the log: never its path, which can hold a key.
pub fn host(url: []const u8) []const u8 {
    const start = if (std.mem.indexOf(u8, url, "://")) |i| i + 3 else 0;
    const rest = url[start..];
    return rest[0 .. std.mem.indexOfAny(u8, rest, "/?") orelse rest.len];
}

test "the log names a server by its host only" {
    try std.testing.expectEqualStrings("a.rtmp.youtube.com", host("rtmp://a.rtmp.youtube.com/live2"));
    try std.testing.expectEqualStrings("live.example.com:1935", host("rtmps://live.example.com:1935/app?key=secret"));
}

test "a destination's lag is its queue's age" {
    const q = [_]flv.MediaPacket{ .{ .kind = .video, .ts_ms = 1000, .data = "" }, .{ .kind = .audio, .ts_ms = 1500, .data = "" } };
    try std.testing.expectEqual(@as(u32, 0), lagMs(&.{}, 5000));
    try std.testing.expectEqual(@as(u32, 2500), lagMs(&q, 3500));
    // Timestamps that start over (a new encoder) are no lag.
    try std.testing.expectEqual(@as(u32, 0), lagMs(&q, 10));
    try std.testing.expect(lagMs(&q, 3001 + 1000) > max_lag_ms);
}
