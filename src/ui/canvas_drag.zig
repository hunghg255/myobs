//! Moving and resizing a source on a canvas with the pointer: the box
//! follows it in canvas pixels, snapping to the canvas's edges and centre;
//! the corner handle resizes it, keeping its ratio; the edge handles
//! crop it. After midulive's `src/ui/main_view.rs` (drag, resize, crop).
//! A crop is in the source's pixels: a handle moved by one canvas pixel
//! crops one source pixel, exact when the source is shown at its own size.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("../config/types.zig");
const geo = @import("../config/geometry.zig");
const App = @import("../app.zig").App;

/// How near, in screen points, an edge snaps.
const snap_points = 8;
const handle_side = 12;

/// The selected source's resize handle, at its bottom-right corner.
pub fn handle(a: *App, c: *ui.Context, canvas: t.Canvas, id: u64, r: geo.Rect, scale: f32) void {
    const th = c.theme;
    const box = c.open(.{
        .absolute = true,
        .offset = .{ .x = @max(r.w * scale - handle_side, 0), .y = @max(r.h * scale - handle_side, 0) },
        .width = .{ .px = handle_side },
        .height = .{ .px = handle_side },
        .background = th.accent,
        .border = .white,
        .border_width = 1.5,
        .radius = 3,
    }, "resize-handle");
    defer c.end();
    const it = c.interact(box, .{});
    // After the box's own press: the handle wins.
    if (it.pressed and c.input.pressed) {
        a.drag = .{ .source = id, .canvas = canvas, .mouse = c.input.mouse, .x = r.x, .y = r.y, .w = r.w, .h = r.h, .scale = scale, .resize = true };
    }
}

pub const Edge = enum { left, top, right, bottom };

/// The crop handles: a bar in the middle of each edge.
pub fn cropHandles(a: *App, c: *ui.Context, canvas: t.Canvas, s: *const t.Source, scale: f32) void {
    const th = c.theme;
    const l = geo.sourceLayout(s.*, canvas, a.cfg().*);
    const bw = l.w * scale;
    const bh = l.h * scale;
    const long: f32 = 18;
    const thin: f32 = 6;
    inline for (comptime std.enums.values(Edge)) |e| {
        const across = e == .left or e == .right;
        const box = c.open(.{
            .absolute = true,
            .offset = switch (e) {
                .left => .{ .x = 0, .y = @max(bh / 2 - long / 2, 0) },
                .right => .{ .x = @max(bw - thin, 0), .y = @max(bh / 2 - long / 2, 0) },
                .top => .{ .x = @max(bw / 2 - long / 2, 0), .y = 0 },
                .bottom => .{ .x = @max(bw / 2 - long / 2, 0), .y = @max(bh - thin, 0) },
            },
            .width = .{ .px = if (across) thin else long },
            .height = .{ .px = if (across) long else thin },
            .background = .white,
            .border = th.accent,
            .border_width = 1,
            .radius = 2,
        }, "crop-" ++ @tagName(e));
        defer c.end();
        const it = c.interact(box, .{});
        if (it.pressed and c.input.pressed)
            a.drag = .{ .source = s.id, .canvas = canvas, .mouse = c.input.mouse, .x = l.x, .y = l.y, .w = l.w, .h = l.h, .scale = scale, .edge = e, .crop = l.crop };
    }
}

/// The box and crop after moving edge `e`'s handle by (dx, dy): the
/// crop grows as the handle goes in, the box keeps at least 16 pixels.
pub fn cropped(d: @import("../app.zig").Drag, e: Edge, dx: f32, dy: f32) struct { geo.Rect, t.Crop } {
    var r: geo.Rect = .{ .x = d.x, .y = d.y, .w = d.w, .h = d.h };
    var cr = d.crop;
    const inward = @round(switch (e) {
        .left => dx,
        .right => -dx,
        .top => dy,
        .bottom => -dy,
    });
    const len = if (e == .left or e == .right) d.w else d.h;
    const side = switch (e) {
        .left => &cr.left,
        .right => &cr.right,
        .top => &cr.top,
        .bottom => &cr.bottom,
    };
    const delta = std.math.clamp(inward, -side.*, @max(len - 16, 0));
    side.* += delta;
    switch (e) {
        .left => {
            r.x += delta;
            r.w -= delta;
        },
        .right => r.w -= delta,
        .top => {
            r.y += delta;
            r.h -= delta;
        },
        .bottom => r.h -= delta,
    }
    return .{ r, cr };
}

/// Follows the pointer while a drag on `canvas` lasts; saves when it ends.
pub fn update(a: *App, c: *ui.Context, canvas: t.Canvas, size: [2]u32) void {
    const d = a.drag orelse return;
    if (d.canvas != canvas) return;
    if (!c.input.down) {
        a.drag = null;
        a.commit();
        return;
    }
    const scene = a.scene() orelse return;
    const s = a.profile.source(scene.id, d.source) orelse return;
    const dx = (c.input.mouse.x - d.mouse.x) / d.scale;
    const dy = (c.input.mouse.y - d.mouse.y) / d.scale;
    if (d.edge) |e| {
        const r, const cr = cropped(d, e, dx, dy);
        if (!setCrop(a, s, canvas, r, cr)) return;
        c.changed = true;
        return;
    }
    const next = if (d.resize) resized(d, dx, dy) else moved(d, dx, dy, size, snap_points / d.scale);
    if (!set(a, s, canvas, next)) return;
    c.changed = true;
}

