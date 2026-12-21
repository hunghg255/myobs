//! The main window: the title bar's controls, the canvases with the dock
//! under them, and the live panel at the side. After midulive's
//! `src/ui/main_view.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const session = @import("../engine/session.zig");
const preview = @import("preview.zig");
const dock = @import("dock.zig");
const live_panel = @import("live_panel.zig");
const dialogs = @import("dialogs.zig");
const settings = @import("settings.zig");

pub fn view(a: *App, c: *ui.Context) void {
    a.now_ms = @intFromFloat(ui.clock.now() * 1000);
    const th = c.theme;
    ui.column(c, .{ .width = .fill, .height = .fill, .background = th.background });
    defer ui.end(c);
    topBar(a, c);
    ui.row(c, .{ .width = .fill, .grow = 1 });
    {
        ui.column(c, .{ .grow = 1, .height = .fill });
        preview.view(a, c);
        dock.view(a, c);
        ui.end(c);
        live_panel.view(a, c);
    }
    ui.end(c);
    dialogs.view(a, c);
    settings.view(a, c);
    _ = ui.toasts(c, &a.toasts);
    // Elapsed times tick while live or recording.
    if (a.session.streaming or a.session.recording) c.frameIn(1);
}

fn topBar(a: *App, c: *ui.Context) void {
    const th = c.theme;
    ui.row(c, .{ .width = .fill, .height = .{ .px = 52 }, .align_items = .center, .gap = 10, .padding = .xy(16, 0), .background = th.surface, .border = th.border });
    defer ui.end(c);
    ui.icon(c, "radio", .{ .size = 18, .color = th.accent });
    ui.text(c, "myobs", .{ .size = 15, .weight = .bold });
    if (a.scene()) |s| ui.text(c, s.name, .{ .size = 13, .color = th.muted });
    ui.spacer(c);
    var buf: [24]u8 = undefined;
    if (a.session.streaming) {
        ui.badge(c, L.text(.live), th.danger);
        ui.text(c, session.formatElapsed(&buf, a.now_ms - a.session.stream_started_ms), .{ .size = 13, .mono = true });
    }
    if (a.session.recording) {
        ui.badge(c, L.text(.recording), th.danger);
        ui.text(c, session.formatElapsed(&buf, a.now_ms - a.session.record_started_ms), .{ .size = 13, .mono = true });
    }
    if (ui.button(c, "", .{ .variant = .ghost, .icon = "info" }).clicked) a.about.show();
    if (ui.button(c, L.text(.settings), .{ .variant = .ghost, .icon = "settings" }).clicked) settings.open(a);
    if (ui.button(c, if (a.session.recording) L.text(.stopRecord) else L.text(.record), .{ .icon = "circle-dot" }).clicked) toggleRecording(a);
    if (ui.button(c, if (a.session.streaming) L.text(.stopLive) else L.text(.goLive), .{ .variant = if (a.session.streaming) .danger else .primary, .icon = "radio" }).clicked) toggleStreaming(a);
}

fn toggleStreaming(a: *App) void {
    if (a.session.streaming) return a.session.stopStreaming();
    a.session.startStreaming(a.cfg().*, a.now_ms) catch |e| switch (e) {
        error.NoDestinations => a.toastError(L.text(.noEnabledDestinations)),
        error.EncoderUnavailable => a.toastError(L.text(.encoderMissing)),
        error.AlreadyRunning => {},
    };
}

fn toggleRecording(a: *App) void {
    if (a.session.recording) return a.session.stopRecording();
    a.session.startRecording(a.now_ms) catch |e| switch (e) {
        error.EncoderUnavailable => a.toastError(L.text(.encoderMissing)),
        else => {},
    };
}
