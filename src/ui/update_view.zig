//! The update dialog and the status bar's badge, after midulive's
//! `src/ui/update.rs`. They draw `App.update` (`update.zig`); the
//! updater's work runs elsewhere and answers through its `Actions`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const app_mod = @import("../app.zig");
const App = app_mod.App;
const L = @import("../i18n.zig").L;
const update = @import("../update.zig");
const mf = @import("../update_manifest.zig");

pub fn dialog(a: *App, c: *ui.Context) void {
    const mo = &a.update;
    const d = ui.dialog(c, &mo.dialog, .{ .width = .{ .px = 460 } }) orelse return;
    defer d.end();
    const th = c.theme;
    ui.column(c, .{ .gap = 10, .width = .fill });
    defer ui.end(c);
    const v = mo.version();
    switch (mo.kind) {
        .idle, .checking => {
            ui.row(c, .{ .gap = 10, .align_items = .center });
            ui.spinner(c, .{});
            ui.text(c, L.text(.updateChecking), .{ .size = 14, .weight = .semibold });
            ui.end(c);
            c.frameIn(0.1);
            buttons(c);
            if (ui.button(c, L.text(.close), .{}).clicked) mo.dialog.close();
            ui.end(c);
        },
        .up_to_date => {
            ui.row(c, .{ .gap = 10, .align_items = .center });
            ui.icon(c, ic.n("check"), .{ .size = 18, .color = th.success });
            ui.text(c, L.t(c, .updateLatest, .{ .v = app_mod.version }), .{ .size = 14, .weight = .semibold });
            ui.end(c);
            buttons(c);
            if (ui.button(c, L.text(.close), .{ .variant = .primary }).clicked) mo.dialog.close();
            ui.end(c);
        },
        .available => available(a, c, v),
        .downloading => {
            ui.text(c, L.t(c, .updateAvailable, .{ .v = v }), .{ .size = 16, .weight = .bold });
            ui.text(c, L.text(.updateDownloading), .{ .size = 13 });
            const frac: f32 = if (mo.total) |n| (if (n > 0) @floatCast(@as(f64, @floatFromInt(mo.done)) / @as(f64, @floatFromInt(n))) else 0) else 0;
            ui.progress(c, frac, .fill);
            if (mo.total) |n| ui.textf(c, .{ .size = 11, .color = th.muted, .mono = true }, "{d:.1} / {d:.1} MB", .{ mb(mo.done), mb(n) });
            c.frameIn(0.25);
            buttons(c);
            if (ui.button(c, L.text(.updateLater), .{}).clicked) mo.dialog.close();
            ui.end(c);
        },
        .ready => {
            ui.text(c, L.t(c, .updateReady, .{ .v = v }), .{ .size = 14, .weight = .semibold, .wrap = true });
            const live = a.session.streaming or a.session.recording;
            if (live) ui.text(c, L.text(.updateRestartLive), .{ .size = 12, .color = th.muted, .wrap = true });
            buttons(c);
            if (ui.button(c, L.text(.updateLater), .{}).clicked) mo.dialog.close();
            if (ui.button(c, L.text(.updateRestart), .{ .variant = .primary, .disabled = live }).clicked and !live) {
                if (mo.actions) |act| act.relaunch(act.ctx);
            }
            ui.end(c);
        },
        .failed => {
            ui.text(c, L.text(.updateFailed), .{ .size = 16, .weight = .bold });
            ui.text(c, mo.message(), .{ .size = 12, .color = th.muted, .mono = true });
            buttons(c);
            if (v.len > 0 and ui.button(c, L.text(.updateOpenPage), .{ .icon = ic.n("external-link") }).clicked) openPage(v);
            if (ui.button(c, L.text(.close), .{ .variant = .primary }).clicked) mo.dialog.close();
            ui.end(c);
        },
    }
}

fn available(a: *App, c: *ui.Context, v: []const u8) void {
    const mo = &a.update;
    const th = c.theme;
    ui.text(c, L.t(c, .updateAvailable, .{ .v = v }), .{ .size = 16, .weight = .bold });
    ui.text(c, L.t(c, .updateYouHave, .{ .v = app_mod.version }), .{ .size = 12, .color = th.muted });
    if (mo.notes.items.len > 0) {
        ui.text(c, L.text(.updateNotes), .{ .size = 11, .weight = .bold });
        ui.scroll(c, .{ .width = .fill, .height = .{ .px = 180 }, .padding = .xy(12, 8), .background = th.surface, .border = th.border, .radius = 6 });
        const res = ui.markdown(c, mo.notes.items, .{ .size = 12 });
        if (res.link) |url| _ = myzig.shell.openUrl(url);
        ui.end(c);
    }
    if (!mo.can_install) ui.text(c, L.text(.updateUnsigned), .{ .size = 12, .color = th.muted, .wrap = true });
    ui.row(c, .{ .gap = 8, .width = .fill, .align_items = .center });
    defer ui.end(c);
    if (ui.button(c, L.text(.updateSkip), .{ .variant = .ghost }).clicked) {
        if (mo.actions) |act| act.skip(act.ctx);
        mo.dialog.close();
    }
    ui.spacer(c);
    if (ui.button(c, L.text(.updateLater), .{}).clicked) mo.dialog.close();
    if (mo.can_install) {
        if (ui.button(c, L.text(.updateInstall), .{ .variant = .primary, .icon = ic.n("download") }).clicked) {
            if (mo.actions) |act| act.install(act.ctx);
        }
    } else if (ui.button(c, L.text(.updateOpenPage), .{ .variant = .primary, .icon = ic.n("external-link") }).clicked) openPage(v);
}

/// The row of a dialog's buttons, at its end; the caller closes it.
fn buttons(c: *ui.Context) void {
    ui.row(c, .{ .gap = 8, .width = .fill, .justify = .end });
}

fn mb(n: u64) f64 {
    return @as(f64, @floatFromInt(n)) / 1_000_000;
}

fn openPage(v: []const u8) void {
    var buf: [160]u8 = undefined;
    const url = mf.releasePage(&buf, v) catch return;
    _ = myzig.shell.openUrl(url);
}

/// The status bar's "Update 0.2.0", while a version waits.
pub fn badge(a: *App, c: *ui.Context) void {
    const mo = &a.update;
    if (!mo.pending() or mo.dialog.open) return;
    if (ui.button(c, L.t(c, .updateBadge, .{ .v = mo.version() }), .{ .variant = .ghost, .size = 11, .icon = ic.n("download") }).clicked) mo.dialog.show();
}

/// Settings' "Check now".
pub fn checkNow(a: *App, c: *ui.Context) void {
    const busy = a.update.kind == .checking or a.update.kind == .downloading;
    if (ui.button(c, L.text(.updateCheckNow), .{ .size = 12, .disabled = busy or a.update.actions == null }).clicked and !busy) {
        if (a.update.actions) |act| act.check(act.ctx);
    }
}
