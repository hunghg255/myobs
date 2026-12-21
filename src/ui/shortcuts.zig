//! The keyboard shortcuts. Command is Control off macOS. They are off
//! while a dialog or the settings are open; Delete and the arrows are
//! left to a text field that has the keyboard. After midulive's
//! shortcuts in `src/ui/main_view.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const S = ui.Shortcut;
const App = @import("../app.zig").App;

pub const Action = enum {
    undo,
    redo,
    redo_y,
    remove,
    remove_back,
    duplicate,
    forward,
    backward,
    lock,
    hide,
    deselect,
    nudge_left,
    nudge_right,
    nudge_up,
    nudge_down,
    far_left,
    far_right,
    far_up,
    far_down,
    settings,
    record,
};

/// Each action's keys.
pub fn keys(act: Action) S {
    return switch (act) {
        .undo => .{ .key = 'z', .cmd = true },
        .redo => .{ .key = 'z', .cmd = true, .shift = true },
        .redo_y => .{ .key = 'y', .cmd = true },
        .remove => .{ .key = S.delete },
        .remove_back => .{ .key = S.backspace },
        .duplicate => .{ .key = 'd', .cmd = true },
        .forward => .{ .key = ']', .cmd = true },
        .backward => .{ .key = '[', .cmd = true },
        .lock => .{ .key = 'l', .cmd = true },
        .hide => .{ .key = 'h', .cmd = true, .shift = true },
        .deselect => .{ .key = S.escape },
        .nudge_left => .{ .key = S.left },
        .nudge_right => .{ .key = S.right },
        .nudge_up => .{ .key = S.up },
        .nudge_down => .{ .key = S.down },
        .far_left => .{ .key = S.left, .shift = true },
        .far_right => .{ .key = S.right, .shift = true },
        .far_up => .{ .key = S.up, .shift = true },
        .far_down => .{ .key = S.down, .shift = true },
        .settings => .{ .key = ',', .cmd = true },
        .record => .{ .key = 'r', .cmd = true, .shift = true },
    };
}

pub fn handle(a: *App, c: *ui.Context) void {
    if (a.settings.open or a.about.open or a.add_source.open or a.rename.open) return;
    // Command 1 to 9: the scenes, in order.
    for (1..10) |n| if (c.shortcut(.{ .key = @intCast('0' + n), .cmd = true })) {
        const scenes = a.cfg().scenes;
        if (n <= scenes.len) {
            a.cfg().active_scene = scenes[n - 1].id;
            a.selected_source = 0;
            a.commit();
        }
        return;
    };
    inline for (comptime std.enums.values(Action)) |act| {
        if (c.shortcut(keys(act))) return run(a, act);
    }
}

pub fn run(a: *App, act: Action) void {
    switch (act) {
        .undo => _ = a.undo(false),
        .redo, .redo_y => _ = a.undo(true),
        .settings => @import("settings.zig").open(a),
        .record => @import("main_view.zig").toggleRecording(a),
        .deselect => a.selected_source = 0,
        else => source(a, act),
    }
}

/// The actions on the selected source.
fn source(a: *App, act: Action) void {
    const scene = a.scene() orelse return;
    const s = a.selectedSource() orelse return;
    const p = &a.profile;
    switch (act) {
        .remove, .remove_back => {
            p.removeSource(scene.id, s.id);
            a.selected_source = 0;
        },
        .duplicate => if (p.duplicateSource(scene.id, s.id) catch null) |id| {
            a.selected_source = id;
        },
        .forward => p.moveSource(scene.id, s.id, 1),
        .backward => p.moveSource(scene.id, s.id, -1),
        .lock => s.locked = !s.locked,
        .hide => s.visible = !s.visible,
        else => {
            if (s.locked) return;
            const step: f32 = switch (act) {
                .far_left, .far_right, .far_up, .far_down => 10,
                else => 1,
            };
            switch (act) {
                .nudge_left, .far_left => s.x -= step,
                .nudge_right, .far_right => s.x += step,
                .nudge_up, .far_up => s.y -= step,
                else => s.y += step,
            }
        },
    }
    a.commit();
}
