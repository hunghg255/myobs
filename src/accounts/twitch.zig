//! Twitch: sign-in by the device code flow (no secret, no local server),
//! and the Helix calls myobs uses: the user, the stream key, the channel's
//! title and category. Everything blocks; workers call it. After
//! midulive's `src/twitch/api.rs`.
const std = @import("std");
const http = @import("../net/http.zig");
const oauth = @import("oauth.zig");

pub const Endpoints = struct {
    auth: []const u8 = "https://id.twitch.tv/oauth2",
    helix: []const u8 = "https://api.twitch.tv/helix",
};

/// The stream key, title and category, the chat, and the chat's
/// moderation commands (Twitch moved them from IRC to Helix).
pub const scopes = "channel:read:stream_key channel:manage:broadcast chat:read chat:edit " ++
    "moderator:manage:banned_users moderator:manage:chat_messages moderator:manage:chat_settings " ++
    "moderator:manage:announcements moderator:manage:shoutouts channel:manage:raids " ++
    "channel:manage:moderators channel:manage:vips channel:edit:commercial";

/// The app's client id: Settings first, then `MYOBS_TWITCH_CLIENT_ID`.
pub fn clientId(setting: []const u8, env: *const std.process.Environ.Map) ?[]const u8 {
    if (setting.len > 0) return setting;
    const v = env.get("MYOBS_TWITCH_CLIENT_ID") orelse return null;
    return if (v.len > 0) v else null;
}

pub const Device = struct {
    device_code: []const u8,
    user_code: []const u8,
    /// Carries the code: the user only accepts.
    verification_uri: []const u8,
    expires_in: i64,
    interval: i64,
};

pub const Poll = union(enum) {
    pending,
    done: oauth.Tokens,
};

pub const User = struct {
    id: []const u8,
    login: []const u8,
    display_name: []const u8,
};

pub const Channel = struct {
    title: []const u8 = "",
    game_id: []const u8 = "",
    game_name: []const u8 = "",
};

pub const BadgeImage = struct {
    /// `set/version`, as in the chat's `badges` tag.
    id: []const u8,
    url: []const u8,
};

pub const Category = struct {
    id: []const u8,
    name: []const u8,
};

pub const Error = error{ Rejected, Expired, Denied, NeedsLogin, MissingScope, NotFound, BadReply };

