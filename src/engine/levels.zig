//! The audio meters' levels: ffmpeg measures each input's peak every
//! 50 ms (`astats`) and prints it on stderr; a thread reads those lines
//! here. The levels are before each input's volume: the meters apply the
//! volume that is sent (the slider's, or while live the encoder's).
const std = @import("std");
const Io = std.Io;

pub const Channel = enum(u1) { mic, system };

/// Below this, a meter is empty.
pub const floor_db: f32 = -60;

pub const Levels = struct {
    /// Each channel's last peak in dBFS, as f32 bits.
    peak: [2]std.atomic.Value(u32) = .{ .init(bits(floor_db)), .init(bits(floor_db)) },
    /// When each was measured (ms of a monotonic clock); 0: never.
    at_ms: [2]std.atomic.Value(u32) = .{ .init(0), .init(0) },

    fn bits(v: f32) u32 {
        return @bitCast(v);
    }

    pub fn set(l: *Levels, ch: Channel, db: f32, now_ms: u32) void {
        l.peak[@intFromEnum(ch)].store(bits(db), .release);
        l.at_ms[@intFromEnum(ch)].store(@max(now_ms, 1), .release);
    }

    /// The peak in dBFS, or the floor when none came in the last 500 ms
    /// (the process stopped, or the input is not captured).
    pub fn get(l: *Levels, ch: Channel, now_ms: u32) f32 {
        const at = l.at_ms[@intFromEnum(ch)].load(.acquire);
        if (at == 0 or now_ms -% at > 500) return floor_db;
        return @bitCast(l.peak[@intFromEnum(ch)].load(.acquire));
    }

    pub fn fresh(l: *Levels, now_ms: u32) bool {
        for (l.at_ms) |a| {
            const at = a.load(.acquire);
            if (at != 0 and now_ms -% at <= 500) return true;
        }
        return false;
    }
};

/// The meter's fill (0…1) for a peak at `db` through `volume`; muted is
/// empty. Linear in dB from the floor: −18 dB is 0.7, −6 dB 0.9.
pub fn fill(db: f32, volume: f32, muted: bool) f32 {
    if (muted or volume <= 0.0001) return 0;
    const v = db + 20 * std.math.log10(volume);
    return std.math.clamp((v - floor_db) / -floor_db, 0, 1);
}

/// Reads ffmpeg's stderr: `lavfi.astats.N.Peak_level=V` lines go to
/// `levels` for `map[N-1]`; other lines (errors) are passed on to ours.
pub const Parser = struct {
    levels: *Levels,
    map: []const Channel,

    pub fn line(p: Parser, l: []const u8, now_ms: u32) bool {
        const prefix = "lavfi.astats.";
        if (!std.mem.startsWith(u8, l, prefix)) return std.mem.startsWith(u8, l, "frame:");
        const rest = l[prefix.len..];
        const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return true;
        const n = std.fmt.parseInt(usize, rest[0..dot], 10) catch return true;
        const eq = std.mem.indexOfScalar(u8, rest, '=') orelse return true;
        if (!std.mem.eql(u8, rest[dot + 1 .. eq], "Peak_level") or n == 0 or n > p.map.len) return true;
        const v = std.mem.trim(u8, rest[eq + 1 ..], " \r\n");
        const db: f32 = if (std.mem.indexOf(u8, v, "inf") != null) floor_db else std.fmt.parseFloat(f32, v) catch return true;
        p.levels.set(p.map[n - 1], @max(db, floor_db), now_ms);
        return true;
    }
};

/// Milliseconds of the monotonic clock, wrapping (only differences count).
pub fn nowMs(io: Io) u32 {
    return @truncate(@as(u96, @bitCast(Io.Clock.awake.now(io).nanoseconds)) / std.time.ns_per_ms);
}

/// Reads `file` (a child's stderr) line by line until it closes.
pub fn pump(io: Io, file: Io.File, parser: Parser) void {
    var buf: [4096]u8 = undefined;
    var r = file.readerStreaming(io, &buf);
    while (true) {
        const l = r.interface.takeDelimiterInclusive('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                _ = r.interface.discardDelimiterInclusive('\n') catch return;
                continue;
            },
            else => return,
        };
        // The recording tap's output (#1) is cut on purpose when it stops.
        if (!parser.line(l, nowMs(io)) and std.mem.indexOf(u8, l, "#1") == null)
            std.log.scoped(.ffmpeg).warn("{s}", .{std.mem.trimEnd(u8, l, "\r\n")});
    }
}

test "parses astats lines" {
    var lv: Levels = .{};
    const p: Parser = .{ .levels = &lv, .map = &.{ .mic, .system } };
    try std.testing.expect(p.line("frame:0    pts:0       pts_time:0\n", 100));
    try std.testing.expect(p.line("lavfi.astats.1.Peak_level=-18.063656\n", 100));
    try std.testing.expect(p.line("lavfi.astats.2.Peak_level=-inf\n", 100));
    try std.testing.expect(p.line("lavfi.astats.9.Peak_level=-3\n", 100));
    try std.testing.expect(!p.line("[pulse @ 0x1] cannot open device\n", 100));
    try std.testing.expectApproxEqAbs(@as(f32, -18.06), lv.get(.mic, 200), 0.01);
    try std.testing.expectEqual(floor_db, lv.get(.system, 200));
    // Stale after half a second.
    try std.testing.expectEqual(floor_db, lv.get(.mic, 700));
    try std.testing.expect(lv.fresh(300));
    try std.testing.expect(!lv.fresh(1000));
}

test "fill follows volume and mute" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), fill(-18, 1, false), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), fill(-6, 1, false), 0.001);
    // Half volume is about −6 dB.
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), fill(-6, 0.5, false), 0.01);
    try std.testing.expectEqual(@as(f32, 0), fill(-6, 1, true));
    try std.testing.expectEqual(@as(f32, 0), fill(-80, 1, false));
}
