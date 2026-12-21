//! The CPU compositor: the scene's layers, back to front, into the RGBA
//! frame the encoder takes. Captures and stills arrive already scaled to
//! their box (`ffmpeg.captureArgs`), so a layer is mostly a copy with
//! opacity. After midulive's `src/engine/compositor.rs`, on the CPU.
const std = @import("std");
const Io = std.Io;

/// The latest frame of a capture: written by its reader thread, read by
/// the compositor.
pub const Slot = struct {
    mutex: Io.Mutex = .init,
    w: u32,
    h: u32,
    pixels: []u8,
    frames: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, w: u32, h: u32) !Slot {
        const px = try gpa.alloc(u8, @as(usize, w) * h * 4);
        @memset(px, 0);
        return .{ .w = w, .h = h, .pixels = px };
    }

    pub fn deinit(s: *Slot, gpa: std.mem.Allocator) void {
        gpa.free(s.pixels);
    }

    pub fn publish(s: *Slot, io: Io, frame: []const u8) void {
        s.mutex.lockUncancelable(io);
        defer s.mutex.unlock(io);
        @memcpy(s.pixels, frame[0..s.pixels.len]);
        s.frames += 1;
    }
};

pub const Layer = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    opacity: f32 = 1,
    /// A color source: 0xRRGGBB.
    fill: ?u32 = null,
    /// A capture or a still; drawn once it has a frame.
    slot: ?*Slot = null,
};

pub fn clear(dst: []u8) void {
    var i: usize = 0;
    while (i < dst.len) : (i += 4) {
        dst[i] = 0;
        dst[i + 1] = 0;
        dst[i + 2] = 0;
        dst[i + 3] = 255;
    }
}

/// Draws `layers` over a black `cw`×`ch` frame.
pub fn compose(io: Io, dst: []u8, cw: u32, ch: u32, layers: []const Layer) void {
    clear(dst);
    for (layers) |l| drawLayer(io, dst, cw, ch, l);
}

fn drawLayer(io: Io, dst: []u8, cw: u32, ch: u32, l: Layer) void {
    if (l.w == 0 or l.h == 0 or l.opacity <= 0) return;
    const x0: i64 = @max(l.x, 0);
    const y0: i64 = @max(l.y, 0);
    const x1: i64 = @min(@as(i64, l.x) + l.w, cw);
    const y1: i64 = @min(@as(i64, l.y) + l.h, ch);
    if (x0 >= x1 or y0 >= y1) return;
    const op: u32 = @intFromFloat(@round(std.math.clamp(l.opacity, 0, 1) * 255));
    if (l.fill) |rgb| {
        const src = [4]u8{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb), 255 };
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) blend(dst[pixel(cw, x, y)..][0..4], src, op);
        }
        return;
    }
    const s = l.slot orelse return;
    s.mutex.lockUncancelable(io);
    defer s.mutex.unlock(io);
    if (s.frames == 0) return;
    var y = y0;
    while (y < y1) : (y += 1) {
        // Nearest sample when the box and the frame differ in size.
        const sy: usize = @intCast(@divTrunc((y - l.y) * s.h, l.h));
        var x = x0;
        while (x < x1) : (x += 1) {
            const sx: usize = @intCast(@divTrunc((x - l.x) * s.w, l.w));
            const si = (sy * s.w + sx) * 4;
            blend(dst[pixel(cw, x, y)..][0..4], s.pixels[si..][0..4].*, op);
        }
    }
}

fn pixel(cw: u32, x: i64, y: i64) usize {
    return (@as(usize, @intCast(y)) * cw + @as(usize, @intCast(x))) * 4;
}

/// Source over an opaque destination, with straight alpha.
fn blend(d: *[4]u8, s: [4]u8, opacity: u32) void {
    const a = (@as(u32, s[3]) * opacity + 127) / 255;
    if (a == 0) return;
    if (a == 255) {
        d[0] = s[0];
        d[1] = s[1];
        d[2] = s[2];
        return;
    }
    inline for (0..3) |i| d[i] = @intCast((@as(u32, s[i]) * a + @as(u32, d[i]) * (255 - a) + 127) / 255);
}

const testing = std.testing;

test "colors and frames are layered with opacity" {
    const io = testing.io;
    var dst: [4 * 4 * 4]u8 = undefined;
    var slot = try Slot.init(testing.allocator, 1, 1);
    defer slot.deinit(testing.allocator);
    const layers = [_]Layer{
        .{ .x = 0, .y = 0, .w = 2, .h = 2, .fill = 0xFF0000 },
        .{ .x = 1, .y = 1, .w = 2, .h = 2, .slot = &slot },
        .{ .x = 3, .y = -5, .w = 9, .h = 9, .fill = 0x0000FF, .opacity = 0.5 },
    };
    compose(io, &dst, 4, 4, &layers);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, dst[0..4]);
    // The slot has no frame yet: what is under it shows.
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, dst[pixel(4, 1, 1)..][0..4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 128, 255 }, dst[pixel(4, 3, 0)..][0..4]);
    slot.publish(io, &.{ 0, 255, 0, 255 });
    compose(io, &dst, 4, 4, &layers);
    try testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, dst[pixel(4, 2, 2)..][0..4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, dst[pixel(4, 0, 3)..][0..4]);
}