pub const Api = struct {
    http: *http.Client,
    arena: std.mem.Allocator,
    ep: Endpoints = .{},
    client_id: []const u8,
    tokens: ?*oauth.TokenStore = null,

    // ---------- Device code flow ----------

    pub fn startDevice(api: Api) !Device {
        const body = try http.form(api.arena, &.{ .{ "client_id", api.client_id }, .{ "scopes", scopes } });
        const r = try api.http.send(api.arena, try api.url(api.ep.auth, "/device"), .{ .method = .POST, .body = .{ .form = body } });
        if (!r.ok()) return error.Rejected;
        const v = r.json(api.arena);
        return .{
            .device_code = http.str(v, &.{"device_code"}) orelse return error.BadReply,
            .user_code = http.str(v, &.{"user_code"}) orelse return error.BadReply,
            .verification_uri = http.str(v, &.{"verification_uri"}) orelse return error.BadReply,
            .expires_in = http.int(v, &.{"expires_in"}) orelse 1800,
            .interval = http.int(v, &.{"interval"}) orelse 5,
        };
    }

    pub fn pollDevice(api: Api, device_code: []const u8) !Poll {
        const body = try http.form(api.arena, &.{
            .{ "client_id", api.client_id },
            .{ "scopes", scopes },
            .{ "device_code", device_code },
            .{ "grant_type", "urn:ietf:params:oauth:grant-type:device_code" },
        });
        const r = try api.http.send(api.arena, try api.url(api.ep.auth, "/token"), .{ .method = .POST, .body = .{ .form = body } });
        const v = r.json(api.arena);
        if (r.ok()) return .{ .done = try tokensOf(v) };
        const msg = http.str(v, &.{"message"}) orelse "";
        if (eql(msg, "authorization_pending") or eql(msg, "slow_down")) return .pending;
        if (eql(msg, "invalid device code") or eql(msg, "expired_token")) return error.Expired;
        if (eql(msg, "access_denied")) return error.Denied;
        return error.Rejected;
    }

    /// Renews the tokens (`TokenStore.renew` calls it).
    pub fn renew(api: *const Api, refresh: []const u8) !oauth.Tokens {
        const body = try http.form(api.arena, &.{ .{ "client_id", api.client_id }, .{ "grant_type", "refresh_token" }, .{ "refresh_token", refresh } });
        const r = try api.http.send(api.arena, try api.url(api.ep.auth, "/token"), .{ .method = .POST, .body = .{ .form = body } });
        if (r.status == 400 or r.status == 401) return error.NeedsLogin;
        if (!r.ok()) return error.Rejected;
        return tokensOf(r.json(api.arena));
    }

    // ---------- Helix ----------

    /// A Helix call with the access token, renewed once on a 401.
    pub fn helix(api: Api, method: std.http.Method, path: []const u8, body: http.Body) !?std.json.Value {
        const store = api.tokens orelse return error.NeedsLogin;
        const u = try api.url(api.ep.helix, path);
        var snap = try store.snapshot(api.arena);
        var r = try api.http.send(api.arena, u, .{ .method = method, .body = body, .bearer = snap.access, .client_id = api.client_id });
        if (r.status == 401 and !missingScope(api.arena, r)) {
            try store.renew(snap.generation, &api);
            snap = try store.snapshot(api.arena);
            r = try api.http.send(api.arena, u, .{ .method = method, .body = body, .bearer = snap.access, .client_id = api.client_id });
            if (r.status == 401 and !missingScope(api.arena, r)) return error.NeedsLogin;
        }
        if (r.status == 401 or r.status == 403) return if (missingScope(api.arena, r)) error.MissingScope else error.Rejected;
        if (!r.ok()) return error.Rejected;
        return r.json(api.arena);
    }

    pub fn user(api: Api) !User {
        const v = try api.helix(.GET, "/users", .none);
        return .{
            .id = http.str(v, &.{ "data", "0", "id" }) orelse return error.NotFound,
            .login = http.str(v, &.{ "data", "0", "login" }) orelse "",
            .display_name = http.str(v, &.{ "data", "0", "display_name" }) orelse "",
        };
    }

    pub fn streamKey(api: Api, broadcaster_id: []const u8) ![]const u8 {
        const v = try api.helix(.GET, try api.query("/streams/key?broadcaster_id=", broadcaster_id), .none);
        return http.str(v, &.{ "data", "0", "stream_key" }) orelse error.NotFound;
    }

    pub fn channel(api: Api, broadcaster_id: []const u8) !Channel {
        const v = try api.helix(.GET, try api.query("/channels?broadcaster_id=", broadcaster_id), .none);
        return .{
            .title = http.str(v, &.{ "data", "0", "title" }) orelse "",
            .game_id = http.str(v, &.{ "data", "0", "game_id" }) orelse "",
            .game_name = http.str(v, &.{ "data", "0", "game_name" }) orelse "",
        };
    }

    /// Sets the title, and the category when `game_id` is not empty.
    pub fn updateChannel(api: Api, broadcaster_id: []const u8, title: []const u8, game_id: []const u8) !void {
        var out: std.Io.Writer.Allocating = .init(api.arena);
        const w = &out.writer;
        try w.writeAll("{\"title\":");
        try http.jsonString(w, title);
        if (game_id.len > 0) {
            try w.writeAll(",\"game_id\":");
            try http.jsonString(w, game_id);
        }
        try w.writeByte('}');
        _ = try api.helix(.PATCH, try api.query("/channels?broadcaster_id=", broadcaster_id), .{ .json = out.written() });
    }

    /// The best match for `name`, or null.
    pub fn searchCategory(api: Api, name: []const u8) !?Category {
        const v = try api.helix(.GET, try api.query("/search/categories?first=5&query=", name), .none);
        const list = http.items(v, &.{"data"});
        for (list) |it| if (std.ascii.eqlIgnoreCase(http.str(it, &.{"name"}) orelse "", name)) return categoryOf(it);
        return if (list.len > 0) categoryOf(list[0]) else null;
    }

    /// A user by login (the channel whose chat is read).
    pub fn userByLogin(api: Api, login: []const u8) !User {
        const v = try api.helix(.GET, try api.query("/users?login=", login), .none);
        return .{
            .id = http.str(v, &.{ "data", "0", "id" }) orelse return error.NotFound,
            .login = http.str(v, &.{ "data", "0", "login" }) orelse "",
            .display_name = http.str(v, &.{ "data", "0", "display_name" }) orelse "",
        };
    }

    /// The global badges and the channel's (which win), as `set/version`
    /// with their picture at 2×, into `out`.
    pub fn badges(api: Api, broadcaster_id: []const u8, out: *std.ArrayList(BadgeImage)) !void {
        const paths = [_][]const u8{ "/chat/badges/global", try api.query("/chat/badges?broadcaster_id=", broadcaster_id) };
        for (paths) |path| {
            const v = try api.helix(.GET, path, .none);
            for (http.items(v, &.{"data"})) |set| {
                const set_id = http.str(set, &.{"set_id"}) orelse continue;
                for (http.items(set, &.{"versions"})) |ver| {
                    const id = http.str(ver, &.{"id"}) orelse continue;
                    const img = http.str(ver, &.{"image_url_2x"}) orelse continue;
                    try out.append(api.arena, .{ .id = try std.fmt.allocPrint(api.arena, "{s}/{s}", .{ set_id, id }), .url = img });
                }
            }
        }
    }

    fn url(api: Api, base: []const u8, path: []const u8) ![]const u8 {
        return std.mem.concat(api.arena, u8, &.{ base, path });
    }

    pub fn query(api: Api, prefix: []const u8, value: []const u8) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(api.arena);
        try out.writer.writeAll(prefix);
        try http.encode(&out.writer, value);
        return out.written();
    }
};

fn categoryOf(v: std.json.Value) ?Category {
    return .{ .id = http.str(v, &.{"id"}) orelse return null, .name = http.str(v, &.{"name"}) orelse "" };
}

fn tokensOf(v: ?std.json.Value) !oauth.Tokens {
    return .{
        .access = http.str(v, &.{"access_token"}) orelse return error.BadReply,
        .refresh = http.str(v, &.{"refresh_token"}) orelse "",
    };
}

fn missingScope(arena: std.mem.Allocator, r: http.Response) bool {
    const msg = http.str(r.json(arena), &.{"message"}) orelse return false;
    return std.ascii.findIgnoreCase(msg, "scope") != null;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
