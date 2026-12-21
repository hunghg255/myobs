//! Moving and resizing a source on a canvas with the pointer: the box
//! follows it in canvas pixels, snapping to the canvas's edges and centre;
//! the corner handle resizes it, keeping its ratio. After midulive's
//! `src/ui/main_view.rs` (drag and resize).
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
