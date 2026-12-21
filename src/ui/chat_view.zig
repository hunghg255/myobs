//! The chat tab of the side panel: Twitch's and YouTube's messages in one
//! list, each chat's state, and a composer that sends to both. After
//! midulive's `src/ui/chat.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const model = @import("../chat/model.zig");

/// How many messages are drawn: the list is rebuilt each frame.
const shown = 120;

pub fn view(a: *App, c: *ui.Context) void {
    const th = c.theme;
    header(a, c);
    _ = c.open(.{ .grow = 1, .width = .fill, .scroll = true, .gap = 6, .padding = .xy(2, 4) }, "chat-list");
    const msgs = a.hub.chat.latest(c.alloc(), shown) catch &.{};
    if (msgs.len == 0) {
        ui.column(c, .{ .width = .fill, .align_items = .center, .gap = 10, .padding = .xy(12, 40) });
        ui.column(c, .{ .width = .{ .px = 56 }, .height = .{ .px = 56 }, .radius = 28, .align_items = .center, .justify = .center, .background = th.accent.alpha(0.14) });
        ui.icon(c, ic.n("messages-square"), .{ .size = 24, .color = th.accent });
        ui.end(c);
        ui.text(c, if (a.hub.connected()) L.text(.chatEmpty) else L.text(.chatNothing), .{ .size = 12, .color = th.muted, .wrap = true });
        ui.end(c);
    }
    for (msgs) |m| @import("chat_message.zig").view(&a.hub, c, m);
    c.end();
    composer(a, c);
    // The readers' threads add messages and pictures: look again soon.
    if (a.hub.connected() or a.hub.pictures.pending()) c.frameIn(0.25);
}

fn header(a: *App, c: *ui.Context) void {
    const th = c.theme;
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    defer ui.end(c);
    dot(c, "Twitch", a.hub.chat.statusOf(.twitch));
    dot(c, "YouTube", a.hub.chat.statusOf(.youtube));
    ui.spacer(c);
    if (a.hub.connected()) {
        if (ui.button(c, "", .{ .size = 12, .variant = .ghost, .icon = ic.n("unplug") }).clicked) a.hub.disconnect();
    } else if (ui.button(c, L.text(.chatConnect), .{ .size = 12, .icon = ic.n("plug") }).clicked) {
        connect(a);
    }
    _ = th;
}

/// Connects what the accounts and settings allow; says so when nothing.
pub fn connect(a: *App) void {
    if (a.hub.connect(&a.accounts, a.cfg().accounts, a.youtubeCredentials(), a.twitchClientId()) == 0 and !a.hub.connected())
        a.toastError(L.text(.chatNothing));
}

fn dot(c: *ui.Context, name: []const u8, s: model.Status) void {
    const th = c.theme;
    const color = switch (s) {
        .off => th.muted.alpha(0.5),
        .connecting => th.warning,
        .connected => th.success,
        .failed => th.danger,
    };
    ui.row(c, .{ .gap = 5, .align_items = .center });
    ui.column(c, .{ .width = .{ .px = 7 }, .height = .{ .px = 7 }, .radius = 4, .background = color });
    ui.end(c);
    ui.text(c, name, .{ .size = 11, .color = th.muted });
    ui.end(c);
}

fn composer(a: *App, c: *ui.Context) void {
    const th = c.theme;
    const can_send = if (a.hub.irc) |i| i.canSend() or a.hub.yt != null else a.hub.yt != null;
    ui.row(c, .{ .width = .fill, .gap = 6, .align_items = .center });
    defer ui.end(c);
    ui.column(c, .{ .grow = 1 });
    const r = ui.textField(c, &a.chat_input, .{ .width = .fill, .size = 13, .placeholder = if (can_send or !a.hub.connected()) L.text(.chatPlaceholder) else L.text(.chatReadOnly), .disabled = !can_send, .label = L.text(.chatPlaceholder) });
    ui.end(c);
    const clicked = ui.button(c, "", .{ .size = 12, .variant = .primary, .icon = ic.n("send"), .disabled = !can_send or a.chat_input.text().len == 0 }).clicked;
    if ((r.submitted or clicked) and can_send) {
        if (a.hub.send(a.chat_input.text())) a.chat_input.set("");
        c.changed = true;
    }
    _ = th;
}
