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

test "commands are suggested, completed and checked" {
    const a = try testing.allocator.create(App);
    a.* = App.init(testing.allocator, testing.io);
    defer {
        a.deinit();
        testing.allocator.destroy(a);
    }
    try a.profile.initDefault();
    @import("icons.zig").install();
    const chat = &a.hub.chat;
    chat.push(.{ .source = .twitch, .author = "Troll", .login = "troll", .id = "m1", .text = "buy followers", .deleted = true });
    chat.push(.{ .source = .twitch, .author = "Bob", .login = "bob", .id = "m2", .text = "hi all" });
    // Typing errors are explained in the chat; the text stays to fix.
    try testing.expect(!a.hub.send("/ban", null));
    try testing.expect(!a.hub.send("/slow 999", null));
    try testing.expect(!a.hub.send("/nope", null));
    // A command needs Twitch's chat and account.
    try testing.expect(!a.hub.send("/clear", null));
    a.live_tab = 1;
    a.chat_input.set("/ti");
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(a, main_view.view), .{ .width = 1360, .height = 860 });
    defer tr.deinit();
    try testing.expect(tr.hasText("Message deleted"));
    try testing.expect(!tr.containsText("buy followers"));
    try testing.expect(tr.hasText("Usage: /ban <user> [reason]"));
    try testing.expect(tr.hasText("Seconds: between 3 and 120"));
    try testing.expect(tr.hasText("Unknown command: /nope"));
    try testing.expect(tr.containsText("Sign in to Twitch"));
    try testing.expect(tr.hasText("/timeout"));
    try testing.expect(tr.hasText("Times a user out (600 s by default)"));
    try testing.expect(!tr.hasText("/ban"));
    if (std.c.getenv("MYOBS_CMD_SHOT")) |path| try tr.screenshot(std.mem.span(path));
    try tr.runScript("key:tab");
    try testing.expectEqualStrings("/timeout ", a.chat_input.text());
    try testing.expect(!tr.hasText("Times a user out (600 s by default)"));
}

test "a message's menu deletes, times out and bans" {
    const Hub = @import("../chat/hub.zig").Hub;
    const model = @import("../chat/model.zig");
    const Command = @import("../chat/commands.zig").Command;
    const State = struct {
        hub: Hub,
        menu: ui.Menu = .{},
        got: ?Command = null,
        fn view(s: *@This(), c: *ui.Context) void {
            ui.column(c, .{ .width = .{ .px = 320 }, .padding = .all(10), .gap = 6 });
            defer ui.end(c);
            const msgs = [_]model.Message{
                .{ .source = .twitch, .author = "Bob", .login = "bob", .id = "m2", .text = "hi all" },
                .{ .source = .twitch, .author = "me", .login = "me", .text = "mine", .own = true },
            };
            for (msgs) |m| if (@import("chat_message.zig").view(&s.hub, c, m, &s.menu)) |cmd| {
                s.got = cmd;
            };
        }
    };
    var s: State = .{ .hub = .init(testing.allocator, testing.io) };
    defer s.hub.deinit();
    @import("icons.zig").install();
    var tr: ui.Tester = undefined;
    try tr.init(testing.allocator, .init(&s, State.view), .{ .width = 400, .height = 300 });
    defer tr.deinit();
    try tr.runScript("rclick:hi all");
    try testing.expect(tr.hasText("Delete message"));
    try testing.expect(tr.hasText("Timeout for 10 minutes"));
    try tr.runScript("click:Ban Bob");
    try testing.expectEqualDeep(Command{ .ban = .{ .user = "bob", .reason = "" } }, s.got.?);
    try tr.runScript("rclick:hi all;click:Delete message");
    try testing.expectEqualDeep(Command{ .delete = "m2" }, s.got.?);
    // One's own messages have no menu.
    s.got = null;
    try tr.runScript("rclick:mine");
    try testing.expect(!tr.hasText("Delete message"));
}
