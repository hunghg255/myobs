//! The dock under the canvases: scenes, the scene's sources, the audio
//! mixer and the transition. After midulive's `src/ui/main_view.rs` (dock).
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const t = @import("../config/types.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const preview = @import("preview.zig");

pub fn view(a: *App, c: *ui.Context) void {
    ui.row(c, .{ .width = .fill, .height = .{ .px = 250 }, .gap = 12, .padding = .{ .left = 16, .right = 16, .bottom = 16 } });
    defer ui.end(c);
    panel(c, L.text(.scenes), 1);
    scenes(a, c);
    ui.end(c);
    panel(c, L.text(.sources), 1.8);
    sources(a, c);
    ui.end(c);
    panel(c, L.text(.audio), 1.1);
    mixer(a, c);
    ui.end(c);
    panel(c, L.text(.transition), 0.9);
    transition(a, c);
    ui.end(c);
}

/// A titled card; the caller ends it.
fn panel(c: *ui.Context, title: []const u8, grow: f32) void {
    const th = c.theme;
    _ = c.open(.{ .grow = grow, .width = .fill, .height = .fill, .background = th.surface, .border = th.border, .radius = 10, .padding = .all(10), .gap = 8, .clip = true }, null);
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = th.muted });
}

fn rowStyle(c: *ui.Context, selected: bool) ui.Style {
    return .{
        .direction = .row,
        .width = .fill,
        .gap = 6,
        .align_items = .center,
        .padding = .xy(8, 5),
        .radius = 6,
        .background = if (selected) c.theme.accent.alpha(0.18) else null,
    };
}

fn scenes(a: *App, c: *ui.Context) void {
    const p = &a.profile;
    _ = c.open(.{ .grow = 1, .width = .fill, .scroll = true, .gap = 2 }, "scene-list");
    var remove_id: ?u64 = null;
    for (p.cfg.scenes) |sc| {
        var kb: [24]u8 = undefined;
        const active = p.cfg.active_scene == sc.id;
        const row = c.open(rowStyle(c, active), std.fmt.bufPrint(&kb, "scene-{d}", .{sc.id}) catch null);
        const it = c.interact(row, .{});
        ui.text(c, sc.name, .{ .size = 13, .weight = if (active) .semibold else .regular });
        ui.spacer(c);
        if (it.hovered or active) {
            if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("pencil") }).clicked) {
                a.rename_scene = sc.id;
                a.rename_buf.set(sc.name);
                a.rename.show();
            }
            if (p.cfg.scenes.len > 1 and ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("trash-2") }).clicked) remove_id = sc.id;
        }
        c.end();
        if (it.clicked and !active) {
            p.cfg.active_scene = sc.id;
            a.selected_source = 0;
            a.commit();
        }
    }
    c.end();
    if (remove_id) |id| {
        p.removeScene(id);
        a.commit();
    }
    if (ui.button(c, L.text(.addScene), .{ .size = 12, .icon = ic.n("plus"), .width = .fill }).clicked) {
        const name = L.t(c, .sceneN, .{ .n = p.cfg.scenes.len + 1 });
        if (p.addScene(name)) |id| {
            p.cfg.active_scene = id;
            a.commit();
        } else |_| {}
    }
}

