//! The compositor's reference: the plain per-pixel loop that
//! `compositor.zig`'s fast paths must match exactly. Tests only.
const std = @import("std");
const c = @import("compositor.zig");

pub fn compose(io: std.Io, dst: []u8, cw: u32, ch: u32, layers: []const c.Layer) void {
    var i: usize = 0;
    while (i < dst.len) : (i += 4) dst[i..][0..4].* = .{ 0, 0, 0, 255 };
    for (layers) |l| drawLayer(io, dst, cw, ch, l);
}

fn drawLayer(io: std.Io, dst: []u8, cw: u32, ch: u32, l: c.Layer) void {
    if (l.w == 0 or l.h == 0 or l.opacity <= 0) return;
    const x0: i64 = @max(l.x, 0);
    const y0: i64 = @max(l.y, 0);
    const x1: i64 = @min(@as(i64, l.x) + l.w, cw);
    const y1: i64 = @min(@as(i64, l.y) + l.h, ch);
    if (x0 >= x1 or y0 >= y1) return;
    const op: u32 = @intFromFloat(@round(std.math.clamp(l.opacity, 0, 1) * 255));
    var src_fill: [4]u8 = undefined;
    const s = l.slot;
    if (l.fill) |rgb| {
        src_fill = .{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb), 255 };
    } else {
        const slot = s orelse return;
        slot.mutex.lockUncancelable(io);
        if (slot.frames == 0) {
            slot.mutex.unlock(io);
            return;
        }
    }
    defer if (l.fill == null) s.?.mutex.unlock(io);
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const src = if (l.fill != null) src_fill else blk: {
                const slot = s.?;
                const sy: usize = @intCast(@divTrunc((y - l.y) * slot.h, l.h));
                const sx: usize = @intCast(@divTrunc((x - l.x) * slot.w, l.w));
                break :blk slot.pixels[(sy * slot.w + sx) * 4 ..][0..4].*;
            };
            const d = dst[(@as(usize, @intCast(y)) * cw + @as(usize, @intCast(x))) * 4 ..][0..4];
            const a = (@as(u32, src[3]) * op + 127) / 255;
            if (a == 0) continue;
            inline for (0..3) |k| d[k] = @intCast((@as(u32, src[k]) * a + @as(u32, d[k]) * (255 - a) + 127) / 255);
        }
    }
}
