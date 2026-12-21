//! The live panel: the destinations, each with its switch, its state while
//! live and its fields. After midulive's `src/ui/live_panel.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const t = @import("../config/types.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const DestState = @import("../engine/session.zig").DestState;

const platforms = [_]t.Platform{ .youtube, .twitch, .kick, .instagram, .tiktok, .x, .facebook, .custom };

pub fn view(a: *App, c: *ui.Context) void {
    const th = c.theme;
    _ = c.open(.{ .width = .{ .px = 320 }, .height = .fill, .background = th.surface, .padding = .all(12), .gap = 10, .border = th.border }, "live-panel");
    defer c.end();
    _ = ui.segmented(c, &.{ L.text(.destinationsTab), L.text(.chat) }, &a.live_tab);
    if (a.live_tab == 1) return @import("chat_view.zig").view(a, c);
    _ = c.open(.{ .grow = 1, .width = .fill, .scroll = true, .gap = 8 }, "dest-list");
    if (a.cfg().destinations.len == 0) emptyState(c);
    var remove_id: ?u64 = null;
    for (a.cfg().destinations) |*d| if (destination(a, c, d)) {
        remove_id = d.id;
    };
    c.end();
    if (remove_id) |id| {
        a.profile.removeDestination(id);
        a.edit_dest = 0;
        a.commit();
    }
    if (ui.menuButton(c, L.text(.addDestination), &a.add_dest_menu, .{ .size = 12, .width = .fill, .disabled = a.session.streaming })) |m| {
        defer m.end();
        for (platforms) |p| if (m.item(p.label(), .{})) {
            if (a.profile.addDestination(p)) |id| {
                openEditor(a, id);
                a.commit();
            } else |_| {}
        };
    }
}

/// No destinations yet: what the panel is for.
fn emptyState(c: *ui.Context) void {
    const th = c.theme;
    ui.column(c, .{ .width = .fill, .align_items = .center, .gap = 10, .padding = .xy(12, 40) });
    defer ui.end(c);
    ui.column(c, .{ .width = .{ .px = 56 }, .height = .{ .px = 56 }, .radius = 28, .align_items = .center, .justify = .center, .background = th.accent.alpha(0.14) });
    ui.icon(c, ic.n("cast"), .{ .size = 24, .color = th.accent });
    ui.end(c);
    ui.text(c, L.text(.noDestinationsTitle), .{ .size = 14, .weight = .semibold });
    ui.text(c, L.text(.noDestinations), .{ .size = 12, .color = th.muted, .wrap = true });
}

fn openEditor(a: *App, id: u64) void {
    const d = a.profile.destination(id) orelse return;
    a.edit_dest = id;
    a.dest_name.set(d.name);
    a.dest_server.set(d.server);
    a.dest_key.set(d.key);
}

/// One destination's card; true when its Remove was pressed.
fn destination(a: *App, c: *ui.Context, d: *t.Destination) bool {
    const th = c.theme;
    var kb: [24]u8 = undefined;
    const editing = a.edit_dest == d.id;
    _ = c.open(.{ .width = .fill, .gap = 8, .padding = .all(10), .radius = 8, .border = if (editing) th.accent else th.border }, std.fmt.bufPrint(&kb, "dest-{d}", .{d.id}) catch null);
    defer c.end();
    const header = c.open(.{ .direction = .row, .width = .fill, .align_items = .center, .gap = 8 }, null);
    const it = c.interact(header, .{});
    ui.column(c, .{ .grow = 1, .gap = 2 });
    ui.text(c, d.name, .{ .size = 13, .weight = .semibold });
    ui.textf(c, .{ .size = 11, .color = th.muted }, "{s} · {s}", .{ d.platform.label(), if (d.canvas == .main) L.text(.horizontal) else L.text(.vertical) });
    ui.end(c);
    if (a.session.streaming) stateBadge(c, a.destState(d.id));
    if (ui.toggle(c, "", &d.enabled)) a.commit();
    c.end();
    if (it.clicked and !a.session.streaming) {
        if (editing) a.edit_dest = 0 else openEditor(a, d.id);
    }
    if (!editing) return false;
    return editor(a, c, d);
}

fn stateBadge(c: *ui.Context, s: DestState) void {
    const th = c.theme;
    switch (s) {
        .idle => {},
        .connecting, .reconnecting => ui.badge(c, L.text(.statusConnecting), th.warning),
        .live => ui.badge(c, L.text(.statusLive), th.danger),
        .failed => ui.badge(c, L.text(.statusError), th.danger),
    }
}

fn editor(a: *App, c: *ui.Context, d: *t.Destination) bool {
    const th = c.theme;
    var changed = false;
    if (ui.textField(c, &a.dest_name, .{ .label = L.text(.name), .placeholder = L.text(.name), .width = .fill }).changed) {
        d.name = a.profile.dupe(a.dest_name.text()) catch d.name;
        changed = true;
    }
    if (ui.textField(c, &a.dest_server, .{ .label = L.text(.server), .placeholder = "rtmps://…", .width = .fill }).changed) {
        d.server = a.profile.dupe(a.dest_server.text()) catch d.server;
        changed = true;
    }
    if (ui.textField(c, &a.dest_key, .{ .label = L.text(.streamKey), .placeholder = L.text(.streamKey), .password = true, .width = .fill }).changed) {
        d.key = a.profile.dupe(a.dest_key.text()) catch d.key;
        changed = true;
    }
    ui.text(c, d.platform.hint(), .{ .size = 11, .color = th.muted, .wrap = true });
    var canvas: usize = @intFromEnum(d.canvas);
    if (ui.segmented(c, &.{ L.text(.horizontal), L.text(.vertical) }, &canvas)) {
        d.canvas = @enumFromInt(canvas);
        changed = true;
    }
    if (d.canvas == .vertical and !a.cfg().vertical.enabled) {
        ui.text(c, L.text(.verticalCanvas), .{ .size = 11, .color = th.warning, .wrap = true });
    }
    if (changed) a.commit();
    return ui.button(c, L.text(.remove), .{ .variant = .danger, .size = 12, .icon = ic.n("trash-2") }).clicked;
}
