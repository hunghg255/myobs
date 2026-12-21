//! The Twitch and YouTube clients against a fake server on the loopback.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const Fake = @import("../net/fake_http.zig").Fake;
const oauth = @import("oauth.zig");
const twitch = @import("twitch.zig");
const youtube = @import("youtube.zig");

test "twitch: device flow, renewal on 401, stream key and channel" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const f = try Fake.start(gpa, io, &.{
        .{ .method = "POST", .path = "/oauth2/device", .body =
        \\{"device_code":"dc","user_code":"ABCD-EFGH","verification_uri":"https://www.twitch.tv/activate?device-code=ABCD-EFGH","expires_in":1800,"interval":5}
        },
        .{ .method = "POST", .path = "/oauth2/token", .status = 400, .once = true, .body = "{\"status\":400,\"message\":\"authorization_pending\"}" },
        .{ .method = "POST", .path = "/oauth2/token", .once = true, .body = "{\"access_token\":\"a1\",\"refresh_token\":\"r1\"}" },
        // The first token has expired: renewed, then the call is made again.
        .{ .path = "/helix/users", .status = 401, .once = true, .body = "{\"message\":\"Invalid OAuth token\"}" },
        .{ .method = "POST", .path = "/oauth2/token", .once = true, .body = "{\"access_token\":\"a2\",\"refresh_token\":\"r2\"}" },
        .{ .path = "/helix/users", .body = "{\"data\":[{\"id\":\"42\",\"login\":\"ada\",\"display_name\":\"Ada\"}]}" },
        .{ .path = "/helix/streams/key?broadcaster_id=42", .body = "{\"data\":[{\"stream_key\":\"live_42_xyz\"}]}" },
        .{ .path = "/helix/channels?broadcaster_id=42", .body = "{\"data\":[{\"title\":\"Hi\",\"game_id\":\"509658\",\"game_name\":\"Just Chatting\"}]}" },
        .{ .method = "PATCH", .path = "/helix/channels?broadcaster_id=42", .status = 204 },
        .{ .path = "/helix/search/categories", .body = "{\"data\":[{\"id\":\"1\",\"name\":\"Zig Zag\"},{\"id\":\"2\",\"name\":\"Zig\"}]}" },
    });
    defer f.stop();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var hc: http.Client = .init(gpa, io);
    defer hc.deinit();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const api: twitch.Api = .{
        .http = &hc,
        .arena = arena.allocator(),
        .ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") },
        .client_id = "cid",
        .tokens = &store,
    };
    const dev = try api.startDevice();
    try std.testing.expectEqualStrings("ABCD-EFGH", dev.user_code);
    try std.testing.expect(try api.pollDevice(dev.device_code) == .pending);
    const done = try api.pollDevice(dev.device_code);
    try store.set(done.done);
    const u = try api.user();
    try std.testing.expectEqualStrings("ada", u.login);
    try std.testing.expectEqualStrings("a2", (try store.tokens(arena.allocator())).access);
    try std.testing.expectEqualStrings("live_42_xyz", try api.streamKey(u.id));
    const ch = try api.channel(u.id);
    try std.testing.expectEqualStrings("Just Chatting", ch.game_name);
    const cat = (try api.searchCategory("zig")).?;
    try std.testing.expectEqualStrings("2", cat.id);
    try api.updateChannel(u.id, "New \"title\"", cat.id);
    // What was sent: the form of the device request, the renewal, the body
    // of the update.
    try std.testing.expect(std.mem.indexOf(u8, f.request(0), "client_id=cid&scopes=channel%3Aread%3Astream_key") != null);
    try std.testing.expect(std.mem.indexOf(u8, f.request(4), "grant_type=refresh_token&refresh_token=r1") != null);
    var found = false;
    for (0..f.count()) |i| if (std.mem.indexOf(u8, f.request(i), "{\"title\":\"New \\\"title\\\"\",\"game_id\":\"2\"}") != null) {
        found = true;
    };
    try std.testing.expect(found);
}

test "twitch: an expired code and a refused renewal" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const f = try Fake.start(gpa, io, &.{
        .{ .method = "POST", .path = "/oauth2/token", .status = 400, .once = true, .body = "{\"message\":\"expired_token\"}" },
        .{ .path = "/helix/users", .status = 401, .body = "{\"message\":\"Invalid OAuth token\"}" },
        .{ .method = "POST", .path = "/oauth2/token", .status = 400, .body = "{\"message\":\"Invalid refresh token\"}" },
    });
    defer f.stop();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var hc: http.Client = .init(gpa, io);
    defer hc.deinit();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    try store.set(.{ .access = "old", .refresh = "r" });
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const api: twitch.Api = .{ .http = &hc, .arena = arena.allocator(), .ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") }, .client_id = "cid", .tokens = &store };
    try std.testing.expectError(error.Expired, api.pollDevice("dc"));
    try std.testing.expectError(error.NeedsLogin, api.user());
}

test "youtube: PKCE challenge (checked against openssl)" {
    const c = youtube.Pkce.challengeOf("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk");
    try std.testing.expectEqualStrings("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", &c);
    const p = youtube.Pkce.init(std.testing.io);
    try std.testing.expectEqualSlices(u8, &youtube.Pkce.challengeOf(&p.verifier), &p.challenge);
}