fn sources(a: *App, c: *ui.Context) void {
    const p = &a.profile;
    const scene = a.scene() orelse return;
    _ = c.open(.{ .grow = 1, .width = .fill, .scroll = true, .gap = 2 }, "source-list");
    if (scene.sources.len == 0) ui.text(c, L.text(.noSources), .{ .size = 12, .color = c.theme.muted });
    // Front first, as layers are listed.
    var i = scene.sources.len;
    var action: enum { none, remove, up, down, dup } = .none;
    var target: u64 = 0;
    while (i > 0) {
        i -= 1;
        const s = &scene.sources[i];
        var kb: [24]u8 = undefined;
        const selected = a.selected_source == s.id;
        const row = c.open(rowStyle(c, selected), std.fmt.bufPrint(&kb, "source-{d}", .{s.id}) catch null);
        const it = c.interact(row, .{});
        ui.icon(c, preview.kindIcon(s.kind), .{ .size = 13, .frame = 18, .color = if (preview.captured(s.kind)) c.theme.text else c.theme.muted });
        ui.text(c, s.name, .{ .size = 13, .color = if (s.visible) c.theme.text else c.theme.muted });
        ui.spacer(c);
        if (it.hovered or selected) {
            if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("chevron-up") }).clicked) {
                action = .up;
                target = s.id;
            }
            if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("chevron-down") }).clicked) {
                action = .down;
                target = s.id;
            }
            if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("copy") }).clicked) {
                action = .dup;
                target = s.id;
            }
            if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("trash-2") }).clicked) {
                action = .remove;
                target = s.id;
            }
        }
        // An alert to see how the source looks: each kind in turn.
        if (s.kind == .alerts and ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = ic.n("bell") }).clicked) {
            a.hub.alerts.push(@import("../chat/alerts.zig").sample(a.test_alerts));
            a.test_alerts +%= 1;
        }
        if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = if (s.locked) ic.n("lock") else ic.n("lock-open") }).clicked) {
            s.locked = !s.locked;
            a.commit();
        }
        if (ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = if (s.visible) ic.n("eye") else ic.n("eye-off") }).clicked) {
            s.visible = !s.visible;
            a.commit();
        }
        c.end();
        if (it.clicked) a.selected_source = s.id;
    }
    c.end();
    switch (action) {
        .none => {},
        .remove => p.removeSource(scene.id, target),
        .up => p.moveSource(scene.id, target, 1),
        .down => p.moveSource(scene.id, target, -1),
        .dup => if (p.duplicateSource(scene.id, target) catch null) |id| {
            a.selected_source = id;
        },
    }
    if (action != .none) a.commit();
    addSourceMenu(a, c);
}

pub const kinds = [_]t.SourceKind.Tag{ .display, .window, .camera, .image, .video, .color, .text, .countdown, .chat_feed, .alerts, .browser };

pub fn kindLabel(k: t.SourceKind.Tag) []const u8 {
    return switch (k) {
        .display => L.text(.srcDisplay),
        .window => L.text(.srcWindow),
        .camera => L.text(.srcCamera),
        .image => L.text(.srcImage),
        .video => L.text(.srcVideo),
        .color => L.text(.srcColor),
        .text => L.text(.srcText),
        .countdown => L.text(.srcCountdown),
        .chat_feed => L.text(.srcChatFeed),
        .alerts => L.text(.srcAlerts),
        .browser => L.text(.srcBrowser),
    };
}

fn addSourceMenu(a: *App, c: *ui.Context) void {
    if (ui.menuButton(c, L.text(.addSource), &a.add_source_menu, .{ .size = 12, .width = .fill })) |m| {
        defer m.end();
        for (kinds) |k| if (m.item(kindLabel(k), .{})) {
            a.add_kind = k;
            a.add_name.set(kindLabel(k));
            a.add_value.set(switch (k) {
                .text => "Hello!",
                .color => "#1E1E2E",
                .countdown => "5",
                .browser => "https://",
                else => "",
            });
            a.add_source.show();
        };
    }
}

