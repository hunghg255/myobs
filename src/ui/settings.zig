//! Settings: language and updates, the canvases' video, and the encoder
//! and recording. Destinations are edited in the live panel. After
//! midulive's `src/ui/settings.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("../config/types.zig");
const App = @import("../app.zig").App;
const i18n = @import("../i18n.zig");
const L = i18n.L;
const caption = @import("dialogs.zig").caption;

const languages = [_]?t.Language{ null, .en, .es, .vi };
const encoders = [_]t.EncoderKind{ .h264_hardware, .hevc_hardware, .h264_software };

/// Fills the fields from the profile, then shows the dialog.
pub fn open(a: *App) void {
    const cfg = a.cfg();
    a.lang_sel = for (languages, 0..) |l, i| {
        if (l == cfg.ui.language) break i;
    } else 0;
    a.res_sel = for (t.resolutions, 0..) |r, i| {
        if (r.w == cfg.video.width and r.h == cfg.video.height) break i;
    } else 1;
    a.vres_sel = for (t.vertical_resolutions, 0..) |r, i| {
        if (r.w == cfg.vertical.width and r.h == cfg.vertical.height) break i;
    } else 1;
    a.fps_sel = std.mem.indexOfScalar(u32, &t.frame_rates, cfg.video.fps) orelse 2;
    a.abr_sel = std.mem.indexOfScalar(u32, &t.audio_bitrates, cfg.output.audio_bitrate_kbps) orelse 2;
    a.enc_sel = std.mem.indexOfScalar(t.EncoderKind, &encoders, cfg.output.encoder) orelse 0;
    a.rq_sel = @intFromEnum(cfg.output.record_quality);
    a.vbitrate = @floatFromInt(cfg.output.video_bitrate_kbps);
    a.record_dir.set(cfg.output.record_dir);
    @import("accounts_view.zig").load(a);
    a.settings.show();
}

pub fn view(a: *App, c: *ui.Context) void {
    const d = ui.dialog(c, &a.settings, .{ .width = .{ .px = 500 } }) orelse return;
    defer d.end();
    ui.column(c, .{ .gap = 12, .width = .fill });
    defer ui.end(c);
    ui.text(c, L.text(.settings), .{ .size = 16, .weight = .bold });
    _ = ui.tabs(c, &.{ L.text(.general), L.text(.accounts), L.text(.appearance), L.text(.video), L.text(.output) }, &a.settings_tab, .{});
    var changed = false;
    switch (a.settings_tab) {
        0 => changed = general(a, c),
        1 => changed = @import("accounts_view.zig").view(a, c),
        2 => changed = @import("appearance.zig").view(a, c),
        3 => changed = video(a, c),
        else => changed = output(a, c),
    }
    if (changed) a.commit();
    ui.row(c, .{ .justify = .end, .width = .fill });
    defer ui.end(c);
    if (ui.button(c, L.text(.close), .{ .variant = .primary }).clicked) a.settings.close();
}

fn general(a: *App, c: *ui.Context) bool {
    const cfg = a.cfg();
    var changed = false;
    caption(c, L.text(.language));
    const labels = [_][]const u8{ L.text(.systemLanguage), "English", "Español", "Tiếng Việt" };
    if (ui.select(c, &a.lang_sel, &labels, &a.lang_box, .{ .width = .{ .px = 220 } }).changed) {
        cfg.ui.language = languages[a.lang_sel];
        i18n.apply(a.gpa, cfg.ui.language);
        c.changed = true;
        changed = true;
    }
    ui.row(c, .{ .gap = 12, .align_items = .center });
    if (ui.toggle(c, L.text(.checkUpdates), &cfg.check_updates)) {
        changed = true;
        if (a.update.actions) |act| act.automatic(act.ctx, cfg.check_updates);
    }
    @import("update_view.zig").checkNow(a, c);
    ui.end(c);
    caption(c, L.text(.importObs));
    ui.text(c, L.text(.importObsHint), .{ .size = 12, .color = c.theme.muted, .wrap = true });
    if (ui.button(c, L.text(.importObsButton), .{ .size = 12, .icon = @import("icons.zig").n("folder-open"), .disabled = a.session.streaming or a.session.recording }).clicked) {
        importObs(a);
        c.changed = true;
    }
    return changed;
}

