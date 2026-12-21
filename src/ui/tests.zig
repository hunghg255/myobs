//! The main window, driven headlessly with `ui.Tester`: no window is shown.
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

test "the window shows the scene, its sources and the panels" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try testing.expect(tr.hasText("Scene 1"));
    try testing.expect(tr.hasText("Screen"));
    try testing.expect(tr.hasText("Destinations"));
    try testing.expect(tr.hasText("Go live"));
}

test "adding a scene selects it" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try tr.clickText("Add scene");
    try testing.expectEqual(@as(usize, 2), a.profile.cfg.scenes.len);
    try testing.expectEqual(a.profile.cfg.scenes[1].id, a.profile.cfg.active_scene);
    try testing.expect(tr.hasText("Scene 2"));
}

test "going live without a destination says why" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try tr.clickText("Go live");
    try testing.expect(!a.session.streaming);
    try testing.expect(tr.hasText("Enable at least one destination with a stream key"));
}

test "a destination is added and edited in the live panel" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try tr.clickText("Add destination");
    try tr.clickText("Twitch");
    try testing.expectEqual(@as(usize, 1), a.profile.cfg.destinations.len);
    const d = a.profile.cfg.destinations[0];
    try testing.expectEqualStrings("rtmps://live.twitch.tv:443/app", d.server);
    try testing.expect(tr.hasText("Creator Dashboard → Settings → Stream"));
}

test "About credits Midulive" {
    const a = try fixture();
    defer done(a);
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    a.about.show();
    tr.frame();
    try testing.expect(tr.hasText(@import("dialogs.zig").based_on));
}

test "a drag on the canvas moves the source" {
    const a = try fixture();
    defer done(a);
    const scene = a.profile.cfg.active_scene;
    const id = try a.profile.addSource(scene, "Title", .{ .text = .{ .text = "Hello!", .size = 64 } });
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    const r = tr.findText("Hello!") orelse return error.TestUnexpectedResult;
    const before = a.profile.source(scene, id).?.x;
    tr.drag(r.x + 4, r.y + 4, r.x + 104, r.y + 54);
    const s = a.profile.source(scene, id).?;
    try testing.expectEqual(id, a.selected_source);
    try testing.expect(s.x > before + 100);
    try testing.expect(a.drag == null);
}

test "an Alerts source shows a test alert in the preview" {
    const a = try fixture();
    defer done(a);
    const scene = a.profile.cfg.active_scene;
    const id = try a.profile.addSource(scene, "Alerts", .{ .alerts = .{} });
    a.selected_source = id;
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try testing.expect(!tr.containsText("subscribed"));
    // The bell in the source's row sends one.
    a.hub.alerts.push(@import("../chat/alerts.zig").sample(0));
    tr.frame();
    try testing.expect(tr.hasText("Ada subscribed!"));
    try testing.expect(tr.hasText("Hello from the test alert!"));
}
