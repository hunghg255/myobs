//! The "Alerts" source: the alert on screen as a card in the middle of
//! the box, fading in and out; nothing between alerts. The preview draws
//! it with the window, the stream offscreen (`engine/chat_feed.zig`).
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("../config/types.zig");
const alerts = @import("../chat/alerts.zig");
const ic = @import("icons.zig");
const L = @import("../i18n.zig").L;

/// Draws `shown` in a box that fills its parent, at `scale` points per
/// canvas pixel.
pub fn draw(c: *ui.Context, shown: ?alerts.Shown, style: t.Alerts, scale: f32) void {
    ui.column(c, .{ .width = .fill, .height = .fill, .align_items = .center, .justify = .center, .clip = true });
    defer ui.end(c);
    const s = shown orelse return;
    const a = &s.alert;
    const size = @max(style.size * scale, 4);
    const accent = rgb(style.accent_rgb);
    ui.column(c, .{
        .align_items = .center,
        .gap = size * 0.3,
        .padding = .xy(size * 0.9, size * 0.6),
        .radius = size * 0.5,
        .background = rgb(style.bg_rgb).alpha(std.math.clamp(style.bg_opacity, 0, 1)),
        .border = accent,
        .border_width = @max(size * 0.08, 1),
        .shadow = .{ .color = .{ .a = 0.45 }, .blur = size * 0.6, .y = size * 0.15 },
        .opacity = s.opacity(),
    });
    defer ui.end(c);
    ui.icon(c, icon(a.kind), .{ .size = size * 1.4, .color = accent });
    ui.text(c, title(c, a), .{ .size = size, .weight = .bold, .color = rgb(style.rgb), .wrap = true });
    if (a.message().len > 0) ui.text(c, a.message(), .{ .size = size * 0.6, .color = rgb(style.rgb).alpha(0.8), .wrap = true });
}

pub fn icon(k: alerts.Kind) []const u8 {
    return switch (k) {
        .sub, .resub => ic.n("star"),
        .gift, .gift_bomb => ic.n("gift"),
        .raid => ic.n("users"),
        .cheer => ic.n("gem"),
    };
}

/// "Ada subscribed for 7 months!"
pub fn title(c: *ui.Context, a: *const alerts.Alert) []const u8 {
    return switch (a.kind) {
        .sub => L.t(c, .alertSub, .{ .who = a.user() }),
        .resub => L.t(c, .alertResub, .{ .who = a.user(), .n = a.n }),
        .gift => L.t(c, .alertGift, .{ .who = a.user(), .to = a.to() }),
        .gift_bomb => L.t(c, .alertGiftBomb, .{ .who = a.user(), .n = a.n }),
        .raid => L.t(c, .alertRaid, .{ .who = a.user(), .n = a.n }),
        .cheer => L.t(c, .alertCheer, .{ .who = a.user(), .n = a.n }),
    };
}

fn rgb(v: u32) ui.Color {
    return .hex(@truncate(v));
}

/// A view for `ui.Tester`: what the stream draws offscreen.
pub const Offscreen = struct {
    shown: ?alerts.Shown = null,
    style: t.Alerts = .{},

    pub fn view(o: *Offscreen, c: *ui.Context) void {
        draw(c, o.shown, o.style, 1);
    }
};