/// The box moved by (dx, dy), its edges or centre snapped to the canvas's.
pub fn moved(d: @import("../app.zig").Drag, dx: f32, dy: f32, size: [2]u32, tolerance: f32) geo.Rect {
    const cw: f32 = @floatFromInt(size[0]);
    const ch: f32 = @floatFromInt(size[1]);
    return .{
        .x = snap(@round(d.x + dx), d.w, cw, tolerance),
        .y = snap(@round(d.y + dy), d.h, ch, tolerance),
        .w = d.w,
        .h = d.h,
    };
}

fn snap(pos: f32, len: f32, total: f32, tolerance: f32) f32 {
    const targets = [_]f32{ 0, total - len, @round((total - len) / 2) };
    for (targets) |target| if (@abs(pos - target) <= tolerance) return target;
    return pos;
}

/// The box grown or shrunk from its top-left corner, by the larger of the
/// pointer's two moves, at its ratio; at least 16 pixels.
pub fn resized(d: @import("../app.zig").Drag, dx: f32, dy: f32) geo.Rect {
    const ratio = if (d.h > 0) d.w / d.h else 1;
    const fx = (d.w + dx) / @max(d.w, 1);
    const fy = (d.h + dy) / @max(d.h, 1);
    const f = @max(fx, fy);
    const w = @max(@round(d.w * f), 16);
    return .{ .x = d.x, .y = d.y, .w = w, .h = @max(@round(w / ratio), 16) };
}

/// Puts `r` on the source's layout for `canvas`; false when nothing moved.
fn set(a: *App, s: *t.Source, canvas: t.Canvas, r: geo.Rect) bool {
    switch (canvas) {
        .main => {
            if (s.x == r.x and s.y == r.y and s.w == r.w and s.h == r.h) return false;
            s.x = r.x;
            s.y = r.y;
            s.w = r.w;
            s.h = r.h;
        },
        .vertical => {
            const cur = geo.sourceLayout(s.*, .vertical, a.cfg().*);
            if (s.vertical != null and cur.x == r.x and cur.y == r.y and cur.w == r.w and cur.h == r.h) return false;
            var l = cur;
            l.x = r.x;
            l.y = r.y;
            l.w = r.w;
            l.h = r.h;
            s.vertical = l;
        },
    }
    return true;
}

/// `set` with the crop too.
fn setCrop(a: *App, s: *t.Source, canvas: t.Canvas, r: geo.Rect, cr: t.Crop) bool {
    const cur = geo.sourceLayout(s.*, canvas, a.cfg().*).crop;
    const crop_same = std.meta.eql(cur, cr);
    const moved_box = set(a, s, canvas, r);
    if (crop_same) return moved_box;
    switch (canvas) {
        .main => s.crop = cr,
        .vertical => s.vertical.?.crop = cr,
    }
    return true;
}

test "a crop handle crops its edge and shrinks the box" {
    const d: @import("../app.zig").Drag = .{ .source = 1, .canvas = .main, .mouse = .{ .x = 0, .y = 0 }, .x = 100, .y = 100, .w = 400, .h = 200, .scale = 1, .crop = .{ .left = 10 } };
    const r, const cr = cropped(d, .left, 30, 0);
    try std.testing.expectEqual(@as(f32, 40), cr.left);
    try std.testing.expectEqual(@as(f32, 130), r.x);
    try std.testing.expectEqual(@as(f32, 370), r.w);
    // Out past the crop: back to none, not below.
    const r2, const cr2 = cropped(d, .left, -50, 0);
    try std.testing.expectEqual(@as(f32, 0), cr2.left);
    try std.testing.expectEqual(@as(f32, 90), r2.x);
    // The bottom, at most down to 16 pixels.
    const r3, const cr3 = cropped(d, .bottom, 0, -1000);
    try std.testing.expectEqual(@as(f32, 184), cr3.bottom);
    try std.testing.expectEqual(@as(f32, 16), r3.h);
}

test "a move snaps to the edges and the centre; a resize keeps the ratio" {
    const d: @import("../app.zig").Drag = .{ .source = 1, .canvas = .main, .mouse = .{ .x = 0, .y = 0 }, .x = 100, .y = 100, .w = 400, .h = 200, .scale = 1 };
    const m = moved(d, -95, 3, .{ 1920, 1080 }, 8);
    try std.testing.expectEqual(@as(f32, 0), m.x);
    try std.testing.expectEqual(@as(f32, 103), m.y);
    const centred = moved(d, 658, 338, .{ 1920, 1080 }, 8);
    try std.testing.expectEqual(@as(f32, 760), centred.x);
    try std.testing.expectEqual(@as(f32, 440), centred.y);
    const r = resized(d, 200, 10);
    try std.testing.expectEqual(@as(f32, 600), r.w);
    try std.testing.expectEqual(@as(f32, 300), r.h);
    try std.testing.expectEqual(@as(f32, 16), resized(d, -1000, -1000).w);
}
