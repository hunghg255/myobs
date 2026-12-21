//! Where sources go on a canvas: default boxes, and the mapping of a box
//! from the main canvas to the vertical one. Ported from midulive's
//! `src/config.rs` (`Source::new`, `Layout::mapped`, `contain`).
const std = @import("std");
const t = @import("types.zig");

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(r: Rect, px: f32, py: f32) bool {
        return px >= r.x and py >= r.y and px < r.x + r.w and py < r.y + r.h;
    }
};

/// Fits `inner` (w, h) in `outer`, centered, keeping its aspect: the box it
/// gets and its scale.
pub fn contain(outer: Rect, iw: f32, ih: f32) struct { Rect, f32 } {
    const w = @max(iw, 1);
    const h = @max(ih, 1);
    const scale = @min(outer.w / w, outer.h / h);
    const rw = w * scale;
    const rh = h * scale;
    return .{ .{ .x = outer.x + (outer.w - rw) / 2, .y = outer.y + (outer.h - rh) / 2, .w = rw, .h = rh }, scale };
}

/// A box of a `from` canvas taken to a `to` canvas, with the first fitted
/// whole in the second (centered, not stretched).
pub fn mapped(l: t.Layout, from: [2]u32, to: [2]u32) t.Layout {
    const fw: f32 = @floatFromInt(@max(from[0], 1));
    const fh: f32 = @floatFromInt(@max(from[1], 1));
    const box, const scale = contain(.{ .x = 0, .y = 0, .w = @floatFromInt(to[0]), .h = @floatFromInt(to[1]) }, fw, fh);
    var out = l;
    out.x = @round(box.x + l.x * scale);
    out.y = @round(box.y + l.y * scale);
    out.w = @max(@round(l.w * scale), 1);
    out.h = @max(@round(l.h * scale), 1);
    return out;
}

/// A source's default box on a `cw`×`ch` canvas.
pub fn defaultRect(kind: t.SourceKind, cw: f32, ch: f32) Rect {
    return switch (kind) {
        .camera => blk: {
            const w = @round(cw * 0.28);
            const h = @round(w * 9 / 16);
            break :blk .{ .x = cw - w - 32, .y = ch - h - 32, .w = w, .h = h };
        },
        .text => |tx| .{
            .x = 48,
            .y = 48,
            .w = @max(@as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(tx.text) catch tx.text.len)) * tx.size * 0.6, 64),
            .h = tx.size * 1.3,
        },
        .countdown => |cd| blk: {
            const s = cd.style;
            const pad: f32 = if (s.background) @max(s.bg_padding, 0) * 2 else 0;
            const w = @round(@max(5 * s.size * 0.62, 64) + pad);
            const h = @round(s.size * 1.25 + pad);
            break :blk .{ .x = @round((cw - w) / 2), .y = @round((ch - h) / 2), .w = w, .h = h };
        },
        .chat_feed => if (ch > cw)
            .{ .x = @round(cw * 0.05), .y = @round(ch * 0.5), .w = @round(cw * 0.72), .h = @round(ch * 0.28) }
        else blk: {
            const w = @round(cw * 0.28);
            break :blk .{ .x = cw - w - 32, .y = 32, .w = w, .h = @round(ch * 0.6) };
        },
        .alerts => blk: {
            const w = @round(@min(cw * 0.9, 900));
            break :blk .{ .x = @round((cw - w) / 2), .y = @round(ch * 0.08), .w = w, .h = @round(@min(ch * 0.3, 320)) };
        },
        else => .{ .x = 0, .y = 0, .w = cw, .h = ch },
    };
}

/// The box a source has on `canvas`.
pub fn sourceRect(s: t.Source, canvas: t.Canvas, cfg: t.Config) struct { Rect, bool } {
    const l = sourceLayout(s, canvas, cfg);
    return .{ .{ .x = l.x, .y = l.y, .w = l.w, .h = l.h }, l.visible and s.visible };
}

/// A source's box and crop on `canvas`: the vertical canvas's own, or the
/// main one fitted into it.
pub fn sourceLayout(s: t.Source, canvas: t.Canvas, cfg: t.Config) t.Layout {
    const main: t.Layout = .{ .x = s.x, .y = s.y, .w = s.w, .h = s.h, .crop = s.crop, .visible = s.visible };
    return switch (canvas) {
        .main => main,
        .vertical => s.vertical orelse mapped(main, .{ cfg.video.width, cfg.video.height }, .{ cfg.vertical.width, cfg.vertical.height }),
    };
}

pub fn canvasSize(cfg: t.Config, canvas: t.Canvas) [2]u32 {
    return switch (canvas) {
        .main => .{ cfg.video.width, cfg.video.height },
        .vertical => .{ cfg.vertical.width, cfg.vertical.height },
    };
}

const testing = std.testing;

test "a full-screen box maps into the vertical canvas, centered" {
    const l = mapped(.{ .x = 0, .y = 0, .w = 1920, .h = 1080 }, .{ 1920, 1080 }, .{ 1080, 1920 });
    try testing.expectEqual(@as(f32, 0), l.x);
    try testing.expectEqual(@as(f32, 1080), l.w);
    try testing.expectEqual(@as(f32, 608), l.h);
    try testing.expectEqual(@as(f32, 656), l.y);
}

test "a camera goes to the bottom right" {
    const r = defaultRect(.{ .camera = .{} }, 1920, 1080);
    try testing.expectEqual(@as(f32, 538), r.w);
    try testing.expectEqual(@as(f32, 1920 - 538 - 32), r.x);
    try testing.expectEqual(@as(f32, 1080 - 303 - 32), r.y);
}
