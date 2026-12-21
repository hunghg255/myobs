//! The canvases: the scene as each output shows it, scaled into the room
//! the window gives. Sources are boxes at their place; a click selects one
//! and a drag moves it. After midulive's `src/ui/main_view.rs` (canvas
//! part). Captured sources show a placeholder until the platform's capture
//! is ported (`engine/backend.zig`).
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const t = @import("../config/types.zig");
const geo = @import("../config/geometry.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const backend = @import("../engine/backend.zig");

pub fn rgb(v: u32) ui.Color {
    return .hex(@truncate(v));
}

/// Every canvas shown, side by side, in the room left by the panels.
pub fn view(a: *App, c: *ui.Context) void {
    const cfg = a.cfg();
    const show_vertical = cfg.vertical.enabled;
    const area = c.open(.{ .direction = .row, .width = .fill, .grow = 1, .gap = 16, .padding = .all(16), .align_items = .center, .justify = .center, .clip = true }, "preview-area");
    defer c.end();
    // The room it had in the last layout; the window's at first.
    const room = c.interact(area, .{}).rect orelse ui.Rect{ .x = 0, .y = 0, .w = c.size.w - 320, .h = c.size.h - 320 };
    const avail_w = @max(room.w - 32 - (if (show_vertical) @as(f32, 16) else 0), 64);
    const avail_h = @max(room.h - 32 - 24, 64);
    const main = geo.canvasSize(cfg.*, .main);
    const vert = geo.canvasSize(cfg.*, .vertical);
    // One scale for both, so they share the height they fit in.
    const mw: f32 = @floatFromInt(main[0]);
    const mh: f32 = @floatFromInt(main[1]);
    const vw: f32 = if (show_vertical) @floatFromInt(vert[0]) else 0;
    const vh: f32 = @floatFromInt(vert[1]);
    const height = @min(avail_h, if (show_vertical) avail_w / (mw / mh + vw / vh) else avail_w * mh / mw);
    canvasBox(a, c, .main, main, height / mh);
    if (show_vertical) canvasBox(a, c, .vertical, vert, height / vh);
}

fn canvasBox(a: *App, c: *ui.Context, canvas: t.Canvas, size: [2]u32, scale: f32) void {
    const th = c.theme;
    const w = @as(f32, @floatFromInt(size[0])) * scale;
    const h = @as(f32, @floatFromInt(size[1])) * scale;
    ui.column(c, .{ .gap = 6 });
    defer ui.end(c);
    ui.textf(c, .{ .size = 11, .color = th.muted }, "{s} · {d}×{d}", .{
        if (canvas == .main) L.text(.horizontal) else L.text(.vertical), size[0], size[1],
    });
    const box = c.open(.{ .width = .{ .px = w }, .height = .{ .px = h }, .background = .hex(0x000000), .clip = true, .radius = 4 }, if (canvas == .main) "canvas-main" else "canvas-vertical");
    defer c.end();
    const bg = c.interact(box, .{});
    const scene = a.scene() orelse return;
    for (scene.sources) |*s| sourceBox(a, c, canvas, s, scale);
    // A press on the empty canvas clears the selection.
    if (bg.clicked and a.drag == null) a.selected_source = 0;
    drag(a, c, canvas);
}

fn sourceBox(a: *App, c: *ui.Context, canvas: t.Canvas, s: *t.Source, scale: f32) void {
    const th = c.theme;
    const r, const visible = geo.sourceRect(s.*, canvas, a.cfg().*);
    if (!visible) return;
    const selected = a.selected_source == s.id;
    var key_buf: [40]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "src-{d}-{s}", .{ s.id, @tagName(canvas) }) catch "src";
    const style: ui.Style = .{
        .absolute = true,
        .offset = .{ .x = r.x * scale, .y = r.y * scale },
        .width = .{ .px = @max(r.w * scale, 1) },
        .height = .{ .px = @max(r.h * scale, 1) },
        .opacity = s.opacity,
        .clip = true,
        .align_items = .center,
        .justify = .center,
        .radius = if (s.effects.mask == .circle) @min(r.w, r.h) * scale / 2 else s.effects.radius * scale,
        .border = if (selected) th.accent else if (s.effects.border_width > 0) rgb(s.effects.border_rgb) else null,
        .border_width = if (selected) 2 else @max(s.effects.border_width * scale, 1),
        .background = switch (s.kind) {
            .color => |col| rgb(col.rgb),
            .text, .countdown, .chat_feed => null,
            else => .hex(0x1c1c22),
        },
    };
    const box = c.open(style, key);
    defer c.end();
    const it = c.interact(box, .{});
    if (it.pressed and c.input.pressed and !s.locked) {
        a.selected_source = s.id;
        a.drag = .{ .source = s.id, .canvas = canvas, .mouse = c.input.mouse, .x = r.x, .y = r.y, .scale = scale };
    } else if (it.clicked) a.selected_source = s.id;
    content(c, s.*, scale);
}

