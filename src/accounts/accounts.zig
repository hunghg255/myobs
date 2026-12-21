//! The signed-in accounts: each one's tokens and who it is, kept in
//! `accounts.json` beside the profile (owner-only on Unix), and the
//! outcomes of the workers (`jobs.zig`) waiting for the UI thread.
const std = @import("std");
const Io = std.Io;
const oauth = @import("oauth.zig");
const twitch = @import("twitch.zig");
const youtube = @import("youtube.zig");

pub const file_name = "accounts.json";

/// A short string in place (a login, a channel's title).
pub const Name = struct {
    buf: [128]u8 = undefined,
    len: usize = 0,

    pub fn set(n: *Name, s: []const u8) void {
        n.len = @min(s.len, n.buf.len);
        @memcpy(n.buf[0..n.len], s[0..n.len]);
    }

    pub fn get(n: *const Name) []const u8 {
        return n.buf[0..n.len];
    }
};

pub const Platform = enum { twitch, youtube };

/// What a worker reports to the UI thread.
pub const Outcome = struct {
    kind: Kind,
    platform: Platform,
    /// The error's name when it failed.
    err: ?anyerror = null,
    /// A key's server and key; a channel's title and category.
    a: Name = .{},
    b: Name = .{},

    pub const Kind = enum { signed_in, sign_in_failed, stream_key, channel, channel_saved, chat_sent };
};

pub const Account = struct {
    tokens: oauth.TokenStore,
    /// Twitch: the user's id; YouTube: the channel's id.
    id: Name = .{},
    /// Twitch: the login; YouTube: the channel's title.
    name: Name = .{},
};

