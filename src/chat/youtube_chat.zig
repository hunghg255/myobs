//! YouTube chat: a thread that finds the live broadcast, then polls its
//! chat at the interval YouTube asks for and posts messages to `Chat`.
//! Sending goes through the same broadcast. After midulive's
//! `src/youtube/chat.rs`.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const oauth = @import("../accounts/oauth.zig");
const youtube = @import("../accounts/youtube.zig");
const model = @import("model.zig");
const emotes = @import("emotes.zig");

fn flag(item: std.json.Value, name: []const u8) bool {
    const v = http.get(item, &.{ "authorDetails", name }) orelse return false;
    return v == .bool and v.bool;
}

/// One chat item as a message (its emojis and badges in `arena`), or null
/// for what is not shown.
pub fn parseItem(arena: std.mem.Allocator, item: std.json.Value) ?model.Message {
    const author = http.str(item, &.{ "authorDetails", "displayName" }) orelse "";
    const display = http.str(item, &.{ "snippet", "displayMessage" }) orelse "";
    const kind = http.str(item, &.{ "snippet", "type" }) orelse return null;
    const owner = flag(item, "isChatOwner");
    var m: model.Message = .{ .source = .youtube, .author = author, .text = display, .color = if (owner) 0xFFB000 else null };
    m.badges = emotes.youtubeBadges(arena, owner, flag(item, "isChatModerator"), flag(item, "isChatSponsor"), flag(item, "isVerified")) catch &.{};
    if (eql(kind, "textMessageEvent")) {
        m.text = http.str(item, &.{ "snippet", "textMessageDetails", "messageText" }) orelse display;
    } else if (eql(kind, "superChatEvent")) {
        m.text = http.str(item, &.{ "snippet", "superChatDetails", "userComment" }) orelse "";
        m.amount = http.str(item, &.{ "snippet", "superChatDetails", "amountDisplayString" }) orelse "";
    } else if (eql(kind, "superStickerEvent")) {
        m.text = http.str(item, &.{ "snippet", "superStickerDetails", "superStickerMetadata", "altText" }) orelse "";
        m.amount = http.str(item, &.{ "snippet", "superStickerDetails", "amountDisplayString" }) orelse "";
    } else if (eql(kind, "newSponsorEvent") or eql(kind, "memberMilestoneChatEvent") or eql(kind, "membershipGiftingEvent")) {
        if (display.len == 0) return null;
    } else if (eql(kind, "chatEndedEvent")) {
        return .{ .source = .youtube, .author = "", .text = "The YouTube chat has ended" };
    } else return null;
    m.emotes = emotes.youtubeEmojis(arena, m.text) catch &.{};
    return m;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub const Poller = struct {
    gpa: std.mem.Allocator,
    io: Io,
    chat: *model.Chat,
    tokens: *oauth.TokenStore,
    cred_arena: std.heap.ArenaAllocator,
    cred: youtube.Credentials,
    ep: youtube.Endpoints,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    mutex: Io.Mutex = .init,
    /// The chat found; empty until then.
    live_chat_id: std.ArrayList(u8) = .empty,
    /// The first poll shows only the newest messages, not the backlog.
    backlog: usize = 20,

    pub fn start(gpa: std.mem.Allocator, io: Io, chat: *model.Chat, tokens: *oauth.TokenStore, cred: youtube.Credentials, ep: youtube.Endpoints) !*Poller {
        const p = try gpa.create(Poller);
        errdefer gpa.destroy(p);
        p.* = .{ .gpa = gpa, .io = io, .chat = chat, .tokens = tokens, .cred_arena = .init(gpa), .cred = undefined, .ep = undefined };
        const a = p.cred_arena.allocator();
        p.cred = .{ .id = try a.dupe(u8, cred.id), .secret = try a.dupe(u8, cred.secret) };
        p.ep = .{ .authorize = ep.authorize, .token = try a.dupe(u8, ep.token), .api = try a.dupe(u8, ep.api) };
        chat.setStatus(.youtube, .connecting);
        p.thread = try std.Thread.spawn(.{}, run, .{p});
        return p;
    }

    pub fn stop(p: *Poller) void {
        p.stopping.store(true, .release);
        p.thread.join();
        p.chat.setStatus(.youtube, .off);
        p.live_chat_id.deinit(p.gpa);
        p.cred_arena.deinit();
        p.gpa.destroy(p);
    }

    /// Sends `text` to the live chat (blocks: call it from a worker).
    pub fn send(p: *Poller, text: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena.deinit();
        const id = blk: {
            p.mutex.lockUncancelable(p.io);
            defer p.mutex.unlock(p.io);
            if (p.live_chat_id.items.len == 0) return error.NotConnected;
            break :blk try arena.allocator().dupe(u8, p.live_chat_id.items);
        };
        var hc: http.Client = .init(p.gpa, p.io);
        defer hc.deinit();
        try p.api(&hc, arena.allocator()).sendMessage(id, text);
    }

    fn api(p: *Poller, hc: *http.Client, arena: std.mem.Allocator) youtube.Api {
        return .{ .http = hc, .arena = arena, .ep = p.ep, .cred = p.cred, .tokens = p.tokens };
    }

    /// Sleeps `ms`, waking early to stop.
    fn wait(p: *Poller, ms: u32) void {
        var left = ms;
        while (left > 0 and !p.stopping.load(.acquire)) {
            const step = @min(left, 100);
            Io.sleep(p.io, .fromMilliseconds(step), .awake) catch {};
            left -= step;
        }
    }

    fn run(p: *Poller) void {
        var hc: http.Client = .init(p.gpa, p.io);
        defer hc.deinit();
        var page_token: std.ArrayList(u8) = .empty;
        defer page_token.deinit(p.gpa);
        var announced = false;
        while (!p.stopping.load(.acquire)) {
            var arena: std.heap.ArenaAllocator = .init(p.gpa);
            defer arena.deinit();
            const yt = p.api(&hc, arena.allocator());
            if (p.live_chat_id.items.len == 0) {
                const b = yt.activeBroadcast() catch |e| {
                    if (e == error.NeedsLogin) return p.fail("Sign in to YouTube again");
                    p.wait(15_000);
                    continue;
                } orelse {
                    if (!announced) p.chat.notice(.youtube, "Waiting for a live broadcast on YouTube");
                    announced = true;
                    p.wait(20_000);
                    continue;
                };
                p.mutex.lockUncancelable(p.io);
                p.live_chat_id.appendSlice(p.gpa, b.live_chat_id) catch {};
                p.mutex.unlock(p.io);
                p.chat.setStatus(.youtube, .connected);
                p.chat.notice(.youtube, "Connected to the YouTube chat");
            }
            const token: ?[]const u8 = if (page_token.items.len > 0) page_token.items else null;
            const page = yt.chatMessages(p.live_chat_id.items, token) catch |e| switch (e) {
                error.ChatEnded => {
                    p.chat.notice(.youtube, "The YouTube chat has ended");
                    p.reset(&page_token);
                    p.chat.setStatus(.youtube, .connecting);
                    p.wait(20_000);
                    continue;
                },
                error.NeedsLogin => return p.fail("Sign in to YouTube again"),
                error.QuotaExceeded => return p.fail("The daily YouTube API quota has run out"),
                else => {
                    p.wait(10_000);
                    continue;
                },
            };
            const skip = if (token == null and page.items.len > p.backlog) page.items.len - p.backlog else 0;
            for (page.items[skip..]) |it| if (parseItem(arena.allocator(), it)) |m| p.chat.push(m);
            page_token.clearRetainingCapacity();
            if (page.next_page_token) |n| page_token.appendSlice(p.gpa, n) catch {};
            if (page.offline) {
                p.reset(&page_token);
                p.chat.setStatus(.youtube, .connecting);
            }
            p.wait(page.interval_ms);
        }
    }

    fn reset(p: *Poller, page_token: *std.ArrayList(u8)) void {
        p.mutex.lockUncancelable(p.io);
        p.live_chat_id.clearRetainingCapacity();
        p.mutex.unlock(p.io);
        page_token.clearRetainingCapacity();
    }

    fn fail(p: *Poller, why: []const u8) void {
        p.chat.notice(.youtube, why);
        p.chat.setStatus(.youtube, .failed);
    }
};

test "parses chat items" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const body =
        \\{"items":[
        \\{"snippet":{"type":"textMessageEvent","displayMessage":"hi","textMessageDetails":{"messageText":"hi all"}},"authorDetails":{"displayName":"Ana","isChatOwner":false}},
        \\{"snippet":{"type":"superChatEvent","displayMessage":"$5.00 from Bo","superChatDetails":{"amountDisplayString":"$5.00","userComment":"great"}},"authorDetails":{"displayName":"Bo"}},
        \\{"snippet":{"type":"userBannedEvent"},"authorDetails":{"displayName":"x"}},
        \\{"snippet":{"type":"textMessageEvent","textMessageDetails":{"messageText":"mine :face-blue-smiling:"}},"authorDetails":{"displayName":"Me","isChatOwner":true,"isChatModerator":true}}
        \\]}
    ;
    const v = (http.Response{ .status = 200, .body = body }).json(arena.allocator());
    const list = http.items(v, &.{"items"});
    const a = parseItem(arena.allocator(), list[0]).?;
    try std.testing.expectEqualStrings("hi all", a.text);
    try std.testing.expectEqualStrings("Ana", a.author);
    const b = parseItem(arena.allocator(), list[1]).?;
    try std.testing.expectEqualStrings("$5.00", b.amount);
    try std.testing.expectEqualStrings("great", b.text);
    try std.testing.expect(parseItem(arena.allocator(), list[2]) == null);
    const mine = parseItem(arena.allocator(), list[3]).?;
    try std.testing.expectEqual(@as(?u32, 0xFFB000), mine.color);
    try std.testing.expectEqual(@as(usize, 2), mine.badges.len);
    try std.testing.expectEqualStrings(":face-blue-smiling:", mine.text[mine.emotes[0].start..mine.emotes[0].end]);
}

