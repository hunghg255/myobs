//! The dialogs: adding a source, renaming a scene, and About. Settings
//! are in `settings.zig`. After midulive's `src/ui/dialogs.rs` and
//! `src/ui/about.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const t = @import("../config/types.zig");
const app_mod = @import("../app.zig");
const App = app_mod.App;
const L = @import("../i18n.zig").L;
const dock = @import("dock.zig");

pub const based_on = "Based on Midulive by midudev (https://github.com/midudev/midulive)";

/// A field's title above it.
pub fn caption(c: *ui.Context, s: []const u8) void {
    ui.text(c, s, .{ .size = 12, .weight = .medium, .color = c.theme.muted });
}

pub fn view(a: *App, c: *ui.Context) void {
    addSource(a, c);
    rename(a, c);
    about(a, c);
}

fn valueCaption(k: t.SourceKind.Tag) ?[]const u8 {
    return switch (k) {
        .text => L.text(.textField),
        .color => L.text(.colorField),
        .image, .video => L.text(.pathField),
        .browser => L.text(.urlField),
        .countdown => L.text(.minutes),
        .window => L.text(.windowField),
        .camera => L.text(.cameraField),
        else => null,
    };
}

fn addSource(a: *App, c: *ui.Context) void {
    const d = ui.dialog(c, &a.add_source, .{ .width = .{ .px = 400 } }) orelse return;
    defer d.end();
    ui.column(c, .{ .gap = 10, .width = .fill });
    defer ui.end(c);
    ui.text(c, L.text(.addSource), .{ .size = 16, .weight = .bold });
    ui.row(c, .{ .gap = 8, .align_items = .center });
    ui.icon(c, @import("preview.zig").kindIcon(kindOf(a.add_kind, "")), .{ .size = 16, .color = c.theme.accent });
    ui.text(c, dock.kindLabel(a.add_kind), .{ .size = 13, .weight = .medium });
    ui.end(c);
    caption(c, L.text(.name));
    _ = ui.textField(c, &a.add_name, .{ .width = .fill, .label = L.text(.name) });
    if (valueCaption(a.add_kind)) |cap| {
        caption(c, cap);
        _ = ui.textField(c, &a.add_value, .{ .width = .fill, .label = cap });
    }
    if (!@import("preview.zig").captured(kindOf(a.add_kind, ""))) {
        ui.text(c, L.text(.notOnPlatform), .{ .size = 12, .color = c.theme.warning, .wrap = true });
    }
    ui.row(c, .{ .gap = 8, .justify = .end, .width = .fill });
    defer ui.end(c);
    if (ui.button(c, L.text(.cancel), .{}).clicked) a.add_source.close();
    if (ui.button(c, L.text(.add), .{ .variant = .primary }).clicked) {
        const scene = a.scene() orelse return;
        const name = std.mem.trim(u8, a.add_name.text(), " ");
        const kind = kindOf(a.add_kind, std.mem.trim(u8, a.add_value.text(), " "));
        if (a.profile.addSource(scene.id, if (name.len > 0) name else dock.kindLabel(a.add_kind), kind)) |id| {
            a.selected_source = id;
            a.commit();
        } else |_| {}
        a.add_source.close();
    }
}

/// A source of kind `k` from the dialog's value field.
pub fn kindOf(k: t.SourceKind.Tag, value: []const u8) t.SourceKind {
    return switch (k) {
        .display => .{ .display = .{} },
        // An X11 window id (`xwininfo`) on Linux, a title on Windows.
        .window => .{ .window = .{ .window_id = std.fmt.parseInt(u32, value, 0) catch 0, .title = value } },
        .camera => .{ .camera = .{ .device_id = value } },
        .image => .{ .image = .{ .path = value } },
        .video => .{ .video = .{ .path = value } },
        .color => .{ .color = .{ .rgb = parseRgb(value) orelse 0x1E1E2E } },
        .text => .{ .text = .{ .text = if (value.len > 0) value else "Text" } },
        .countdown => .{ .countdown = .{ .duration_secs = 60 * (std.fmt.parseInt(u64, value, 10) catch 5) } },
        .chat_feed => .{ .chat_feed = .{} },
        .browser => .{ .browser = .{ .url = value } },
        .alerts => .{ .alerts = .{} },
    };
}

/// "#RRGGBB" or "RRGGBB".
pub fn parseRgb(s: []const u8) ?u32 {
    const hex = if (std.mem.startsWith(u8, s, "#")) s[1..] else s;
    if (hex.len != 6) return null;
    return std.fmt.parseInt(u32, hex, 16) catch null;
}

fn rename(a: *App, c: *ui.Context) void {
    const d = ui.dialog(c, &a.rename, .{}) orelse return;
    defer d.end();
    ui.column(c, .{ .gap = 10, .width = .fill });
    defer ui.end(c);
    ui.text(c, L.text(.rename), .{ .size = 16, .weight = .bold });
    const r = ui.textField(c, &a.rename_buf, .{ .width = .fill, .label = L.text(.name) });
    ui.row(c, .{ .gap = 8, .justify = .end, .width = .fill });
    defer ui.end(c);
    if (ui.button(c, L.text(.cancel), .{}).clicked) a.rename.close();
    if (ui.button(c, L.text(.save), .{ .variant = .primary }).clicked or r.submitted) {
        const name = std.mem.trim(u8, a.rename_buf.text(), " ");
        if (name.len > 0) {
            a.profile.renameScene(a.rename_scene, name) catch {};
            a.commit();
        }
        a.rename.close();
    }
}

fn about(a: *App, c: *ui.Context) void {
    const d = ui.dialog(c, &a.about, .{}) orelse return;
    defer d.end();
    const th = c.theme;
    ui.column(c, .{ .gap = 8, .width = .fill, .align_items = .center });
    defer ui.end(c);
    ui.icon(c, ic.n("radio"), .{ .size = 40, .color = th.accent });
    ui.text(c, "myobs", .{ .size = 22, .weight = .bold });
    ui.text(c, L.t(c, .version, .{ .v = app_mod.version }), .{ .size = 12, .color = th.muted });
    ui.text(c, L.text(.tagline), .{ .size = 13 });
    // Midulive's GPL-3.0 section 7(b) term (NOTICE.md): this notice stays,
    // verbatim, in every language.
    ui.text(c, based_on, .{ .size = 12, .weight = .semibold, .wrap = true });
    ui.text(c, L.text(.license), .{ .size = 12, .color = th.muted });
    ui.text(c, L.text(.builtWith), .{ .size = 12, .color = th.muted });
    if (ui.button(c, L.text(.close), .{ .variant = .primary }).clicked) a.about.close();
}

test "colors parse" {
    try std.testing.expectEqual(@as(?u32, 0x1E1E2E), parseRgb("#1E1E2E"));
    try std.testing.expectEqual(@as(?u32, 0xff0000), parseRgb("ff0000"));
    try std.testing.expectEqual(@as(?u32, null), parseRgb("#12"));
}
