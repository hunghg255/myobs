//! YouTube: Google's sign-in for desktop apps (PKCE, the browser sent back
//! to a one-shot server on 127.0.0.1), and the YouTube Data API calls
//! myobs uses: the channel, the stream key, the live broadcast and its
//! chat. After midulive's `src/youtube/api.rs` and `pkce.rs`.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const oauth = @import("oauth.zig");

pub const Endpoints = struct {
    authorize: []const u8 = "https://accounts.google.com/o/oauth2/v2/auth",
    token: []const u8 = "https://oauth2.googleapis.com/token",
    api: []const u8 = "https://www.googleapis.com/youtube/v3",
};

pub const scope = "https://www.googleapis.com/auth/youtube";

pub const Credentials = struct {
    id: []const u8,
    /// Google's desktop clients have a secret that is not confidential.
    secret: []const u8 = "",
};

/// Settings first, then `MYOBS_YOUTUBE_CLIENT_ID` / `_SECRET`.
pub fn credentials(id: []const u8, secret: []const u8, env: *const std.process.Environ.Map) ?Credentials {
    if (id.len > 0) return .{ .id = id, .secret = secret };
    const e = env.get("MYOBS_YOUTUBE_CLIENT_ID") orelse return null;
    if (e.len == 0) return null;
    return .{ .id = e, .secret = env.get("MYOBS_YOUTUBE_CLIENT_SECRET") orelse "" };
}

// ---------- PKCE ----------

const b64 = std.base64.url_safe_no_pad.Encoder;

pub const Pkce = struct {
    verifier: [43]u8,
    challenge: [43]u8,

    pub fn init(io: Io) Pkce {
        var raw: [32]u8 = undefined;
        io.random(&raw);
        var p: Pkce = undefined;
        _ = b64.encode(&p.verifier, &raw);
        p.challenge = challengeOf(&p.verifier);
        return p;
    }

    pub fn challengeOf(verifier: []const u8) [43]u8 {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});
        var out: [43]u8 = undefined;
        _ = b64.encode(&out, &digest);
        return out;
    }
};

// ---------- Sign-in ----------

pub const Authorization = struct {
    io: Io,
    server: Io.net.Server,
    port: u16,
    pkce: Pkce,
    state: [22]u8,
    redirect_uri: []const u8,
    /// Open it in the browser.
    url: []const u8,
    cancelled: std.atomic.Value(bool) = .init(false),

    pub fn start(io: Io, arena: std.mem.Allocator, ep: Endpoints, client_id: []const u8) !*Authorization {
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try addr.listen(io, .{ .reuse_address = true });
        errdefer server.deinit(io);
        const au = try arena.create(Authorization);
        au.* = .{ .io = io, .server = server, .port = server.socket.address.getPort(), .pkce = .init(io), .state = undefined, .redirect_uri = "", .url = "" };
        var raw: [16]u8 = undefined;
        io.random(&raw);
        _ = b64.encode(&au.state, &raw);
        au.redirect_uri = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{au.port});
        var out: Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        try w.print("{s}?response_type=code&code_challenge_method=S256&access_type=offline&prompt=consent&client_id=", .{ep.authorize});
        try http.encode(w, client_id);
        try w.writeAll("&redirect_uri=");
        try http.encode(w, au.redirect_uri);
        try w.writeAll("&scope=");
        try http.encode(w, scope);
        try w.print("&code_challenge={s}&state={s}", .{ &au.pkce.challenge, &au.state });
        au.url = out.written();
        return au;
    }

    pub fn deinit(au: *Authorization) void {
        au.server.deinit(au.io);
    }

    /// Stops `waitCode` from another thread.
    pub fn cancel(au: *Authorization) void {
        au.cancelled.store(true, .release);
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(au.port) };
        const s = addr.connect(au.io, .{ .mode = .stream }) catch return;
        s.close(au.io);
    }

    /// Answers the browser until it brings the code back.
    pub fn waitCode(au: *Authorization, arena: std.mem.Allocator) ![]const u8 {
        while (true) {
            const conn = try au.server.accept(au.io);
            defer conn.close(au.io);
            if (au.cancelled.load(.acquire)) return error.Cancelled;
            if (try au.redirect(arena, conn)) |code| return code;
        }
    }

    fn redirect(au: *Authorization, arena: std.mem.Allocator, conn: Io.net.Stream) !?[]const u8 {
        var rb: [4096]u8 = undefined;
        var wb: [2048]u8 = undefined;
        var r = conn.reader(au.io, &rb);
        var w = conn.writer(au.io, &wb);
        const line = r.interface.takeDelimiterInclusive('\n') catch return null;
        var parts = std.mem.tokenizeAny(u8, line, " \r\n");
        const method = parts.next() orelse return null;
        const target = parts.next() orelse "/";
        if (!std.mem.eql(u8, method, "GET")) return respond(&w.interface, "405 Method Not Allowed", "myobs", "");
        const q = if (std.mem.indexOfScalar(u8, target, '?')) |i| target[i + 1 ..] else "";
        const code = try http.queryParam(arena, q, "code");
        const err = try http.queryParam(arena, q, "error");
        if (code == null and err == null) return respond(&w.interface, "404 Not Found", "myobs", "");
        const state = try http.queryParam(arena, q, "state") orelse "";
        if (!std.mem.eql(u8, state, &au.state)) return respond(&w.interface, "400 Bad Request", "Invalid request", "Go back to myobs and try again.");
        if (err) |e| {
            _ = respond(&w.interface, "200 OK", "YouTube was not connected", "You can close this tab.");
            return if (std.mem.eql(u8, e, "access_denied")) error.Denied else error.Rejected;
        }
        _ = respond(&w.interface, "200 OK", "YouTube connected", "You can close this tab and go back to myobs.");
        return code;
    }

    fn respond(w: *Io.Writer, status: []const u8, title: []const u8, detail: []const u8) ?[]const u8 {
        const page_fmt = "<!doctype html><meta charset=utf-8><title>myobs</title><body style=\"font:16px system-ui,sans-serif;background:#0f0f14;color:#e8e8ef;display:grid;place-items:center;height:90vh\"><div style=\"text-align:center\"><h2>{s}</h2><p style=\"color:#9a9aab\">{s}</p></div>";
        const len = std.fmt.count(page_fmt, .{ title, detail });
        w.print("HTTP/1.1 {s}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n" ++ page_fmt, .{ status, len, title, detail }) catch return null;
        w.flush() catch {};
        return null;
    }
};

