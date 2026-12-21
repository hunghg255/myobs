//! Runs a chat command (`chat/commands.zig`) through Helix: the
//! moderator is the signed-in user, the broadcaster the channel whose
//! chat is read, so a moderator of another channel can use them too.
//! Raids, VIPs, moderators, markers and commercials only work on one's
//! own channel; Twitch refuses them elsewhere. After midulive's
//! `run_command` in `src/twitch/api.rs`.
const std = @import("std");
const http = @import("../net/http.zig");
const twitch = @import("twitch.zig");
const Command = @import("../chat/commands.zig").Command;

/// What was done, for the chat's notice; `who` is a display name.
pub const Done = struct {
    what: What,
    who: []const u8 = "",
    n: u32 = 0,
};

pub const What = enum {
    announced,
    banned,
    timed_out,
    unbanned,
    cleared,
    deleted,
    slow_on,
    slow_off,
    followers_on,
    followers_off,
    subscribers_on,
    subscribers_off,
    emote_only_on,
    emote_only_off,
    unique_on,
    unique_off,
    shoutout,
    raid,
    unraid,
    mod_added,
    mod_removed,
    vip_added,
    vip_removed,
    marker,
    commercial,
};

pub const Ids = struct {
    /// The channel whose chat is read.
    broadcaster: []const u8,
    /// The signed-in user.
    moderator: []const u8,
};

/// Runs `cmd`; `/me` is not for Helix (it goes through IRC).
pub fn run(api: twitch.Api, ids: Ids, cmd: Command) !Done {
    const a = api.arena;
    const both = try std.fmt.allocPrint(a, "broadcaster_id={f}&moderator_id={f}", .{ enc(ids.broadcaster), enc(ids.moderator) });
    switch (cmd) {
        .me => return error.NotHelix,
        .announce => |msg| {
            _ = try api.helix(.POST, try path(a, "/chat/announcements?{s}", .{both}), .{ .json = try jsonObject(a, &.{.{ "message", .{ .s = msg } }}) });
            return .{ .what = .announced };
        },
        .ban => |b| return ban(api, both, b.user, b.reason, null),
        .timeout => |b| return ban(api, both, b.user, b.reason, b.seconds),
        .unban => |login| {
            const u = try api.userByLogin(login);
            _ = try api.helix(.DELETE, try path(a, "/moderation/bans?{s}&user_id={f}", .{ both, enc(u.id) }), .none);
            return .{ .what = .unbanned, .who = u.display_name };
        },
        .clear => {
            _ = try api.helix(.DELETE, try path(a, "/moderation/chat?{s}", .{both}), .none);
            return .{ .what = .cleared };
        },
        .delete => |id| {
            _ = try api.helix(.DELETE, try path(a, "/moderation/chat?{s}&message_id={f}", .{ both, enc(id) }), .none);
            return .{ .what = .deleted };
        },
        .slow => |s| {
            if (s) |secs| {
                try settings(api, both, try std.fmt.allocPrint(a, "{{\"slow_mode\":true,\"slow_mode_wait_time\":{d}}}", .{secs}));
                return .{ .what = .slow_on, .n = secs };
            }
            try settings(api, both, "{\"slow_mode\":false}");
            return .{ .what = .slow_off };
        },
        .followers => |f| {
            if (f) |min| {
                try settings(api, both, try std.fmt.allocPrint(a, "{{\"follower_mode\":true,\"follower_mode_duration\":{d}}}", .{min}));
                return .{ .what = .followers_on, .n = min };
            }
            try settings(api, both, "{\"follower_mode\":false}");
            return .{ .what = .followers_off };
        },
        .subscribers => |on| {
            try settings(api, both, if (on) "{\"subscriber_mode\":true}" else "{\"subscriber_mode\":false}");
            return .{ .what = if (on) .subscribers_on else .subscribers_off };
        },
        .emote_only => |on| {
            try settings(api, both, if (on) "{\"emote_mode\":true}" else "{\"emote_mode\":false}");
            return .{ .what = if (on) .emote_only_on else .emote_only_off };
        },
        .unique_chat => |on| {
            try settings(api, both, if (on) "{\"unique_chat_mode\":true}" else "{\"unique_chat_mode\":false}");
            return .{ .what = if (on) .unique_on else .unique_off };
        },
        .shoutout => |login| {
            const u = try api.userByLogin(login);
            _ = try api.helix(.POST, try path(a, "/chat/shoutouts?from_broadcaster_id={f}&to_broadcaster_id={f}&moderator_id={f}", .{ enc(ids.broadcaster), enc(u.id), enc(ids.moderator) }), .none);
            return .{ .what = .shoutout, .who = u.display_name };
        },
        .raid => |login| {
            const u = try api.userByLogin(login);
            _ = try api.helix(.POST, try path(a, "/raids?from_broadcaster_id={f}&to_broadcaster_id={f}", .{ enc(ids.broadcaster), enc(u.id) }), .none);
            return .{ .what = .raid, .who = u.display_name };
        },
        .unraid => {
            _ = try api.helix(.DELETE, try path(a, "/raids?broadcaster_id={f}", .{enc(ids.broadcaster)}), .none);
            return .{ .what = .unraid };
        },
        .mod, .vip => |m| {
            const is_mod = cmd == .mod;
            const u = try api.userByLogin(m.user);
            const base = if (is_mod) "/moderation/moderators" else "/channels/vips";
            _ = try api.helix(if (m.on) .POST else .DELETE, try path(a, "{s}?broadcaster_id={f}&user_id={f}", .{ base, enc(ids.broadcaster), enc(u.id) }), .none);
            const what: What = if (is_mod) (if (m.on) .mod_added else .mod_removed) else if (m.on) .vip_added else .vip_removed;
            return .{ .what = what, .who = u.display_name };
        },
        .marker => |desc| {
            const body = if (desc.len > 0)
                try jsonObject(a, &.{ .{ "user_id", .{ .s = ids.broadcaster } }, .{ "description", .{ .s = desc } } })
            else
                try jsonObject(a, &.{.{ "user_id", .{ .s = ids.broadcaster } }});
            _ = try api.helix(.POST, "/streams/markers", .{ .json = body });
            return .{ .what = .marker };
        },
        .commercial => |len| {
            const body = try std.fmt.allocPrint(a, "{{\"broadcaster_id\":{f},\"length\":{d}}}", .{ std.json.fmt(ids.broadcaster, .{}), len });
            _ = try api.helix(.POST, "/channels/commercial", .{ .json = body });
            return .{ .what = .commercial, .n = len };
        },
    }
}

