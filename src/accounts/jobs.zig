//! The account work that waits on the network, each on a thread of its
//! own: signing in, fetching a stream key, reading and saving the Twitch
//! channel. Each reports one `Outcome`; nothing here touches the UI.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const twitch = @import("twitch.zig");
const youtube = @import("youtube.zig");
const acc = @import("accounts.zig");
const Accounts = acc.Accounts;
const Outcome = acc.Outcome;

pub const Work = union(enum) {
    twitch_sign_in,
    youtube_sign_in,
    stream_key: acc.Platform,
    load_channel,
    /// The title and the category's name (empty keeps the category).
    save_channel: struct { title: []const u8, category: []const u8 },
};

const Job = struct {
    s: *Accounts,
    arena: std.heap.ArenaAllocator,
    work: Work,
    twitch_id: []const u8,
    yt: youtube.Credentials,
};

/// Starts `work` on a thread. The client ids are copied.
pub fn spawn(s: *Accounts, work: Work, twitch_client_id: []const u8, yt: youtube.Credentials) !void {
    const j = try s.gpa.create(Job);
    errdefer s.gpa.destroy(j);
    j.* = .{ .s = s, .arena = .init(s.gpa), .work = work, .twitch_id = "", .yt = .{ .id = "" } };
    errdefer j.arena.deinit();
    const a = j.arena.allocator();
    j.twitch_id = try a.dupe(u8, twitch_client_id);
    j.yt = .{ .id = try a.dupe(u8, yt.id), .secret = try a.dupe(u8, yt.secret) };
    if (work == .save_channel) j.work = .{ .save_channel = .{ .title = try a.dupe(u8, work.save_channel.title), .category = try a.dupe(u8, work.save_channel.category) } };
    switch (work) {
        .twitch_sign_in, .youtube_sign_in => {
            const p: acc.Platform = if (work == .twitch_sign_in) .twitch else .youtube;
            s.mutex.lockUncancelable(s.io);
            defer s.mutex.unlock(s.io);
            if (s.signing_in[@intFromEnum(p)]) return error.Busy;
            s.signing_in[@intFromEnum(p)] = true;
            s.cancel.store(false, .release);
        },
        else => {},
    }
    _ = s.running.fetchAdd(1, .acq_rel);
    errdefer _ = s.running.fetchSub(1, .acq_rel);
    const th = try std.Thread.spawn(.{}, run, .{j});
    th.detach();
}

fn run(j: *Job) void {
    const s = j.s;
    defer {
        j.arena.deinit();
        s.gpa.destroy(j);
        _ = s.running.fetchSub(1, .acq_rel);
    }
    var hc: http.Client = .init(s.gpa, s.io);
    defer hc.deinit();
    const a = j.arena.allocator();
    const tw: twitch.Api = .{ .http = &hc, .arena = a, .ep = s.twitch_ep, .client_id = j.twitch_id, .tokens = &s.twitch.tokens };
    const yt: youtube.Api = .{ .http = &hc, .arena = a, .ep = s.youtube_ep, .cred = j.yt, .tokens = &s.youtube.tokens };
    switch (j.work) {
        .twitch_sign_in => {
            const r = twitchSignIn(s, tw);
            finishSignIn(s, .twitch, r);
        },
        .youtube_sign_in => {
            const r = youtubeSignIn(s, yt, a);
            finishSignIn(s, .youtube, r);
        },
        .stream_key => |p| {
            var o: Outcome = .{ .kind = .stream_key, .platform = p };
            fetchKey(s, p, tw, yt, &o) catch |e| {
                o.err = e;
            };
            s.post(o);
        },
        .load_channel => {
            var o: Outcome = .{ .kind = .channel, .platform = .twitch };
            if (tw.channel(userId(s, a))) |ch| {
                o.a.set(ch.title);
                o.b.set(ch.game_name);
            } else |e| o.err = e;
            s.post(o);
        },
        .save_channel => |sc| {
            var o: Outcome = .{ .kind = .channel_saved, .platform = .twitch };
            saveChannel(s, tw, a, sc.title, sc.category, &o) catch |e| {
                o.err = e;
            };
            s.post(o);
        },
    }
}

fn userId(s: *Accounts, a: std.mem.Allocator) []const u8 {
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    return a.dupe(u8, s.twitch.id.get()) catch "";
}

fn finishSignIn(s: *Accounts, p: acc.Platform, r: anyerror!void) void {
    s.mutex.lockUncancelable(s.io);
    s.signing_in[@intFromEnum(p)] = false;
    s.device_code = .{};
    s.device_url = .{};
    if (p == .youtube) {
        s.browser_url.clearRetainingCapacity();
        s.browser_opened = false;
    }
    s.mutex.unlock(s.io);
    if (r) |_| {
        var o: Outcome = .{ .kind = .signed_in, .platform = p };
        var buf: [128]u8 = undefined;
        o.a.set(s.name(p, &buf));
        s.post(o);
    } else |e| {
        if (e != error.Cancelled) s.post(.{ .kind = .sign_in_failed, .platform = p, .err = e });
    }
}