fn video(a: *App, c: *ui.Context) bool {
    const cfg = a.cfg();
    var changed = false;
    caption(c, L.text(.resolution));
    var rl: [t.resolutions.len][]const u8 = undefined;
    for (t.resolutions, 0..) |r, i| rl[i] = r.label;
    if (ui.select(c, &a.res_sel, &rl, &a.res_box, .{ .width = .{ .px = 260 } }).changed) {
        cfg.video.width = t.resolutions[a.res_sel].w;
        cfg.video.height = t.resolutions[a.res_sel].h;
        changed = true;
    }
    caption(c, L.text(.frameRate));
    var fl: [t.frame_rates.len][]const u8 = undefined;
    for (t.frame_rates, 0..) |f, i| fl[i] = c.print("{d} fps", .{f});
    if (ui.select(c, &a.fps_sel, &fl, &a.fps_box, .{ .width = .{ .px = 140 } }).changed) {
        cfg.video.fps = t.frame_rates[a.fps_sel];
        changed = true;
    }
    if (ui.toggle(c, L.text(.verticalCanvas), &cfg.vertical.enabled)) changed = true;
    if (cfg.vertical.enabled) {
        var vl: [t.vertical_resolutions.len][]const u8 = undefined;
        for (t.vertical_resolutions, 0..) |r, i| vl[i] = r.label;
        if (ui.select(c, &a.vres_sel, &vl, &a.vres_box, .{ .width = .{ .px = 220 } }).changed) {
            cfg.vertical.width = t.vertical_resolutions[a.vres_sel].w;
            cfg.vertical.height = t.vertical_resolutions[a.vres_sel].h;
            changed = true;
        }
    }
    return changed;
}

fn output(a: *App, c: *ui.Context) bool {
    const cfg = a.cfg();
    const out = &cfg.output;
    var changed = false;
    caption(c, L.text(.encoder));
    const el = [_][]const u8{ "H.264 (hardware)", "HEVC (hardware)", "H.264 (software)" };
    if (ui.select(c, &a.enc_sel, &el, &a.enc_box, .{ .width = .{ .px = 220 } }).changed) {
        out.encoder = encoders[a.enc_sel];
        changed = true;
    }
    caption(c, L.text(.videoBitrate));
    ui.row(c, .{ .gap = 10, .align_items = .center, .width = .fill });
    if (ui.slider(c, &a.vbitrate, .{ .min = 1000, .max = 20000, .width = .{ .px = 260 } })) {
        out.video_bitrate_kbps = @intFromFloat(@round(a.vbitrate / 250) * 250);
        changed = true;
    }
    ui.text(c, L.t(c, .kbps, .{ .n = out.video_bitrate_kbps }), .{ .size = 12, .mono = true });
    ui.end(c);
    caption(c, L.text(.audioBitrate));
    var al: [t.audio_bitrates.len][]const u8 = undefined;
    for (t.audio_bitrates, 0..) |b, i| al[i] = L.t(c, .kbps, .{ .n = b });
    if (ui.select(c, &a.abr_sel, &al, &a.abr_box, .{ .width = .{ .px = 140 } }).changed) {
        out.audio_bitrate_kbps = t.audio_bitrates[a.abr_sel];
        changed = true;
    }
    if (ui.toggle(c, L.text(.autoReconnect), &out.auto_reconnect)) changed = true;
    if (ui.toggle(c, L.text(.dynamicBitrate), &out.dynamic_bitrate)) changed = true;
    caption(c, L.text(.recordFormat));
    var fmt: usize = @intFromEnum(out.record_format);
    if (ui.segmented(c, &.{ "MP4", "FLV" }, &fmt)) {
        out.record_format = @enumFromInt(fmt);
        changed = true;
    }
    caption(c, L.text(.recordQuality));
    const ql = [_][]const u8{ L.text(.recSameAsStream), L.text(.recHigh), L.text(.recVeryHigh), L.text(.recLossless) };
    if (ui.select(c, &a.rq_sel, &ql, &a.rq_box, .{ .width = .{ .px = 220 } }).changed) {
        out.record_quality = @enumFromInt(a.rq_sel);
        changed = true;
    }
    if (out.record_quality != .same_as_stream) {
        caption(c, L.text(.recordCodec));
        var codec: usize = @intFromEnum(out.record_codec);
        if (ui.segmented(c, &.{ "H.264", "HEVC" }, &codec)) {
            out.record_codec = @enumFromInt(codec);
            changed = true;
        }
    }
    caption(c, L.text(.recordFolder));
    if (ui.textField(c, &a.record_dir, .{ .width = .fill, .placeholder = "~/Videos", .label = L.text(.recordFolder) }).changed) {
        out.record_dir = a.profile.dupe(a.record_dir.text()) catch out.record_dir;
        changed = true;
    }
    return changed;
}

/// Adds OBS's active scene collection to the profile, and says how it went.
fn importObs(a: *App) void {
    const backend = @import("../engine/backend.zig");
    const dir = backend.obs_dir orelse return a.toastError(L.text(.importObsNone));
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const coll = @import("../config/obs_files.zig").readActive(arena.allocator(), a.io, dir) catch
        return a.toastError(L.text(.importObsNone));
    const r = @import("../config/obs_import.zig").import(&a.profile, arena.allocator(), coll.json, coll.base) catch |e| {
        _ = a.toasts.add(.{ .title = L.text(.importObsFailed), .description = @errorName(e), .kind = .@"error", .timeout = 6 });
        return;
    };
    a.commit();
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{d} scenes, {d} sources ({d} skipped)", .{ r.scenes, r.sources, r.skipped }) catch "";
    _ = a.toasts.add(.{ .title = L.text(.importObsDone), .description = msg, .kind = .success, .timeout = 6 });
}
