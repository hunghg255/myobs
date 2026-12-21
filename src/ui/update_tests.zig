//! The update dialog and badge, driven headlessly with `ui.Tester` and a
//! fake updater.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("../app.zig").App;
const main_view = @import("main_view.zig");
const update = @import("../update.zig");

const testing = std.testing;

const Fake = struct {
    checks: u32 = 0,
    installs: u32 = 0,
    skips: u32 = 0,
    relaunches: u32 = 0,

    fn of(ctx: *anyopaque) *Fake {
        return @ptrCast(@alignCast(ctx));
    }
    fn check(ctx: *anyopaque) void {
        of(ctx).checks += 1;
    }
    fn install(ctx: *anyopaque) void {
        of(ctx).installs += 1;
    }
    fn skip(ctx: *anyopaque) void {
        of(ctx).skips += 1;
    }
    fn relaunch(ctx: *anyopaque) void {
        of(ctx).relaunches += 1;
    }
    fn automatic(_: *anyopaque, _: bool) void {}

    fn actions(f: *Fake) update.Actions {
        return .{ .ctx = f, .check = check, .install = install, .skip = skip, .relaunch = relaunch, .automatic = automatic };
    }
};

test "a version found in the background waits in the badge; the dialog installs it" {
    const a = try testing.allocator.create(App);
    a.* = App.init(testing.allocator, testing.io);
    defer {
        a.deinit();
        testing.allocator.destroy(a);
    }
    try a.profile.initDefault();
    @import("icons.zig").install();
    var fake: Fake = .{};
    a.update.actions = fake.actions();
    a.update.can_install = true;
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    tr.frame();
    try testing.expect(!tr.containsText("Update 0.2.0"));

    a.update.apply(.{ .kind = .available, .version = "0.2.0", .notes = "- Recording quality", .background = true });
    tr.frame();
    try testing.expect(!a.update.dialog.open);
    try tr.clickText("Update 0.2.0");
    tr.frame();
    try testing.expect(tr.hasText("myobs 0.2.0 is available"));
    try testing.expect(tr.containsText("Recording quality"));
    try tr.clickText("Install");
    tr.frame();
    try testing.expectEqual(@as(u32, 1), fake.installs);

    a.update.apply(.{ .kind = .downloading, .done = 1_000_000, .total = 4_000_000 });
    tr.frame();
    try testing.expect(tr.hasText("1.0 / 4.0 MB"));
    a.update.apply(.{ .kind = .ready, .version = "0.2.0" });
    tr.frame();
    try testing.expect(tr.containsText("myobs 0.2.0 is installed"));
    // No restart while live.
    a.session.streaming = true;
    tr.frame();
    try testing.expect(tr.containsText("Stop the stream"));
    try tr.clickText("Restart now");
    tr.frame();
    try testing.expectEqual(@as(u32, 0), fake.relaunches);
    a.session.streaming = false;
    tr.frame();
    try tr.clickText("Restart now");
    tr.frame();
    try testing.expectEqual(@as(u32, 1), fake.relaunches);
}

test "a build without the signing key points to the release page" {
    const a = try testing.allocator.create(App);
    a.* = App.init(testing.allocator, testing.io);
    defer {
        a.deinit();
        testing.allocator.destroy(a);
    }
    try a.profile.initDefault();
    @import("icons.zig").install();
    var fake: Fake = .{};
    a.update.actions = fake.actions();
    a.update.can_install = false;
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    a.update.begin(true);
    tr.frame();
    try testing.expect(tr.hasText("Checking for updates…"));
    a.update.apply(.{ .kind = .available, .version = "0.2.0" });
    tr.frame();
    try testing.expect(tr.hasText("Open release page"));
    try testing.expect(!tr.hasText("Install"));
    try tr.clickText("Skip this version");
    tr.frame();
    try testing.expectEqual(@as(u32, 1), fake.skips);
    try testing.expect(!a.update.dialog.open);
}
