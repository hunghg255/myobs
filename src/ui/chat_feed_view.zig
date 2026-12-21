//! The "Chat" source: the latest messages in a column, the newest at the
//! bottom, in the source's style. The preview draws it with the window;
//! the stream draws the same view offscreen (`engine/chat_feed.zig`), so
//! both look alike. After midulive's `src/engine/compositor/chat_feed.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("../config/types.zig");
const model = @import("../chat/model.zig");
const ic = @import("icons.zig");

/// How many messages are laid out at most; those that do not fit are
/// cut at the top.
pub const max_messages = 30;

/// Draws `msgs` (oldest first) in a box that fills its parent, at
/// `scale` points per canvas pixel.
pub fn draw(c: *ui.Context, msgs: []const model.Message, style: t.ChatFeed, scale: f32) void {
    const size = @max(style.size * scale, 4);
    const gap = style.gap * scale;
    ui.column(c, .{ .width = .fill, .height = .fill, .justify = .end, .gap = gap, .clip = true });
    defer ui.end(c);
    const first = msgs.len -| max_messages;
    for (msgs[first..]) |m| {
        if (m.author.len == 0 or m.deleted) continue;
        message(c, m, style, size);
    }
}

fn message(c: *ui.Context, m: model.Message, style: t.ChatFeed, size: f32) void {
    const bg: ?ui.Color = if (style.bg_opacity > 0) rgb(style.bg_rgb).alpha(std.math.clamp(style.bg_opacity, 0, 1)) else null;
    ui.row(c, .{
        .width = .fill,
        .gap = size * 0.35,
        .align_items = .start,
        .padding = .xy(size * 0.45, size * 0.25),
        .radius = size * 0.35,
        .background = bg,
        .shadow = if (style.shadow) .{ .color = .{ .a = 0.35 }, .blur = size * 0.3, .y = size * 0.08 } else null,
    });
    defer ui.end(c);
    if (style.logos and m.source != .system) {
        const brand: ui.Color = if (m.source == .youtube) .hex(0xFF0033) else .hex(0x9146FF);
        ui.icon(c, if (m.source == .youtube) ic.n("youtube") else ic.n("twitch"), .{ .size = size, .color = brand });
    }
    ui.column(c, .{ .grow = 1, .gap = size * 0.1 });
    defer ui.end(c);
    const name_color: ui.Color = if (m.color) |v| rgb(v) else rgb(style.rgb);
    ui.row(c, .{ .gap = size * 0.3, .align_items = .center });
    ui.text(c, m.author, .{ .size = size, .weight = .bold, .color = name_color });
    if (m.amount.len > 0) ui.text(c, m.amount, .{ .size = size * 0.85, .weight = .bold, .color = .hex(0xF5B301) });
    ui.end(c);
    ui.text(c, m.text, .{ .size = size, .color = rgb(style.rgb), .wrap = true });
}

fn rgb(v: u32) ui.Color {
    return .hex(@truncate(v));
}

/// A view for `ui.Tester`: what the stream draws offscreen.
pub const Offscreen = struct {
    msgs: []const model.Message = &.{},
    style: t.ChatFeed = .{},

    pub fn view(o: *Offscreen, c: *ui.Context) void {
        draw(c, o.msgs, o.style, 1);
    }
};