fn content(c: *ui.Context, s: t.Source, scale: f32) void {
    const th = c.theme;
    switch (s.kind) {
        .color => {},
        .text => |tx| ui.text(c, tx.text, .{ .size = @max(tx.size * scale, 4), .color = rgb(tx.rgb), .weight = .semibold }),
        .countdown => |cd| {
            var buf: [32]u8 = undefined;
            const secs = cd.duration_secs;
            const txt = std.fmt.bufPrint(&buf, "{s}{d:0>2}:{d:0>2}", .{ cd.style.prefix, secs / 60, secs % 60 }) catch "";
            ui.text(c, txt, .{ .size = @max(cd.style.size * scale, 4), .color = rgb(cd.style.rgb), .weight = .bold, .mono = true });
        },
        .chat_feed => |cf| ui.text(c, "💬 Chat", .{ .size = @max(cf.size * scale, 4), .color = rgb(cf.rgb) }),
        else => {
            const label_size = std.math.clamp(14 * scale * 2, 8, 14);
            ui.column(c, .{ .align_items = .center, .gap = 4, .padding = .all(4) });
            defer ui.end(c);
            ui.icon(c, kindIcon(s.kind), .{ .size = label_size * 1.6, .color = th.muted });
            ui.text(c, s.name, .{ .size = label_size, .color = .hex(0xd4d4d8) });
            if (!captured(s.kind)) ui.text(c, L.text(.notOnPlatform), .{ .size = label_size * 0.8, .color = th.muted });
        },
    }
}

/// Whether this platform can show the source yet.
pub fn captured(kind: t.SourceKind) bool {
    const cap = backend.capabilities;
    return switch (kind) {
        .display => cap.screen_capture,
        .window => cap.window_capture,
        .camera => cap.camera,
        .browser => cap.browser_source,
        // ffmpeg reads files where it encodes.
        .image, .video => cap.encoder,
        else => true,
    };
}

pub fn kindIcon(kind: t.SourceKind) []const u8 {
    return switch (kind) {
        .display => ic.n("monitor"),
        .window => ic.n("app-window"),
        .camera => ic.n("camera"),
        .image => ic.n("image"),
        .video => ic.n("film"),
        .color => ic.n("palette"),
        .text => ic.n("type"),
        .countdown => ic.n("timer"),
        .chat_feed => ic.n("messages-square"),
        .browser => ic.n("globe"),
    };
}

/// Moves the dragged source with the pointer, in canvas pixels.
fn drag(a: *App, c: *ui.Context, canvas: t.Canvas) void {
    const d = a.drag orelse return;
    if (d.canvas != canvas) return;
    if (!c.input.down) {
        a.drag = null;
        a.commit();
        return;
    }
    const scene = a.scene() orelse return;
    const s = a.profile.source(scene.id, d.source) orelse return;
    const nx = @round(d.x + (c.input.mouse.x - d.mouse.x) / d.scale);
    const ny = @round(d.y + (c.input.mouse.y - d.mouse.y) / d.scale);
    switch (d.canvas) {
        .main => {
            if (s.x == nx and s.y == ny) return;
            s.x = nx;
            s.y = ny;
        },
        .vertical => {
            const r, _ = geo.sourceRect(s.*, .vertical, a.cfg().*);
            var l = s.vertical orelse t.Layout{ .w = r.w, .h = r.h, .crop = s.crop };
            if (l.x == nx and l.y == ny and s.vertical != null) return;
            l.x = nx;
            l.y = ny;
            s.vertical = l;
        },
    }
    c.changed = true;
}
