//! Twitch's badge pictures for the channel being read: the global set and
//! the channel's own, fetched once a chat connects while signed in. Until
//! then, and for YouTube, the chat draws a glyph per kind.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const twitch = @import("../accounts/twitch.zig");
const oauth = @import("../accounts/oauth.zig");

pub const Badges = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    /// `set/version` → URL; one arena owns both.
    map: std.StringHashMapUnmanaged([]const u8) = .empty,
    arena: std.heap.ArenaAllocator,
    thread: ?std.Thread = null,

    pub fn init(gpa: std.mem.Allocator, io: Io) Badges {
        return .{ .gpa = gpa, .io = io, .arena = .init(gpa) };
    }

    pub fn deinit(b: *Badges) void {
        b.clear();
        b.arena.deinit();
    }

    /// Waits for a load, then forgets the pictures' URLs.
    pub fn clear(b: *Badges) void {
        if (b.thread) |t| t.join();
        b.thread = null;
        b.map.deinit(b.gpa);
        b.map = .empty;
        _ = b.arena.reset(.free_all);
    }

    /// The picture's URL for `set/version`, or null. Valid until `clear`,
    /// which only the UI thread calls.
    pub fn url(b: *Badges, id: []const u8) ?[]const u8 {
        if (id.len == 0) return null;
        b.mutex.lockUncancelable(b.io);
        defer b.mutex.unlock(b.io);
        return b.map.get(id);
    }

    pub const Source = struct {
        ep: twitch.Endpoints,
        client_id: []const u8,
        tokens: *oauth.TokenStore,
        /// The channel's login; its id is looked up.
        channel: []const u8,
    };

    /// Loads the badges on a thread. The strings are copied.
    pub fn load(b: *Badges, src: Source) void {
        b.clear();
        const a = b.arena.allocator();
        const copy: Source = .{
            .ep = .{ .auth = a.dupe(u8, src.ep.auth) catch return, .helix = a.dupe(u8, src.ep.helix) catch return },
            .client_id = a.dupe(u8, src.client_id) catch return,
            .tokens = src.tokens,
            .channel = a.dupe(u8, src.channel) catch return,
        };
        b.thread = std.Thread.spawn(.{}, run, .{ b, copy }) catch null;
    }

    fn run(b: *Badges, src: Source) void {
        var scratch: std.heap.ArenaAllocator = .init(b.gpa);
        defer scratch.deinit();
        var hc: http.Client = .init(b.gpa, b.io);
        defer hc.deinit();
        const api: twitch.Api = .{ .http = &hc, .arena = scratch.allocator(), .ep = src.ep, .client_id = src.client_id, .tokens = src.tokens };
        const user = api.userByLogin(src.channel) catch return;
        var list: std.ArrayList(twitch.BadgeImage) = .empty;
        api.badges(user.id, &list) catch return;
        b.mutex.lockUncancelable(b.io);
        defer b.mutex.unlock(b.io);
        // The thread owns the arena while it runs: `clear` joins first.
        const a = b.arena.allocator();
        for (list.items) |it| {
            const k = a.dupe(u8, it.id) catch return;
            const v = a.dupe(u8, it.url) catch return;
            b.map.put(b.gpa, k, v) catch return;
        }
    }
};

test "loads the global and channel badges" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .path = "/helix/users?login=ada", .body = "{\"data\":[{\"id\":\"42\",\"login\":\"ada\"}]}" },
        .{ .path = "/helix/chat/badges/global", .body = "{\"data\":[{\"set_id\":\"vip\",\"versions\":[{\"id\":\"1\",\"image_url_2x\":\"https://x/vip2\"}]},{\"set_id\":\"subscriber\",\"versions\":[{\"id\":\"0\",\"image_url_2x\":\"https://x/g-sub\"}]}]}" },
        .{ .path = "/helix/chat/badges?broadcaster_id=42", .body = "{\"data\":[{\"set_id\":\"subscriber\",\"versions\":[{\"id\":\"0\",\"image_url_2x\":\"https://x/ada-sub\"}]}]}" },
    });
    defer f.stop();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    try store.set(.{ .access = "a" });
    var b: Badges = .init(gpa, io);
    defer b.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    b.load(.{ .ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") }, .client_id = "cid", .tokens = &store, .channel = "ada" });
    if (b.thread) |t| t.join();
    b.thread = null;
    try std.testing.expectEqualStrings("https://x/vip2", b.url("vip/1").?);
    try std.testing.expectEqualStrings("https://x/ada-sub", b.url("subscriber/0").?);
    try std.testing.expect(b.url("moderator/1") == null);
}
