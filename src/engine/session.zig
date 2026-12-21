//! A live session: which outputs run, their states, and the checks before
//! going live. The capture and encoding that feed it are per platform
//! (`backend.zig`); this part is shared. After midulive's
//! `src/engine/output.rs` (fan-out and reconnection) and `core.rs`.
const std = @import("std");
const t = @import("../config/types.zig");
const backend = @import("backend.zig");

pub const DestState = enum { idle, connecting, live, reconnecting, failed };

pub const DestStatus = struct {
    id: u64,
    state: DestState = .idle,
    attempts: u32 = 0,
};

pub const StartError = error{ NoDestinations, EncoderUnavailable, AlreadyRunning };

pub const Session = struct {
    streaming: bool = false,
    recording: bool = false,
    /// Monotonic milliseconds when each began.
    stream_started_ms: i64 = 0,
    record_started_ms: i64 = 0,
    dests: [32]DestStatus = undefined,
    dest_count: usize = 0,

    /// Destinations that would take part: enabled, with a server and a key,
    /// on a canvas that exists.
    pub fn eligible(cfg: t.Config, d: t.Destination) bool {
        if (!d.enabled) return false;
        if (std.mem.trim(u8, d.server, " ").len == 0 or std.mem.trim(u8, d.key, " ").len == 0) return false;
        return d.canvas == .main or cfg.vertical.enabled;
    }

    pub fn startStreaming(s: *Session, cfg: t.Config, now_ms: i64) StartError!void {
        if (s.streaming) return error.AlreadyRunning;
        s.dest_count = 0;
        for (cfg.destinations) |d| if (eligible(cfg, d) and s.dest_count < s.dests.len) {
            s.dests[s.dest_count] = .{ .id = d.id, .state = .connecting };
            s.dest_count += 1;
        };
        if (s.dest_count == 0) return error.NoDestinations;
        if (!backend.capabilities.encoder) {
            s.dest_count = 0;
            return error.EncoderUnavailable;
        }
        s.streaming = true;
        s.stream_started_ms = now_ms;
    }

    pub fn stopStreaming(s: *Session) void {
        s.streaming = false;
        s.dest_count = 0;
    }

    pub fn startRecording(s: *Session, now_ms: i64) StartError!void {
        if (s.recording) return error.AlreadyRunning;
        if (!backend.capabilities.encoder) return error.EncoderUnavailable;
        s.recording = true;
        s.record_started_ms = now_ms;
    }

    pub fn stopRecording(s: *Session) void {
        s.recording = false;
    }

    pub fn status(s: *const Session, id: u64) DestState {
        for (s.dests[0..s.dest_count]) |d| if (d.id == id) return d.state;
        return .idle;
    }

    /// A destination dropped: it reconnects while attempts remain.
    pub fn dropped(s: *Session, id: u64, out: t.OutputSettings) void {
        for (s.dests[0..s.dest_count]) |*d| if (d.id == id) {
            d.attempts += 1;
            d.state = if (out.auto_reconnect and d.attempts <= out.max_reconnect_attempts) .reconnecting else .failed;
        };
    }

    /// How long a reconnecting destination waits before its next attempt:
    /// 1, 2, 4 … seconds, at most 30.
    pub fn backoffMs(attempts: u32) u32 {
        const shift: u5 = @intCast(@min(attempts -| 1, 5));
        return @min(@as(u32, 1000) << shift, 30_000);
    }
};

/// "1:02:03" or "02:03".
pub fn formatElapsed(buf: []u8, ms: i64) []const u8 {
    const secs: u64 = @intCast(@max(@divTrunc(ms, 1000), 0));
    const h = secs / 3600;
    const m = (secs / 60) % 60;
    const sec = secs % 60;
    return if (h > 0)
        std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ h, m, sec }) catch ""
    else
        std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ m, sec }) catch "";
}

const testing = std.testing;

test "going live needs an enabled destination with a key" {
    var dests = [_]t.Destination{
        .{ .id = 1, .server = "rtmp://h/app", .key = "", .enabled = true },
        .{ .id = 2, .server = "rtmp://h/app", .key = "k", .enabled = false },
        .{ .id = 3, .server = "rtmp://h/app", .key = "k", .canvas = .vertical },
    };
    var s: Session = .{};
    try testing.expectError(error.NoDestinations, s.startStreaming(.{ .destinations = &dests }, 0));
    dests[0].key = "k";
    const r = s.startStreaming(.{ .destinations = &dests }, 0);
    if (backend.capabilities.encoder) {
        try r;
        try testing.expectEqual(DestState.connecting, s.status(1));
        try testing.expectEqual(DestState.idle, s.status(3));
    } else try testing.expectError(error.EncoderUnavailable, r);
}

test "reconnection backs off and gives up" {
    var s: Session = .{};
    s.dests[0] = .{ .id = 7, .state = .live };
    s.dest_count = 1;
    s.dropped(7, .{ .max_reconnect_attempts = 1 });
    try testing.expectEqual(DestState.reconnecting, s.status(7));
    s.dropped(7, .{ .max_reconnect_attempts = 1 });
    try testing.expectEqual(DestState.failed, s.status(7));
    try testing.expectEqual(@as(u32, 1000), Session.backoffMs(1));
    try testing.expectEqual(@as(u32, 8000), Session.backoffMs(4));
    try testing.expectEqual(@as(u32, 30_000), Session.backoffMs(40));
}

test "elapsed time" {
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("02:03", formatElapsed(&buf, 123_400));
    try testing.expectEqualStrings("1:02:03", formatElapsed(&buf, 3_723_000));
}
