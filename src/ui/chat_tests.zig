//! The chat tab, driven headlessly: messages with badges, emotes and a
//! Super Chat, their pictures put in the cache as if fetched.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("../app.zig").App;
const main_view = @import("main_view.zig");
const pictures = @import("../chat/pictures.zig");

const testing = std.testing;

test "the chat shows badges, emotes and paid messages" {
    const a = try testing.allocator.create(App);
    a.* = App.init(testing.allocator, testing.io);
    defer {
        a.deinit();
        testing.allocator.destroy(a);
    }
    try a.profile.initDefault();
    @import("icons.zig").install();
    const chat = &a.hub.chat;
    const kappa = "https://cdn.test/emoticons/v2/25/static/dark/2.0";
    try a.hub.pictures.put(kappa, pictures.tiny_png);
    chat.push(.{ .source = .twitch, .author = "Ada", .text = "hello Kappa and a long line that wraps around the panel Kappa end", .color = 0x1E90FF, .emotes = &.{ .{ .start = 6, .end = 11, .url = kappa }, .{ .start = 56, .end = 61, .url = kappa } }, .badges = &.{ .{ .kind = .broadcaster, .id = "broadcaster/1" }, .{ .kind = .subscriber, .id = "subscriber/12" } } });
    chat.push(.{ .source = .twitch, .author = "Bob", .text = "not loaded yet PogChamp", .emotes = &.{.{ .start = 15, .end = 23, .url = "https://cdn.test/missing" }}, .badges = &.{.{ .kind = .moderator }} });
    chat.push(.{ .source = .youtube, .author = "Cleo", .text = "great stream", .amount = "$5.00", .badges = &.{.{ .kind = .member }} });
    chat.notice(.youtube, "Connected to the YouTube chat");
    a.live_tab = 1;
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try testing.expect(tr.hasText("Ada"));
    try testing.expect(tr.hasText("$5.00"));
    try testing.expect(tr.hasText("Connected to the YouTube chat"));
    // A loaded emote is a picture, not its code; one not loaded shows it.
    try testing.expect(!tr.containsText("Kappa"));
    try testing.expect(tr.containsText("PogChamp"));
    if (std.c.getenv("MYOBS_CHAT_SHOT")) |path| try tr.screenshot(std.mem.span(path));
}