fn mixer(a: *App, c: *ui.Context) void {
    const au = &a.cfg().audio;
    const levels = @import("../engine/levels.zig");
    // While live, the meters show what the encoder sends: volumes change
    // at once where ffmpeg can, else at the next start.
    const live = a.live.active();
    const sent = if (live) a.live.audio else au.*;
    // Peaks rise at once and fall about 1.5 meters a second, as OBS's do.
    const now = levels.nowMs(a.io);
    const dt: f32 = 1.0 / 20.0;
    const peaks = [2]f32{ a.levels.get(.mic, now), a.levels.get(.system, now) };
    const targets = [2]f32{
        levels.fill(peaks[0], sent.mic_volume, sent.mic_muted),
        levels.fill(peaks[1], sent.system_volume, sent.system_muted),
    };
    // A peak at full scale before the volume: the input itself clips.
    const clips = [2]bool{ a.clip.update(0, peaks[0], now), a.clip.update(1, peaks[1], now) };
    var moving = false;
    for (&a.meters, targets) |*m, target| {
        m.* = if (target >= m.*) target else @max(target, m.* - 1.5 * dt);
        if (m.* > 0.001) moving = true;
    }
    var changed = false;
    changed = channel(c, L.text(.mic), &au.mic_volume, &au.mic_muted, a.meters[0], clips[0]) or changed;
    if (ui.toggle(c, L.text(.voiceProcessing), &au.voice_processing)) changed = true;
    changed = channel(c, L.text(.systemAudio), &au.system_volume, &au.system_muted, a.meters[1], clips[1]) or changed;
    if (changed) a.commit();
    if (changed and live) a.live.setAudio(au.*);
    if (live and !sameMix(a.live.audio, au.*))
        ui.text(c, L.text(.audioNextLive), .{ .size = 11, .color = c.theme.warning, .wrap = true });
    // The levels come from another thread: look again while they move.
    if (a.levels.fresh(now) or moving or clips[0] or clips[1]) c.frameIn(dt);
}

fn sameMix(x: @import("../config/types.zig").AudioSettings, y: @import("../config/types.zig").AudioSettings) bool {
    return x.mic_volume == y.mic_volume and x.mic_muted == y.mic_muted and x.system_volume == y.system_volume and x.system_muted == y.system_muted and x.voice_processing == y.voice_processing;
}

fn channel(c: *ui.Context, title: []const u8, volume: *f32, muted: *bool, level: f32, clip: bool) bool {
    const th = c.theme;
    ui.column(c, .{ .width = .fill, .gap = 4 });
    defer ui.end(c);
    ui.row(c, .{ .width = .fill, .align_items = .center, .gap = 6 });
    ui.text(c, title, .{ .size = 12 });
    if (clip) ui.text(c, L.text(.clipping), .{ .size = 10, .weight = .bold, .color = th.danger });
    ui.spacer(c);
    ui.textf(c, .{ .size = 11, .color = th.muted, .mono = true }, "{d:.0} %", .{volume.* * 100});
    const mute = ui.button(c, "", .{ .variant = .ghost, .size = 11, .icon = if (muted.*) ic.n("volume-x") else ic.n("volume-2") }).clicked;
    ui.end(c);
    if (mute) muted.* = !muted.*;
    ui.meter(c, level, .{ .width = .fill, .warning = 0.7, .critical = 0.9 });
    const moved = ui.slider(c, volume, .{ .min = 0, .max = 1, .width = .fill });
    return mute or moved;
}

const transition_kinds = [_]t.TransitionKind{ .cut, .fade, .fade_to_black };

fn transition(a: *App, c: *ui.Context) void {
    const tr = &a.cfg().transition;
    const labels = [_][]const u8{ L.text(.cut), L.text(.fade), L.text(.fadeToBlack) };
    var sel: usize = @intFromEnum(tr.kind);
    if (ui.select(c, &sel, &labels, &a.transition_box, .{ .width = .fill, .size = 13 }).changed) {
        tr.kind = transition_kinds[sel];
        a.commit();
    }
    if (tr.kind == .cut) return;
    var dlabels: [t.transition_durations.len][]const u8 = undefined;
    var dsel: usize = 1;
    for (t.transition_durations, 0..) |d, i| {
        dlabels[i] = L.t(c, .durationMs, .{ .ms = d });
        if (d == tr.duration_ms) dsel = i;
    }
    if (ui.select(c, &dsel, &dlabels, &a.duration_box, .{ .width = .fill, .size = 13 }).changed) {
        tr.duration_ms = t.transition_durations[dsel];
        a.commit();
    }
}
