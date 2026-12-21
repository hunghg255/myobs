//! The microphone's voice processing and the master limiter, as ffmpeg
//! filters. The voice chain cuts rumble below 80 Hz and evens out the
//! voice (3:1 above −20 dBFS, +6 dB back). Off, the high-pass is
//! disabled and the compressor runs at 1:1 with no gain, so
//! `volume_control.zig` can turn the chain on and off while live. The limiter
//! keeps the mix at −1 dBFS so nothing clips on the way out.
const std = @import("std");

/// The limiter's ceiling: −1 dBFS, linear.
pub const ceiling: f32 = 0.891;
/// A peak at or above this (dBFS, before the volume) lights the meter's
/// clip warning.
pub const clip_db: f32 = -0.5;
/// How long the warning stays lit after a clip.
pub const clip_hold_ms: u32 = 1500;

/// The `azmq` commands that turn the chain on or off.
pub fn commands(on: bool) [3][]const u8 {
    return if (on)
        .{ "highpass@voice enable 1", "acompressor@voice ratio 3", "acompressor@voice makeup 2" }
    else
        .{ "highpass@voice enable 0", "acompressor@voice ratio 1", "acompressor@voice makeup 1" };
}

/// The voice chain, ending in a comma: it goes before the mic's volume.
pub fn chain(f: *std.ArrayList(u8), arena: std.mem.Allocator, on: bool) !void {
    try f.print(arena, "highpass@voice=f=80:enable={d},acompressor@voice=threshold=0.1:attack=10:release=150:ratio={d}:makeup={d},", .{
        @intFromBool(on), @as(u8, if (on) 3 else 1), @as(u8, if (on) 2 else 1),
    });
}

/// The master limiter, after the mix.
pub const limiter = "alimiter=limit=0.891:attack=5:release=50:level=0";

/// The meter's clip warning: lit for `clip_hold_ms` after a peak at or
/// above `clip_db`.
pub const Clip = struct {
    until_ms: [2]u32 = .{ 0, 0 },

    /// Notes channel `i`'s peak; true while its warning is lit.
    pub fn update(cl: *Clip, i: usize, db: f32, now_ms: u32) bool {
        if (db >= clip_db) cl.until_ms[i] = now_ms +% clip_hold_ms;
        return cl.until_ms[i] != 0 and @as(i32, @bitCast(cl.until_ms[i] -% now_ms)) > 0;
    }
};

test "the chain is built on or off" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var f: std.ArrayList(u8) = .empty;
    try chain(&f, arena.allocator(), false);
    try std.testing.expect(std.mem.indexOf(u8, f.items, "highpass@voice=f=80:enable=0,") != null);
    try std.testing.expect(std.mem.endsWith(u8, f.items, "ratio=1:makeup=1,"));
}

test "the clip warning holds, then goes out" {
    var c: Clip = .{};
    try std.testing.expect(!c.update(0, -3, 1000));
    try std.testing.expect(c.update(0, -0.2, 1000));
    try std.testing.expect(c.update(0, -20, 2000));
    try std.testing.expect(!c.update(0, -20, 2600));
    try std.testing.expect(!c.update(1, -20, 2600));
}

test "the limiter holds a loud tone under −1 dBFS" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const ffmpeg = @import("ffmpeg.zig");
    const exe = ffmpeg.exe(null);
    if (!ffmpeg.available(gpa, io, exe)) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var f: std.ArrayList(u8) = .empty;
    // A tone at +6 dBFS through the voice chain, then the limiter.
    try f.appendSlice(arena.allocator(), "sine=f=440:r=48000:d=2,volume=16,");
    try chain(&f, arena.allocator(), true);
    try f.print(arena.allocator(), "{s},volumedetect", .{limiter});
    const r = try std.process.run(gpa, io, .{ .argv = &.{ exe, "-hide_banner", "-nostdin", "-f", "lavfi", "-i", f.items, "-f", "null", "-" } });
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    const key = "max_volume: ";
    const at = std.mem.indexOf(u8, r.stderr, key) orelse {
        std.debug.print("{s}\n", .{r.stderr});
        return error.NoVolume;
    };
    const rest = r.stderr[at + key.len ..];
    const db = try std.fmt.parseFloat(f32, rest[0..std.mem.indexOfScalar(u8, rest, ' ').?]);
    try std.testing.expect(db <= -0.8 and db > -3);
}
