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
    frames: u32 = 0,
    /// Every pixel of the last frame has alpha 255 (screens, cameras): it
    /// is copied rather than blended.
    opaque_frame: bool = false,

    pub fn init(gpa: std.mem.Allocator, w: u32, h: u32) !Slot {
        const px = try gpa.alloc(u8, @as(usize, w) * h * 4);
        @memset(px, 0);
        return .{ .w = w, .h = h, .pixels = px };
    }

    pub fn deinit(s: *Slot, gpa: std.mem.Allocator) void {
        gpa.free(s.pixels);
    }

    pub fn publish(s: *Slot, io: Io, frame: []const u8) void {
        // Checked before the lock, on the capture's thread.
        const solid = isOpaque(frame[0..s.pixels.len]);
        s.mutex.lockUncancelable(io);
        s.opaque_frame = solid;
        defer s.mutex.unlock(io);
        @memcpy(s.pixels, frame[0..s.pixels.len]);
        s.frames += 1;
    }
};

fn isOpaque(px: []const u8) bool {
    var i: usize = 3;
    while (i < px.len) : (i += 4) if (px[i] != 255) return false;
    return true;
}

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

/// Draws `layers` over a black `cw`×`ch` frame. Layers under an opaque
/// layer that covers the whole frame are skipped.
pub fn compose(io: Io, dst: []u8, cw: u32, ch: u32, layers: []const Layer) void {
    var first: usize = 0;
    var i = layers.len;
    while (i > 0) {
        i -= 1;
        if (covers(io, layers[i], cw, ch)) {
            first = i;
            break;
        }
    } else clear(dst, cw);
    for (layers[first..]) |l| drawLayer(io, dst, cw, ch, l);
}

/// Whether `l` hides everything under it.
fn covers(io: Io, l: Layer, cw: u32, ch: u32) bool {
    if (l.opacity < 1 or l.x > 0 or l.y > 0) return false;
    if (@as(i64, l.x) + l.w < cw or @as(i64, l.y) + l.h < ch) return false;
    if (l.fill != null) return true;
    const s = l.slot orelse return false;
    s.mutex.lockUncancelable(io);
    defer s.mutex.unlock(io);
    return s.frames > 0 and s.opaque_frame;
}

/// Opaque black.
pub fn clear(dst: []u8, cw: u32) void {
    fillRow(dst[0 .. @as(usize, cw) * 4], .{ 0, 0, 0, 255 });
    var done: usize = @as(usize, cw) * 4;
    // Doubling copies: a few memcpy calls for the whole frame.
    while (done < dst.len) {
        const n = @min(done, dst.len - done);
        @memcpy(dst[done..][0..n], dst[0..n]);
        done += n;
    }
}

fn fillRow(row: []u8, px: [4]u8) void {
    var i: usize = 0;
    while (i < row.len) : (i += 4) row[i..][0..4].* = px;
}

fn drawLayer(io: Io, dst: []u8, cw: u32, ch: u32, l: Layer) void {
    if (l.w == 0 or l.h == 0 or l.opacity <= 0) return;
    const x0: i64 = @max(l.x, 0);
    const y0: i64 = @max(l.y, 0);
    const x1: i64 = @min(@as(i64, l.x) + l.w, cw);
    const y1: i64 = @min(@as(i64, l.y) + l.h, ch);
    if (x0 >= x1 or y0 >= y1) return;
    const op: u32 = @intFromFloat(@round(std.math.clamp(l.opacity, 0, 1) * 255));
    if (op == 0) return;
    const row_len: usize = @intCast((x1 - x0) * 4);
    if (l.fill) |rgb| {
        const src = [4]u8{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb), 255 };
        const first_row = dst[pixel(cw, x0, y0)..][0..row_len];
        if (op == 255) fillRow(first_row, src) else blendRowSolid(first_row, src, op);
        var y = y0 + 1;
        while (y < y1) : (y += 1) {
            const row = dst[pixel(cw, x0, y)..][0..row_len];
            if (op == 255) @memcpy(row, first_row) else blendRowSolid(row, src, op);
        }
        return;
    }
    const s = l.slot orelse return;
    s.mutex.lockUncancelable(io);
    defer s.mutex.unlock(io);
    if (s.frames == 0) return;
    const same = s.w == l.w and s.h == l.h;
    // Source columns for nearest sampling, once per layer.
    var xmap_buf: [8192]u32 = undefined;
    const cols: usize = @intCast(x1 - x0);
    if (!same) {
        if (cols > xmap_buf.len) return;
        for (0..cols) |k| xmap_buf[k] = @intCast(@divTrunc((x0 + @as(i64, @intCast(k)) - l.x) * s.w, l.w));
    }
    const copy = op == 255 and s.opaque_frame;
    var y = y0;
    while (y < y1) : (y += 1) {
        const sy: usize = @intCast(@divTrunc((y - l.y) * s.h, l.h));
        const row = dst[pixel(cw, x0, y)..][0..row_len];
        const src_row = s.pixels[sy * s.w * 4 ..][0 .. @as(usize, s.w) * 4];
        if (same) {
            const sx0: usize = @intCast((x0 - l.x) * 4);
            const src = src_row[sx0..][0..row_len];
            if (copy) {
                // Alpha is 255 throughout: the destination's stays 255 too.
                @memcpy(row, src);
            } else blendRow(row, src, op);
        } else {
            for (0..cols) |k| blend(row[k * 4 ..][0..4], src_row[@as(usize, xmap_buf[k]) * 4 ..][0..4].*, op);
        }
    }
}