fn twitchSignIn(s: *Accounts, tw: twitch.Api) !void {
    const dev = try tw.startDevice();
    {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        s.device_code.set(dev.user_code);
        s.device_url.set(dev.verification_uri);
        s.browser_url.clearRetainingCapacity();
        try s.browser_url.appendSlice(s.gpa, dev.verification_uri);
        s.browser_opened = false;
    }
    var interval_ms: u32 = @intCast(std.math.clamp(dev.interval, 1, 30) * 1000);
    const deadline = Io.Clock.awake.now(s.io).nanoseconds + @as(i96, std.math.clamp(dev.expires_in, 60, 3600)) * std.time.ns_per_s;
    while (true) {
        var waited: u32 = 0;
        while (waited < interval_ms) : (waited += 100) {
            if (s.cancel.load(.acquire)) return error.Cancelled;
            try Io.sleep(s.io, .fromMilliseconds(100), .awake);
        }
        if (Io.Clock.awake.now(s.io).nanoseconds > deadline) return error.Expired;
        switch (tw.pollDevice(dev.device_code) catch |e| switch (e) {
            error.Expired, error.Denied => return e,
            // A network hiccup: try again at the next tick, more slowly.
            else => {
                interval_ms = @min(interval_ms + 1000, 30_000);
                continue;
            },
        }) {
            .pending => {},
            .done => |t| {
                try s.twitch.tokens.set(t);
                const u = try tw.user();
                s.mutex.lockUncancelable(s.io);
                defer s.mutex.unlock(s.io);
                s.twitch.id.set(u.id);
                s.twitch.name.set(u.login);
                s.twitch.tokens.dirty = true;
                return;
            },
        }
    }
}

fn youtubeSignIn(s: *Accounts, yt: youtube.Api, a: std.mem.Allocator) !void {
    const au = try youtube.Authorization.start(s.io, a, s.youtube_ep, yt.cred.id);
    defer au.deinit();
    {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.cancel.load(.acquire)) return error.Cancelled;
        s.yt_auth = au;
        s.browser_url.clearRetainingCapacity();
        try s.browser_url.appendSlice(s.gpa, au.url);
        s.browser_opened = false;
    }
    defer {
        s.mutex.lockUncancelable(s.io);
        s.yt_auth = null;
        s.mutex.unlock(s.io);
    }
    const code = try au.waitCode(a);
    try s.youtube.tokens.set(try yt.finish(au, code));
    const ch = try yt.channel();
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    s.youtube.id.set(ch.id);
    s.youtube.name.set(ch.title);
    s.youtube.tokens.dirty = true;
}

fn fetchKey(s: *Accounts, p: acc.Platform, tw: twitch.Api, yt: youtube.Api, o: *Outcome) !void {
    switch (p) {
        .twitch => {
            const key = try tw.streamKey(userId(s, tw.arena));
            o.a.set(@import("../config/types.zig").Platform.twitch.defaultServer());
            o.b.set(key);
        },
        .youtube => {
            const in = try yt.ingest();
            o.a.set(in.server);
            o.b.set(in.key);
        },
    }
}

fn saveChannel(s: *Accounts, tw: twitch.Api, a: std.mem.Allocator, title: []const u8, category: []const u8, o: *Outcome) !void {
    var game_id: []const u8 = "";
    if (category.len > 0) {
        const cat = try tw.searchCategory(category) orelse return error.CategoryNotFound;
        game_id = cat.id;
        o.b.set(cat.name);
    }
    try tw.updateChannel(userId(s, a), title, game_id);
    o.a.set(title);
}

test "signs in to Twitch and fetches the key through workers" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .method = "POST", .path = "/oauth2/device", .body = "{\"device_code\":\"dc\",\"user_code\":\"WXYZ\",\"verification_uri\":\"https://www.twitch.tv/activate\",\"expires_in\":600,\"interval\":1}" },
        .{ .method = "POST", .path = "/oauth2/token", .body = "{\"access_token\":\"a1\",\"refresh_token\":\"r1\"}" },
        .{ .path = "/helix/users", .body = "{\"data\":[{\"id\":\"42\",\"login\":\"ada\",\"display_name\":\"Ada\"}]}" },
        .{ .path = "/helix/streams/key", .body = "{\"data\":[{\"stream_key\":\"live_42\"}]}" },
    });
    defer f.stop();
    var s: Accounts = .init(gpa, io);
    defer s.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    s.twitch_ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") };
    try spawn(&s, .twitch_sign_in, "cid", .{ .id = "" });
    try std.testing.expectError(error.Busy, spawn(&s, .twitch_sign_in, "cid", .{ .id = "" }));
    var out: [4]Outcome = undefined;
    const got = try waitOutcome(&s, &out);
    try std.testing.expectEqual(Outcome.Kind.signed_in, got.kind);
    try std.testing.expectEqualStrings("ada", got.a.get());
    try spawn(&s, .{ .stream_key = .twitch }, "cid", .{ .id = "" });
    const key = try waitOutcome(&s, &out);
    try std.testing.expectEqualStrings("live_42", key.b.get());
    try std.testing.expectEqualStrings("rtmps://live.twitch.tv:443/app", key.a.get());
}

fn waitOutcome(s: *Accounts, out: []Outcome) !Outcome {
    for (0..500) |_| {
        const got = s.take(out[0..1]);
        if (got.len == 1) return got[0];
        try Io.sleep(s.io, .fromMilliseconds(10), .awake);
    }
    return error.Timeout;
}
