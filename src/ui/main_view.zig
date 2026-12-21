//! The main window: the title bar's controls, the canvases with the dock
//! under them, and the live panel at the side. After midulive's
//! `src/ui/main_view.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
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
    if (a.theme.to == null) a.applyLook();
    // The history starts from the profile as loaded.
    if (a.history.current == null) a.history.reset(&a.profile) catch {};
    a.theme.apply(c);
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
    @import("status_bar.zig").view(a, c);
    @import("shortcuts.zig").handle(a, c);
    dialogs.view(a, c);
    settings.view(a, c);
    @import("update_view.zig").dialog(a, c);
    @import("accounts_view.zig").pump(a, c);
    monitorAudio(a);
    _ = ui.toasts(c, &a.toasts);
    // Elapsed times and destination states tick while live or recording;
    // the pipeline follows the scene's edits.
    if (a.session.streaming or a.session.recording) {
        a.live.update(a.cfg().*, a.scene());
        a.live.setAudio(a.cfg().audio);
        c.frameIn(1);
    }
}

fn topBar(a: *App, c: *ui.Context) void {
    const th = c.theme;
    ui.row(c, .{ .width = .fill, .height = .{ .px = 52 }, .align_items = .center, .gap = 10, .padding = .xy(16, 0), .background = th.surface, .border = th.border });
    defer ui.end(c);
    // The mark: the brand's color, the icon in its ink.
    ui.column(c, .{ .width = .{ .px = 28 }, .height = .{ .px = 28 }, .radius = 8, .align_items = .center, .justify = .center, .background = th.accent });
    ui.icon(c, ic.n("radio"), .{ .size = 16, .color = th.accent_text });
    ui.end(c);
    ui.text(c, "myobs", .{ .size = 15, .weight = .bold });
    ui.text(c, "/", .{ .size = 13, .color = th.border });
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
    if (ui.button(c, "", .{ .variant = .ghost, .icon = ic.n("undo-2"), .disabled = !a.history.canUndo() }).clicked) _ = a.undo(false);
    if (ui.button(c, "", .{ .variant = .ghost, .icon = ic.n("redo-2"), .disabled = !a.history.canRedo() }).clicked) _ = a.undo(true);
    if (ui.button(c, "", .{ .variant = .ghost, .icon = ic.n("info") }).clicked) a.about.show();
    if (ui.button(c, L.text(.settings), .{ .variant = .ghost, .icon = ic.n("settings") }).clicked) settings.open(a);
    if (ui.button(c, if (a.session.recording) L.text(.stopRecord) else L.text(.record), .{ .icon = ic.n("circle-dot") }).clicked) toggleRecording(a);
    if (ui.button(c, if (a.session.streaming) L.text(.stopLive) else L.text(.goLive), .{ .variant = if (a.session.streaming) .danger else .primary, .icon = ic.n("radio") }).clicked) toggleStreaming(a);
}

/// Measures the audio while no encoder has the devices (real app only).
fn monitorAudio(a: *App) void {
    const backend = @import("../engine/backend.zig");
    if (a.dir == null or !backend.capabilities.encoder) return;
    if (a.live.active()) return a.monitor.stop();
    a.monitor.ensure(backend.ffmpeg_path, a.cfg().audio, backend.fake_capture, &a.levels);
}

pub fn toggleStreaming(a: *App) void {
    if (a.session.streaming) {
        std.log.info("stream stopped", .{});
        a.live.stopStreaming();
        return a.session.stopStreaming();
    }
    a.session.startStreaming(a.cfg().*, a.now_ms) catch |e| return switch (e) {
        error.NoDestinations => a.toastError(L.text(.noEnabledDestinations)),
        error.EncoderUnavailable => a.toastError(L.text(.encoderMissing)),
        error.AlreadyRunning => {},
    };
    // The encoder takes the devices: the monitor lets them go first.
    a.monitor.stop();
    a.live.startStreaming(a.cfg().*, a.scene()) catch |e| {
        a.session.stopStreaming();
        return failed(a, L.text(.streamFailed), e);
    };
    var n: usize = 0;
    for (a.cfg().destinations) |d| n += @intFromBool(d.enabled);
    std.log.info("live to {d} destination(s)", .{n});
    if (a.cfg().accounts.chat_on_live and !a.hub.connected())
        _ = a.hub.connect(&a.accounts, a.cfg().accounts, a.youtubeCredentials(), a.twitchClientId());
}

pub fn toggleRecording(a: *App) void {
    if (a.session.recording) {
        std.log.info("recording stopped", .{});
        a.live.stopRecording();
        return a.session.stopRecording();
    }
    a.session.startRecording(a.now_ms) catch |e| return switch (e) {
        error.EncoderUnavailable => a.toastError(L.text(.encoderMissing)),
        else => {},
    };
    const wall: i64 = @intCast(@divTrunc(std.Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s));
    a.monitor.stop();
    a.live.startRecording(a.cfg().*, a.scene(), wall) catch |e| {
        a.session.stopRecording();
        return failed(a, L.text(.recordFailed), e);
    };
    std.log.info("recording started", .{});
}

fn failed(a: *App, title: []const u8, e: anyerror) void {
    std.log.warn("{s}: {t}", .{ title, e });
    _ = a.toasts.add(.{ .title = title, .description = @errorName(e), .kind = .@"error", .timeout = 6 });
}
