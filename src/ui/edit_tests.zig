//! Undo, redo, the keyboard shortcuts and the crop handles, driven
//! headlessly with `ui.Tester`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("../app.zig").App;
const main_view = @import("main_view.zig");

const testing = std.testing;

fn fixture() !*App {
    const a = try testing.allocator.create(App);
    a.* = App.init(testing.allocator, testing.io);
    try a.profile.initDefault();
    @import("icons.zig").install();
    return a;
}

fn done(a: *App) void {
    a.deinit();
    testing.allocator.destroy(a);
}

/// Far enough apart in time that each edit is a step of its own.
fn later(a: *App) void {
    a.history.last_ms = std.math.minInt(i64) / 2;
}

test "shortcuts edit the selected source; undo and redo put it back" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    const scene = a.scene().?.id;
    const first = a.scene().?.sources[0].id;
    a.selected_source = first;

    // Arrows nudge by one pixel, with Shift by ten.
    try testing.expect(tr.shortcut(.{ .key = ui.Shortcut.right }));
    later(a);
    try testing.expect(tr.shortcut(.{ .key = ui.Shortcut.down, .shift = true }));
    const s = a.profile.source(scene, first).?;
    try testing.expectEqual(@as(f32, 1), s.x);
    try testing.expectEqual(@as(f32, 10), s.y);

    // Duplicate, then delete the copy.
    later(a);
    try testing.expect(tr.shortcut(.{ .key = 'd', .cmd = true }));
    try testing.expectEqual(@as(usize, 2), a.scene().?.sources.len);
    try testing.expect(a.selected_source != first);
    later(a);
    try testing.expect(tr.shortcut(.{ .key = ui.Shortcut.delete }));
    try testing.expectEqual(@as(usize, 1), a.scene().?.sources.len);

    // Undo three times: the copy is back, then gone, then the move down.
    try testing.expect(tr.shortcut(.{ .key = 'z', .cmd = true }));
    try testing.expectEqual(@as(usize, 2), a.scene().?.sources.len);
    try testing.expect(tr.shortcut(.{ .key = 'z', .cmd = true }));
    try testing.expectEqual(@as(usize, 1), a.scene().?.sources.len);
    try testing.expect(tr.shortcut(.{ .key = 'z', .cmd = true }));
    try testing.expectEqual(@as(f32, 0), a.profile.source(scene, first).?.y);
    // Redo with Command Shift Z and Command Y.
    try testing.expect(tr.shortcut(.{ .key = 'z', .cmd = true, .shift = true }));
    try testing.expectEqual(@as(f32, 10), a.profile.source(scene, first).?.y);
    try testing.expect(tr.shortcut(.{ .key = 'y', .cmd = true }));
    try testing.expectEqual(@as(usize, 2), a.scene().?.sources.len);

    // Locked sources do not move; Escape clears the selection.
    a.selected_source = first;
    try testing.expect(tr.shortcut(.{ .key = 'l', .cmd = true }));
    try testing.expect(a.profile.source(scene, first).?.locked);
    try testing.expect(tr.shortcut(.{ .key = ui.Shortcut.left }));
    try testing.expectEqual(@as(f32, 1), a.profile.source(scene, first).?.x);
    try testing.expect(tr.shortcut(.{ .key = ui.Shortcut.escape }));
    try testing.expectEqual(@as(u64, 0), a.selected_source);
}

test "Command and a digit switch scenes; the undo button follows the history" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try tr.clickText("Add scene");
    try testing.expect(a.history.canUndo());
    const first = a.cfg().scenes[0].id;
    later(a);
    try testing.expect(tr.shortcut(.{ .key = '1', .cmd = true }));
    try testing.expectEqual(first, a.cfg().active_scene);
    // No third scene: nothing changes.
    try testing.expect(tr.shortcut(.{ .key = '3', .cmd = true }));
    try testing.expectEqual(first, a.cfg().active_scene);
    // While the settings are open, shortcuts are theirs.
    a.settings.open = true;
    try testing.expect(!tr.shortcut(.{ .key = 'z', .cmd = true }));
}

test "a crop handle crops the selected source; undo puts it back" {
    const a = try fixture();
    defer done(a);
    const scene = a.scene().?.id;
    const id = try a.profile.addSource(scene, "Title", .{ .text = .{ .text = "Hello!", .size = 64 } });
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    a.selected_source = id;
    tr.frame();
    // Where the canvas is, and its scale, from its label and the text
    // centred in the source's box.
    const s0 = a.profile.source(scene, id).?.*;
    const label = tr.findText("Horizontal · 1920×1080") orelse return error.TestUnexpectedResult;
    const text = tr.findText("Hello!") orelse return error.TestUnexpectedResult;
    const left = label.x;
    const top = label.y + label.h + 6;
    const scale = (text.x + text.w / 2 - left) / (s0.x + s0.w / 2);
    const hx0 = left + s0.x * scale;
    const hy = top + (s0.y + s0.h / 2) * scale;
    // The handle, found by pressing along the box's left edge.
    const hx = for (0..24) |k| {
        const px = hx0 - 4 + @as(f32, @floatFromInt(k));
        tr.moveTo(px, hy);
        tr.ctx.pointerDown();
        tr.frame();
        const hit = if (a.drag) |d| d.edge == .left else false;
        tr.ctx.pointerUp();
        tr.frame();
        a.selected_source = id;
        tr.frame();
        if (hit) break px;
    } else return error.TestUnexpectedResult;
    later(a);
    tr.drag(hx, hy, hx + 50 * scale, hy);
    const s = a.profile.source(scene, id).?;
    try testing.expect(s.crop.left > 40 and s.crop.left < 60);
    try testing.expectEqual(s0.x + s.crop.left, s.x);
    try testing.expectEqual(s0.w - s.crop.left, s.w);
    try testing.expect(a.drag == null);
    try testing.expect(tr.shortcut(.{ .key = 'z', .cmd = true }));
    try testing.expectEqual(@as(f32, 0), a.profile.source(scene, id).?.crop.left);
}