/// `dst` = `from` × (1 − w) + `dst` × w, with w in 0…255: a fade.
pub fn crossfade(dst: []u8, from: []const u8, w: u32) void {
    const k = @min(w, 255);
    for (dst, from) |*d, f| d.* = @intCast(div255(@as(u32, f) * (255 - k) + @as(u32, d.*) * k));
}

/// `dst` × w, with w in 0…255, alpha kept: towards black.
pub fn dim(dst: []u8, w: u32) void {
    const k = @min(w, 255);
    var i: usize = 0;
    while (i < dst.len) : (i += 4) inline for (0..3) |c| {
        dst[i + c] = @intCast(div255(@as(u32, dst[i + c]) * k));
    };
}

fn pixel(cw: u32, x: i64, y: i64) usize {
    return (@as(usize, @intCast(y)) * cw + @as(usize, @intCast(x))) * 4;
}

/// `(v + 127) / 255` without a division, exact for v ≤ 255².
inline fn div255(v: u32) u32 {
    return ((v + 128) * 257) >> 16;
}

fn blendRow(row: []u8, src: []const u8, op: u32) void {
    var i: usize = 0;
    while (i < row.len) : (i += 4) blend(row[i..][0..4], src[i..][0..4].*, op);
}

fn blendRowSolid(row: []u8, src: [4]u8, op: u32) void {
    var i: usize = 0;
    while (i < row.len) : (i += 4) blend(row[i..][0..4], src, op);
}

/// Source over an opaque destination, with straight alpha.
inline fn blend(d: *[4]u8, s: [4]u8, opacity: u32) void {
    const a = div255(@as(u32, s[3]) * opacity);
    if (a == 0) return;
    if (a == 255) {
        d[0] = s[0];
        d[1] = s[1];
        d[2] = s[2];
        return;
    }
    inline for (0..3) |i| d[i] = @intCast(div255(@as(u32, s[i]) * a + @as(u32, d[i]) * (255 - a)));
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

test "the fast paths give the reference's pixels" {
    const io = testing.io;
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(42);
    const r = prng.random();
    var slots: [3]Slot = undefined;
    const sizes = [_][2]u32{ .{ 16, 9 }, .{ 7, 13 }, .{ 40, 30 } };
    for (&slots, sizes, 0..) |*s, sz, k| {
        s.* = try Slot.init(gpa, sz[0], sz[1]);
        const frame = try gpa.alloc(u8, s.pixels.len);
        defer gpa.free(frame);
        r.bytes(frame);
        // One opaque, the others with alpha.
        if (k == 0) {
            var i: usize = 3;
            while (i < frame.len) : (i += 4) frame[i] = 255;
        }
        s.publish(io, frame);
    }
    defer for (&slots) |*s| s.deinit(gpa);
    const cw = 37;
    const ch = 23;
    var a: [cw * ch * 4]u8 = undefined;
    var b: [cw * ch * 4]u8 = undefined;
    for (0..200) |_| {
        var layers: [5]Layer = undefined;
        for (&layers) |*l| {
            const k = r.uintLessThan(usize, 4);
            const same = r.boolean();
            l.* = .{
                .x = r.intRangeAtMost(i32, -20, 30),
                .y = r.intRangeAtMost(i32, -20, 20),
                .w = if (k < 3 and same) sizes[k][0] else r.intRangeAtMost(u32, 1, 50),
                .h = if (k < 3 and same) sizes[k][1] else r.intRangeAtMost(u32, 1, 40),
                .opacity = if (r.boolean()) 1 else r.float(f32),
                .fill = if (k == 3) r.int(u32) & 0xFFFFFF else null,
                .slot = if (k < 3) &slots[k] else null,
            };
        }
        if (r.boolean()) layers[r.uintLessThan(usize, 5)] = .{ .x = -1, .y = 0, .w = cw + 2, .h = ch, .slot = &slots[0] };
        compose(io, &a, cw, ch, &layers);
        @import("compositor_ref.zig").compose(io, &b, cw, ch, &layers);
        try testing.expectEqualSlices(u8, &b, &a);
    }
}

test "fades mix two frames and dim to black" {
    var a = [_]u8{ 200, 100, 0, 255 };
    crossfade(&a, &.{ 0, 100, 200, 255 }, 64);
    try testing.expectEqualSlices(u8, &.{ 50, 100, 150, 255 }, &a);
    dim(&a, 128);
    try testing.expectEqualSlices(u8, &.{ 25, 50, 75, 255 }, &a);
}