// ---------- The API ----------

pub const Channel = struct { id: []const u8, title: []const u8 };
pub const Ingest = struct { server: []const u8, key: []const u8 };
pub const Broadcast = struct { id: []const u8, title: []const u8, live_chat_id: []const u8 };

pub const ChatPage = struct {
    items: []const std.json.Value,
    next_page_token: ?[]const u8,
    interval_ms: u32,
    offline: bool,
};

pub const Error = error{ Rejected, Denied, NeedsLogin, NotFound, BadReply, Cancelled, ChatEnded, QuotaExceeded };

pub const Api = struct {
    http: *http.Client,
    arena: std.mem.Allocator,
    ep: Endpoints = .{},
    cred: Credentials,
    tokens: ?*oauth.TokenStore = null,

    /// Trades the browser's code for tokens.
    pub fn finish(api: Api, au: *const Authorization, code: []const u8) !oauth.Tokens {
        return api.tokenRequest(&.{
            .{ "client_id", api.cred.id },
            .{ "code", code },
            .{ "code_verifier", &au.pkce.verifier },
            .{ "grant_type", "authorization_code" },
            .{ "redirect_uri", au.redirect_uri },
        });
    }

    pub fn renew(api: *const Api, refresh: []const u8) !oauth.Tokens {
        return api.tokenRequest(&.{ .{ "client_id", api.cred.id }, .{ "grant_type", "refresh_token" }, .{ "refresh_token", refresh } });
    }

    fn tokenRequest(api: Api, fields: []const [2][]const u8) !oauth.Tokens {
        var all: [8][2][]const u8 = undefined;
        @memcpy(all[0..fields.len], fields);
        var n = fields.len;
        if (api.cred.secret.len > 0) {
            all[n] = .{ "client_secret", api.cred.secret };
            n += 1;
        }
        const body = try http.form(api.arena, all[0..n]);
        const r = try api.http.send(api.arena, api.ep.token, .{ .method = .POST, .body = .{ .form = body } });
        const v = r.json(api.arena);
        if (!r.ok()) {
            if (std.mem.eql(u8, http.str(v, &.{"error"}) orelse "", "invalid_grant")) return error.NeedsLogin;
            return error.Rejected;
        }
        return .{ .access = http.str(v, &.{"access_token"}) orelse return error.BadReply, .refresh = http.str(v, &.{"refresh_token"}) orelse "" };
    }

    fn call(api: Api, method: std.http.Method, path: []const u8, body: http.Body) !?std.json.Value {
        const store = api.tokens orelse return error.NeedsLogin;
        const u = try std.mem.concat(api.arena, u8, &.{ api.ep.api, path });
        var snap = try store.snapshot(api.arena);
        var r = try api.http.send(api.arena, u, .{ .method = method, .body = body, .bearer = snap.access });
        if (r.status == 401) {
            try store.renew(snap.generation, &api);
            snap = try store.snapshot(api.arena);
            r = try api.http.send(api.arena, u, .{ .method = method, .body = body, .bearer = snap.access });
            if (r.status == 401) return error.NeedsLogin;
        }
        if (!r.ok()) return apiError(api.arena, r);
        return r.json(api.arena);
    }

    pub fn channel(api: Api) !Channel {
        const v = try api.call(.GET, "/channels?part=snippet&mine=true", .none);
        return .{
            .id = http.str(v, &.{ "items", "0", "id" }) orelse return error.NotFound,
            .title = http.str(v, &.{ "items", "0", "snippet", "title" }) orelse "",
        };
    }

    pub fn ingest(api: Api) !Ingest {
        const v = try api.call(.GET, "/liveStreams?part=snippet,cdn&mine=true&maxResults=50", .none);
        return pickIngest(v) orelse error.NotFound;
    }

    /// The first live broadcast with a chat, or null.
    pub fn activeBroadcast(api: Api) !?Broadcast {
        const v = try api.call(.GET, "/liveBroadcasts?part=snippet&broadcastStatus=active&broadcastType=all&maxResults=5", .none);
        for (http.items(v, &.{"items"})) |it| {
            const chat = http.str(it, &.{ "snippet", "liveChatId" }) orelse continue;
            return .{ .id = http.str(it, &.{"id"}) orelse "", .title = http.str(it, &.{ "snippet", "title" }) orelse "", .live_chat_id = chat };
        }
        return null;
    }

    pub fn chatMessages(api: Api, live_chat_id: []const u8, page_token: ?[]const u8) !ChatPage {
        var out: Io.Writer.Allocating = .init(api.arena);
        const w = &out.writer;
        try w.writeAll("/liveChat/messages?part=id,snippet,authorDetails&maxResults=200&liveChatId=");
        try http.encode(w, live_chat_id);
        if (page_token) |p| {
            try w.writeAll("&pageToken=");
            try http.encode(w, p);
        }
        const v = try api.call(.GET, out.written(), .none);
        const offline = if (http.get(v, &.{"offlineAt"})) |o| o != .null else false;
        return .{
            .items = http.items(v, &.{"items"}),
            .next_page_token = http.str(v, &.{"nextPageToken"}),
            .interval_ms = @intCast(std.math.clamp(http.int(v, &.{"pollingIntervalMillis"}) orelse 5000, 1000, 60_000)),
            .offline = offline,
        };
    }

    pub fn sendMessage(api: Api, live_chat_id: []const u8, text: []const u8) !void {
        var out: Io.Writer.Allocating = .init(api.arena);
        const w = &out.writer;
        try w.writeAll("{\"snippet\":{\"type\":\"textMessageEvent\",\"liveChatId\":");
        try http.jsonString(w, live_chat_id);
        try w.writeAll(",\"textMessageDetails\":{\"messageText\":");
        try http.jsonString(w, truncate(text, 200));
        try w.writeAll("}}}");
        _ = try api.call(.POST, "/liveChat/messages?part=snippet", .{ .json = out.written() });
    }
};