/// A ban, or a timeout of `seconds`.
fn ban(api: twitch.Api, both: []const u8, login: []const u8, reason: []const u8, seconds: ?u32) !Done {
    const a = api.arena;
    const u = try api.userByLogin(login);
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeAll("{\"data\":{\"user_id\":");
    try http.jsonString(w, u.id);
    if (reason.len > 0) {
        try w.writeAll(",\"reason\":");
        try http.jsonString(w, reason);
    }
    if (seconds) |s| try w.print(",\"duration\":{d}", .{s});
    try w.writeAll("}}");
    _ = try api.helix(.POST, try path(a, "/moderation/bans?{s}", .{both}), .{ .json = out.written() });
    return if (seconds) |s| .{ .what = .timed_out, .who = u.display_name, .n = s } else .{ .what = .banned, .who = u.display_name };
}

fn settings(api: twitch.Api, both: []const u8, body: []const u8) !void {
    _ = try api.helix(.PATCH, try path(api.arena, "/chat/settings?{s}", .{both}), .{ .json = body });
}

fn path(a: std.mem.Allocator, comptime f: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(a, f, args);
}

const Value = union(enum) { s: []const u8 };

fn jsonObject(a: std.mem.Allocator, fields: []const struct { []const u8, Value }) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeByte('{');
    for (fields, 0..) |f, i| {
        if (i > 0) try w.writeByte(',');
        try http.jsonString(w, f[0]);
        try w.writeByte(':');
        try http.jsonString(w, f[1].s);
    }
    try w.writeByte('}');
    return out.written();
}

/// A query value, percent-encoded as it is printed.
fn enc(s: []const u8) Encoded {
    return .{ .s = s };
}

const Encoded = struct {
    s: []const u8,
    pub fn format(e: Encoded, w: *std.Io.Writer) std.Io.Writer.Error!void {
        http.encode(w, e.s) catch return error.WriteFailed;
    }
};

test "commands go to Helix as the moderator, on the channel read" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const oauth = @import("oauth.zig");
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .path = "/helix/users?login=Troll", .body = "{\"data\":[{\"id\":\"99\",\"login\":\"troll\",\"display_name\":\"Troll\"}]}" },
        .{ .method = "POST", .path = "/helix/moderation/bans", .body = "{\"data\":[]}" },
        .{ .method = "PATCH", .path = "/helix/chat/settings", .body = "{\"data\":[]}" },
        .{ .method = "DELETE", .path = "/helix/moderation/chat", .status = 204 },
        .{ .method = "POST", .path = "/helix/raids", .status = 401, .body = "{\"message\":\"Missing scope: channel:manage:raids\"}" },
    });
    defer f.stop();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    try store.set(.{ .access = "a" });
    var hc: http.Client = .init(gpa, io);
    defer hc.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const api: twitch.Api = .{ .http = &hc, .arena = arena.allocator(), .ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") }, .client_id = "cid", .tokens = &store };
    const ids: Ids = .{ .broadcaster = "42", .moderator = "7" };

    const d = try run(api, ids, .{ .timeout = .{ .user = "Troll", .seconds = 60, .reason = "say \"hi\"" } });
    try std.testing.expectEqual(What.timed_out, d.what);
    try std.testing.expectEqualStrings("Troll", d.who);
    try std.testing.expect(std.mem.indexOf(u8, f.request(1), "POST /helix/moderation/bans?broadcaster_id=42&moderator_id=7\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, f.request(1), "{\"data\":{\"user_id\":\"99\",\"reason\":\"say \\\"hi\\\"\",\"duration\":60}}"));

    try std.testing.expectEqual(What.slow_on, (try run(api, ids, .{ .slow = 10 })).what);
    try std.testing.expect(std.mem.endsWith(u8, f.request(2), "{\"slow_mode\":true,\"slow_mode_wait_time\":10}"));

    try std.testing.expectEqual(What.deleted, (try run(api, ids, .{ .delete = "a b" })).what);
    try std.testing.expect(std.mem.indexOf(u8, f.request(3), "DELETE /helix/moderation/chat?broadcaster_id=42&moderator_id=7&message_id=a%20b\n") != null);

    // A token from before the moderation scopes: sign in again.
    try std.testing.expectError(error.MissingScope, run(api, ids, .{ .raid = "Troll" }));
    try std.testing.expectError(error.NotHelix, run(api, ids, .{ .me = "x" }));
}