pub const Accounts = struct {
    gpa: std.mem.Allocator,
    io: Io,
    twitch: Account,
    youtube: Account,
    twitch_ep: twitch.Endpoints = .{},
    youtube_ep: youtube.Endpoints = .{},
    mutex: Io.Mutex = .init,
    /// The device code to show while Twitch's sign-in waits.
    device_code: Name = .{},
    device_url: Name = .{},
    /// The page to open for Google's sign-in; the UI opens it once.
    browser_url: std.ArrayList(u8) = .empty,
    browser_opened: bool = false,
    yt_auth: ?*youtube.Authorization = null,
    /// A sign-in is running for each platform.
    signing_in: [2]bool = .{ false, false },
    /// Set to cancel the sign-ins.
    cancel: std.atomic.Value(bool) = .init(false),
    running: std.atomic.Value(u32) = .init(0),
    outcomes: [8]Outcome = undefined,
    n_outcomes: usize = 0,

    pub fn init(gpa: std.mem.Allocator, io: Io) Accounts {
        return .{ .gpa = gpa, .io = io, .twitch = .{ .tokens = .init(gpa, io) }, .youtube = .{ .tokens = .init(gpa, io) } };
    }

    /// Cancels the sign-ins, waits for the workers, frees everything.
    pub fn deinit(s: *Accounts) void {
        s.cancelSignIn();
        while (s.running.load(.acquire) > 0) Io.sleep(s.io, .fromMilliseconds(20), .awake) catch {};
        s.twitch.tokens.deinit();
        s.youtube.tokens.deinit();
        s.browser_url.deinit(s.gpa);
    }

    pub fn account(s: *Accounts, p: Platform) *Account {
        return switch (p) {
            .twitch => &s.twitch,
            .youtube => &s.youtube,
        };
    }

    pub fn signedIn(s: *Accounts, p: Platform) bool {
        return s.account(p).tokens.signedIn();
    }

    /// The account's name, copied into `buf` (workers write it).
    pub fn name(s: *Accounts, p: Platform, buf: []u8) []const u8 {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const n = s.account(p).name.get();
        const len = @min(n.len, buf.len);
        @memcpy(buf[0..len], n[0..len]);
        return buf[0..len];
    }

    pub fn signingIn(s: *Accounts, p: Platform) bool {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.signing_in[@intFromEnum(p)];
    }

    pub fn cancelSignIn(s: *Accounts) void {
        s.cancel.store(true, .release);
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.yt_auth) |au| au.cancel();
    }

    pub fn signOut(s: *Accounts, p: Platform) void {
        const acc = s.account(p);
        acc.tokens.clear();
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        acc.id = .{};
        acc.name = .{};
    }

    pub fn post(s: *Accounts, o: Outcome) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.n_outcomes == s.outcomes.len) return;
        s.outcomes[s.n_outcomes] = o;
        s.n_outcomes += 1;
    }

    /// Takes the outcomes waiting (oldest first) into `out`.
    pub fn take(s: *Accounts, out: []Outcome) []Outcome {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const n = @min(out.len, s.n_outcomes);
        @memcpy(out[0..n], s.outcomes[0..n]);
        std.mem.copyForwards(Outcome, s.outcomes[0 .. s.n_outcomes - n], s.outcomes[n..s.n_outcomes]);
        s.n_outcomes -= n;
        return out[0..n];
    }

    /// Something is still running (the UI keeps drawing to show it).
    pub fn busy(s: *Accounts) bool {
        return s.running.load(.acquire) > 0;
    }

    // ---------- accounts.json ----------

    const Saved = struct {
        access: []const u8 = "",
        refresh: []const u8 = "",
        id: []const u8 = "",
        name: []const u8 = "",
    };
    const File = struct { twitch: Saved = .{}, youtube: Saved = .{} };

    pub fn loadJson(s: *Accounts, json: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const f = try std.json.parseFromSliceLeaky(File, arena.allocator(), json, .{ .ignore_unknown_fields = true });
        inline for (.{ .twitch, .youtube }) |p| {
            const saved = @field(f, @tagName(p));
            const acc = s.account(p);
            if (saved.access.len > 0) try acc.tokens.set(.{ .access = saved.access, .refresh = saved.refresh });
            acc.tokens.dirty = false;
            acc.id.set(saved.id);
            acc.name.set(saved.name);
        }
    }

    pub fn toJson(s: *Accounts, arena: std.mem.Allocator) ![]u8 {
        var f: File = .{};
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        inline for (.{ .twitch, .youtube }) |p| {
            const acc = s.account(p);
            const t = try acc.tokens.tokens(arena);
            @field(f, @tagName(p)) = .{ .access = t.access, .refresh = if (t.access.len > 0) t.refresh else "", .id = try arena.dupe(u8, acc.id.get()), .name = try arena.dupe(u8, acc.name.get()) };
        }
        return std.json.Stringify.valueAlloc(arena, f, .{ .whitespace = .indent_2 });
    }

    pub fn load(s: *Accounts, dir: Io.Dir) !void {
        const json = try dir.readFileAlloc(s.io, file_name, s.gpa, .limited(1024 * 1024));
        defer s.gpa.free(json);
        try s.loadJson(json);
    }

    /// Saves when the tokens changed since the last save.
    pub fn saveIfDirty(s: *Accounts, dir: Io.Dir) !void {
        if (!s.twitch.tokens.dirty and !s.youtube.tokens.dirty) return;
        s.twitch.tokens.dirty = false;
        s.youtube.tokens.dirty = false;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const json = try s.toJson(arena.allocator());
        const tmp = file_name ++ ".tmp";
        const perms: Io.File.Permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600);
        const file = try dir.createFile(s.io, tmp, .{ .permissions = perms });
        defer file.close(s.io);
        try file.writeStreamingAll(s.io, json);
        try dir.rename(tmp, dir, file_name, s.io);
    }
};

test "saves and loads the accounts" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var a: Accounts = .init(gpa, io);
    defer a.deinit();
    try a.twitch.tokens.set(.{ .access = "ta", .refresh = "tr" });
    a.twitch.name.set("ada");
    a.twitch.id.set("42");
    try a.saveIfDirty(tmp.dir);
    var b: Accounts = .init(gpa, io);
    defer b.deinit();
    try b.load(tmp.dir);
    try std.testing.expect(b.signedIn(.twitch));
    try std.testing.expect(!b.signedIn(.youtube));
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("ada", b.name(.twitch, &buf));
    b.signOut(.twitch);
    try std.testing.expect(!b.signedIn(.twitch));
    b.post(.{ .kind = .signed_in, .platform = .youtube });
    var out: [4]Outcome = undefined;
    try std.testing.expectEqual(@as(usize, 1), b.take(&out).len);
    try std.testing.expectEqual(@as(usize, 0), b.take(&out).len);
}
