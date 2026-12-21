//! Where the pictures of a message go: Twitch's emotes from the `emotes`
//! tag, its badges from `badges`, and YouTube's own emojis (`:name:`)
//! from a fixed list. Every URL asks for a PNG, the one format myzig
//! decodes everywhere. After midulive's `twitch/chat.rs` and
//! `youtube/emojis.rs`.
const std = @import("std");
const model = @import("model.zig");

/// Twitch's emote CDN; tests point it at a loopback server.
pub var twitch_cdn: []const u8 = "https://static-cdn.jtvnw.net";
pub var youtube_cdn: []const u8 = "https://yt3.ggpht.com";

/// Twitch's `emotes` tag (`25:0-4,12-16/1902:6-10`, inclusive code point
/// indices) as byte ranges of `text`, sorted.
pub fn twitchEmotes(arena: std.mem.Allocator, text: []const u8, tag: []const u8) ![]model.Emote {
    if (tag.len == 0) return &.{};
    // Code point index → byte offset.
    var offsets: std.ArrayList(u32) = .empty;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (true) {
        try offsets.append(arena, @intCast(it.i));
        _ = it.nextCodepointSlice() orelse break;
    }
    var out: std.ArrayList(model.Emote) = .empty;
    var groups = std.mem.splitScalar(u8, tag, '/');
    while (groups.next()) |g| {
        const colon = std.mem.indexOfScalar(u8, g, ':') orelse continue;
        const id = g[0..colon];
        if (id.len == 0 or !safeId(id)) continue;
        const url = try std.fmt.allocPrint(arena, "{s}/emoticons/v2/{s}/static/dark/2.0", .{ twitch_cdn, id });
        var ranges = std.mem.splitScalar(u8, g[colon + 1 ..], ',');
        while (ranges.next()) |r| {
            const dash = std.mem.indexOfScalar(u8, r, '-') orelse continue;
            const a = std.fmt.parseInt(usize, r[0..dash], 10) catch continue;
            const b = std.fmt.parseInt(usize, r[dash + 1 ..], 10) catch continue;
            if (a > b or b + 1 >= offsets.items.len) continue;
            try out.append(arena, .{ .start = offsets.items[a], .end = offsets.items[b + 1], .url = url });
        }
    }
    return sortClean(out.items);
}

/// Twitch's `badges` tag (`broadcaster/1,subscriber/12`).
pub fn twitchBadges(arena: std.mem.Allocator, tag: []const u8) ![]model.Badge {
    var out: std.ArrayList(model.Badge) = .empty;
    var it = std.mem.splitScalar(u8, tag, ',');
    while (it.next()) |b| {
        if (b.len == 0) continue;
        const set = b[0 .. std.mem.indexOfScalar(u8, b, '/') orelse b.len];
        try out.append(arena, .{ .kind = kindOf(set), .id = b });
        if (out.items.len == 4) break;
    }
    return out.items;
}

fn kindOf(set: []const u8) model.BadgeKind {
    const map = [_]struct { []const u8, model.BadgeKind }{
        .{ "broadcaster", .broadcaster }, .{ "moderator", .moderator },  .{ "vip", .vip },
        .{ "subscriber", .subscriber },   .{ "founder", .subscriber },   .{ "partner", .partner },
        .{ "verified", .verified },       .{ "staff", .staff },          .{ "admin", .staff },
        .{ "global_mod", .staff },
    };
    for (map) |e| if (std.mem.eql(u8, e[0], set)) return e[1];
    return .other;
}

/// YouTube's author flags as badges.
pub fn youtubeBadges(arena: std.mem.Allocator, owner: bool, moderator: bool, member: bool, verified: bool) ![]model.Badge {
    var out: std.ArrayList(model.Badge) = .empty;
    if (owner) try out.append(arena, .{ .kind = .broadcaster });
    if (moderator) try out.append(arena, .{ .kind = .moderator });
    if (member) try out.append(arena, .{ .kind = .member });
    if (verified) try out.append(arena, .{ .kind = .verified });
    return out.items;
}

const emoji_table = @embedFile("data/youtube-emojis.tsv");