fn get(io: Io, port: u16, target: []const u8, out: []u8) ![]const u8 {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const s = try addr.connect(io, .{ .mode = .stream });
    defer s.close(io);
    var wb: [512]u8 = undefined;
    var w = s.writer(io, &wb);
    try w.interface.print("GET {s} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", .{target});
    try w.interface.flush();
    var rb: [4096]u8 = undefined;
    var r = s.reader(io, &rb);
    var n: usize = 0;
    while (n < out.len) {
        const got = r.interface.readSliceShort(out[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    return out[0..n];
}

test "youtube: the loopback redirect brings the code back" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const au = try youtube.Authorization.start(io, arena.allocator(), .{}, "client id");
    defer au.deinit();
    try std.testing.expect(std.mem.indexOf(u8, au.url, "code_challenge_method=S256") != null);
    try std.testing.expect(std.mem.indexOf(u8, au.url, "redirect_uri=http%3A%2F%2F127.0.0.1%3A") != null);
    try std.testing.expect(std.mem.indexOf(u8, au.url, "client_id=client%20id") != null);
    var wait = try io.concurrent(youtube.Authorization.waitCode, .{ au, arena.allocator() });
    var page: [2048]u8 = undefined;
    try std.testing.expect(std.mem.startsWith(u8, try get(io, au.port, "/favicon.ico", &page), "HTTP/1.1 404"));
    try std.testing.expect(std.mem.startsWith(u8, try get(io, au.port, "/?state=wrong&code=x", &page), "HTTP/1.1 400"));
    var target: [128]u8 = undefined;
    const ok = try get(io, au.port, try std.fmt.bufPrint(&target, "/?state={s}&code=4%2Fabc&scope=x", .{&au.state}), &page);
    try std.testing.expect(std.mem.indexOf(u8, ok, "YouTube connected") != null);
    try std.testing.expectEqualStrings("4/abc", try wait.await(io));
}

test "youtube: sign-in can be cancelled" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const au = try youtube.Authorization.start(io, arena.allocator(), .{}, "c");
    defer au.deinit();
    var wait = try io.concurrent(youtube.Authorization.waitCode, .{ au, arena.allocator() });
    au.cancel();
    try std.testing.expectError(error.Cancelled, wait.await(io));
}

test "youtube: tokens, ingest, broadcast and chat" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const f = try Fake.start(gpa, io, &.{
        .{ .method = "POST", .path = "/token", .body = "{\"access_token\":\"ya1\",\"refresh_token\":\"yr1\"}" },
        .{ .path = "/api/channels", .body = "{\"items\":[{\"id\":\"UC1\",\"snippet\":{\"title\":\"Ada TV\"}}]}" },
        .{ .path = "/api/liveStreams", .body =
        \\{"items":[{"snippet":{"isDefaultStream":false},"cdn":{"ingestionInfo":{"streamName":"other"}}},
        \\{"snippet":{"isDefaultStream":true},"cdn":{"ingestionInfo":{"streamName":"abcd-efgh","rtmpsIngestionAddress":"rtmps://a.rtmps.youtube.com/live2"}}}]}
        },
        .{ .path = "/api/liveBroadcasts", .body = "{\"items\":[{\"id\":\"v0\",\"snippet\":{\"title\":\"No chat\"}},{\"id\":\"v1\",\"snippet\":{\"title\":\"Live\",\"liveChatId\":\"c1\"}}]}" },
        .{ .path = "/api/liveChat/messages?part=id,snippet,authorDetails&maxResults=200&liveChatId=c1&pageToken=p1", .status = 403, .body = "{\"error\":{\"code\":403,\"errors\":[{\"reason\":\"liveChatEnded\"}]}}" },
        .{ .path = "/api/liveChat/messages?part=id", .body = "{\"items\":[{\"id\":\"m1\"}],\"nextPageToken\":\"p1\",\"pollingIntervalMillis\":300}" },
        .{ .method = "POST", .path = "/api/liveChat/messages", .body = "{}" },
    });
    defer f.stop();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var hc: http.Client = .init(gpa, io);
    defer hc.deinit();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const api: youtube.Api = .{
        .http = &hc,
        .arena = arena.allocator(),
        .ep = .{ .token = f.url(&b1, "/token"), .api = f.url(&b2, "/api") },
        .cred = .{ .id = "yid", .secret = "ysec" },
        .tokens = &store,
    };
    const au = try youtube.Authorization.start(io, arena.allocator(), .{}, "yid");
    defer au.deinit();
    try store.set(try api.finish(au, "4/abc"));
    try std.testing.expect(std.mem.indexOf(u8, f.request(0), "code=4%2Fabc&code_verifier=") != null);
    try std.testing.expect(std.mem.indexOf(u8, f.request(0), "&client_secret=ysec") != null);
    try std.testing.expectEqualStrings("Ada TV", (try api.channel()).title);
    const in = try api.ingest();
    try std.testing.expectEqualStrings("abcd-efgh", in.key);
    const b = (try api.activeBroadcast()).?;
    try std.testing.expectEqualStrings("c1", b.live_chat_id);
    const page = try api.chatMessages(b.live_chat_id, null);
    try std.testing.expectEqual(@as(usize, 1), page.items.len);
    try std.testing.expectEqual(@as(u32, 1000), page.interval_ms);
    try std.testing.expectError(error.ChatEnded, api.chatMessages(b.live_chat_id, page.next_page_token));
    try api.sendMessage("c1", "héllo");
    try std.testing.expect(std.mem.indexOf(u8, f.request(f.count() - 1), "\"messageText\":\"héllo\"") != null);
}

test "youtube: truncate counts code points" {
    try std.testing.expectEqualStrings("hé", youtube.truncate("héllo", 2));
    try std.testing.expectEqualStrings("ab", youtube.truncate("ab", 5));
}
