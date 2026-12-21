//! An account's tokens, shared by the UI and the worker threads. A 401
//! renews them once per generation: a thread that saw the old token waits
//! for, then uses, the renewal another thread already made. After
//! midulive's `src/oauth.rs`.
const std = @import("std");
const Io = std.Io;

pub const Tokens = struct {
    access: []const u8,
    /// Empty when the provider gave none (then a 401 means sign in again).
    refresh: []const u8 = "",
};

pub const Snapshot = struct {
    access: []const u8,
    generation: u32,
};

pub const TokenStore = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    access: []u8 = &.{},
    refresh: []u8 = &.{},
    generation: u32 = 0,
    /// Set by each change, so the app saves the tokens on its thread.
    dirty: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: Io) TokenStore {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *TokenStore) void {
        s.gpa.free(s.access);
        s.gpa.free(s.refresh);
        s.* = .init(s.gpa, s.io);
    }

    pub fn signedIn(s: *TokenStore) bool {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.access.len > 0;
    }

    /// Replaces both tokens (sign in, load); an empty refresh keeps the old.
    pub fn set(s: *TokenStore, t: Tokens) !void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        try s.setLocked(t);
    }

    fn setLocked(s: *TokenStore, t: Tokens) !void {
        const access = try s.gpa.dupe(u8, t.access);
        errdefer s.gpa.free(access);
        if (t.refresh.len > 0 or t.access.len == 0) {
            const refresh = try s.gpa.dupe(u8, t.refresh);
            s.gpa.free(s.refresh);
            s.refresh = refresh;
        }
        s.gpa.free(s.access);
        s.access = access;
        s.generation +%= 1;
        s.dirty = true;
    }

    pub fn clear(s: *TokenStore) void {
        s.set(.{ .access = "" }) catch {};
    }

    /// The access token, copied into `arena`, and its generation.
    pub fn snapshot(s: *TokenStore, arena: std.mem.Allocator) !Snapshot {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return .{ .access = try arena.dupe(u8, s.access), .generation = s.generation };
    }

    /// Both tokens, copied into `arena` (to save them).
    pub fn tokens(s: *TokenStore, arena: std.mem.Allocator) !Tokens {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return .{ .access = try arena.dupe(u8, s.access), .refresh = try arena.dupe(u8, s.refresh) };
    }

    /// Renews the tokens if they are still those of `generation`, by
    /// `renewer.renew(refresh_token) !Tokens`; the lock is held meanwhile
    /// so only one thread renews.
    pub fn renew(s: *TokenStore, generation: u32, renewer: anytype) !void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.generation != generation) return;
        if (s.refresh.len == 0) return error.NeedsLogin;
        const t = try renewer.renew(s.refresh);
        try s.setLocked(t);
    }
};

test "renews once per generation" {
    var s: TokenStore = .init(std.testing.allocator, std.testing.io);
    defer s.deinit();
    try s.set(.{ .access = "a1", .refresh = "r1" });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const snap = try s.snapshot(arena.allocator());
    const R = struct {
        calls: u32 = 0,
        fn renew(r: *@This(), refresh: []const u8) !Tokens {
            try std.testing.expectEqualStrings("r1", refresh);
            r.calls += 1;
            return .{ .access = "a2" };
        }
    };
    var r: R = .{};
    try s.renew(snap.generation, &r);
    try s.renew(snap.generation, &r);
    try std.testing.expectEqual(@as(u32, 1), r.calls);
    const t = try s.tokens(arena.allocator());
    try std.testing.expectEqualStrings("a2", t.access);
    try std.testing.expectEqualStrings("r1", t.refresh);
    s.clear();
    try std.testing.expect(!s.signedIn());
}