/// At most `n` code points of `s`.
pub fn truncate(s: []const u8, n: usize) []const u8 {
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    var i: usize = 0;
    while (i < n) : (i += 1) _ = it.nextCodepointSlice() orelse return s;
    return s[0..it.i];
}

pub fn pickIngest(v: ?std.json.Value) ?Ingest {
    const list = http.items(v, &.{"items"});
    if (list.len == 0) return null;
    var item = list[0];
    for (list) |it| if (http.get(it, &.{ "snippet", "isDefaultStream" })) |d| if (d == .bool and d.bool) {
        item = it;
        break;
    };
    const key = http.str(item, &.{ "cdn", "ingestionInfo", "streamName" }) orelse return null;
    if (key.len == 0) return null;
    const server = http.str(item, &.{ "cdn", "ingestionInfo", "rtmpsIngestionAddress" }) orelse
        http.str(item, &.{ "cdn", "ingestionInfo", "ingestionAddress" }) orelse "rtmps://a.rtmps.youtube.com:443/live2";
    return .{ .server = server, .key = key };
}

fn apiError(arena: std.mem.Allocator, r: http.Response) Error {
    const reason = http.str(r.json(arena), &.{ "error", "errors", "0", "reason" }) orelse "";
    if (std.mem.eql(u8, reason, "liveChatEnded")) return error.ChatEnded;
    if (std.mem.eql(u8, reason, "quotaExceeded") or std.mem.eql(u8, reason, "dailyLimitExceeded")) return error.QuotaExceeded;
    if (r.status == 404) return error.NotFound;
    return error.Rejected;
}