test "polls a fake YouTube until messages arrive" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .path = "/api/liveBroadcasts", .body = "{\"items\":[{\"id\":\"v1\",\"snippet\":{\"title\":\"Live\",\"liveChatId\":\"c1\"}}]}" },
        .{ .path = "/api/liveChat/messages", .once = true, .body = "{\"items\":[{\"snippet\":{\"type\":\"textMessageEvent\",\"textMessageDetails\":{\"messageText\":\"first\"}},\"authorDetails\":{\"displayName\":\"Ana\"}}],\"nextPageToken\":\"p1\",\"pollingIntervalMillis\":1000}" },
        .{ .path = "/api/liveChat/messages", .body = "{\"items\":[{\"snippet\":{\"type\":\"textMessageEvent\",\"textMessageDetails\":{\"messageText\":\"second\"}},\"authorDetails\":{\"displayName\":\"Bo\"}}],\"nextPageToken\":\"p2\",\"pollingIntervalMillis\":1000}" },
        .{ .method = "POST", .path = "/api/liveChat/messages", .body = "{}" },
    });
    defer f.stop();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    try store.set(.{ .access = "a", .refresh = "r" });
    var chat: model.Chat = .init(gpa, io);
    defer chat.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const p = try Poller.start(gpa, io, &chat, &store, .{ .id = "id" }, .{ .token = f.url(&b1, "/token"), .api = f.url(&b2, "/api") });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var tries: usize = 0;
    while (tries < 300) : (tries += 1) {
        if ((try chat.latest(arena.allocator(), 10)).len >= 3) break;
        try Io.sleep(io, .fromMilliseconds(10), .awake);
    }
    try p.send("hola");
    p.stop();
    const msgs = try chat.latest(arena.allocator(), 10);
    try std.testing.expectEqualStrings("Connected to the YouTube chat", msgs[0].text);
    try std.testing.expectEqualStrings("first", msgs[1].text);
    try std.testing.expectEqualStrings("second", msgs[2].text);
    var sent = false;
    for (0..f.count()) |i| {
        if (std.mem.indexOf(u8, f.request(i), "pageToken=p1") != null) sent = true;
    }
    try std.testing.expect(sent);
    try std.testing.expect(std.mem.indexOf(u8, f.request(f.count() - 1), "\"messageText\":\"hola\"") != null);
}