fn emojiImage(name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, emoji_table, '\n');
    while (lines.next()) |l| {
        const tab = std.mem.indexOfScalar(u8, l, '\t') orelse continue;
        if (std.mem.eql(u8, l[0..tab], name)) return std.mem.trimEnd(u8, l[tab + 1 ..], "\r");
    }
    return null;
}

/// YouTube's own emojis in `text` (`:face-blue-smiling:`). Channel
/// members' emojis are not in the list and stay text.
pub fn youtubeEmojis(arena: std.mem.Allocator, text: []const u8) ![]model.Emote {
    var out: std.ArrayList(model.Emote) = .empty;
    var open: ?usize = null;
    for (text, 0..) |ch, at| {
        if (ch != ':') continue;
        if (open) |start| if (at - start > 1 and at - start < 64) {
            if (emojiImage(text[start + 1 .. at])) |img| {
                // `-rp` asks for a PNG.
                try out.append(arena, .{ .start = @intCast(start), .end = @intCast(at + 1), .url = try std.fmt.allocPrint(arena, "{s}/{s}=w48-h48-c-k-nd-rp", .{ youtube_cdn, img }) });
                open = null;
                continue;
            }
        };
        open = at;
    }
    return out.items;
}

fn safeId(id: []const u8) bool {
    for (id) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

fn sortClean(list: []model.Emote) []model.Emote {
    std.mem.sort(model.Emote, list, {}, struct {
        fn lt(_: void, a: model.Emote, b: model.Emote) bool {
            return a.start < b.start;
        }
    }.lt);
    // Overlaps (a malformed tag) are dropped.
    var n: usize = 0;
    for (list) |e| {
        if (n > 0 and e.start < list[n - 1].end) continue;
        list[n] = e;
        n += 1;
    }
    return list[0..n];
}

test "twitch emotes by code points" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "héllo Kappa wow Kappa PogChamp";
    const e = try twitchEmotes(a, text, "25:6-10,16-20/305954156:22-29");
    try std.testing.expectEqual(@as(usize, 3), e.len);
    try std.testing.expectEqualStrings("Kappa", text[e[0].start..e[0].end]);
    try std.testing.expectEqualStrings("Kappa", text[e[1].start..e[1].end]);
    try std.testing.expectEqualStrings("PogChamp", text[e[2].start..e[2].end]);
    try std.testing.expect(std.mem.endsWith(u8, e[0].url, "/emoticons/v2/25/static/dark/2.0"));
    // Out of range, malformed and unsafe ids are skipped.
    try std.testing.expectEqual(@as(usize, 0), (try twitchEmotes(a, "hi", "25:0-9/x:a-b/../:0-1")).len);
    try std.testing.expectEqual(@as(usize, 0), (try twitchEmotes(a, "hi", "")).len);
}

test "twitch badges" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try twitchBadges(arena.allocator(), "broadcaster/1,subscriber/12,glhf-pledge/1");
    try std.testing.expectEqual(@as(usize, 3), b.len);
    try std.testing.expectEqual(model.BadgeKind.broadcaster, b[0].kind);
    try std.testing.expectEqualStrings("subscriber/12", b[1].id);
    try std.testing.expectEqual(model.BadgeKind.other, b[2].kind);
    const y = try youtubeBadges(arena.allocator(), false, true, true, false);
    try std.testing.expectEqual(model.BadgeKind.member, y[1].kind);
}

test "youtube emojis by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "ñ: hola :hand-pink-waving::face-blue-smiling: a las 10:30 :no-existe:face-blue-smiling:";
    const e = try youtubeEmojis(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 3), e.len);
    try std.testing.expectEqualStrings(":hand-pink-waving:", text[e[0].start..e[0].end]);
    try std.testing.expectEqualStrings(":face-blue-smiling:", text[e[2].start..e[2].end]);
    try std.testing.expect(std.mem.endsWith(u8, e[0].url, "-rp"));
    try std.testing.expectEqual(@as(usize, 0), (try youtubeEmojis(arena.allocator(), "no emojis")).len);
}
