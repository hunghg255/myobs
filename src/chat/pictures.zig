//! The chat's pictures (emotes, emojis, badges) by URL: fetched by one
//! thread, kept as encoded PNG for `ui.image`, which decodes each once.
//! The UI asks every frame; a picture not there yet is queued and the
//! message shows its text meanwhile. At most `max_pictures` are kept.
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");

pub const max_pictures = 512;
/// An emote at 2× is a few KB; anything larger is not a chat picture.
const max_bytes = 256 * 1024;

const State = enum { queued, ready, failed };

const Entry = struct {
    state: State,
    bytes: []const u8 = "",
};

pub const Pictures = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    map: std.StringHashMapUnmanaged(Entry) = .empty,
    queue: std.ArrayList([]const u8) = .empty,
    thread: ?std.Thread = null,
    stopping: bool = false,
    /// Bumped when a picture comes in.
    version: std.atomic.Value(u32) = .init(0),

    pub fn init(gpa: std.mem.Allocator, io: Io) Pictures {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(p: *Pictures) void {
        p.mutex.lockUncancelable(p.io);
        p.stopping = true;
        p.cond.signal(p.io);
        p.mutex.unlock(p.io);
        if (p.thread) |t| t.join();
        var it = p.map.iterator();
        while (it.next()) |e| {
            p.gpa.free(e.key_ptr.*);
            p.gpa.free(e.value_ptr.bytes);
        }
        p.map.deinit(p.gpa);
        p.queue.deinit(p.gpa);
    }

    /// The PNG at `url` if it is in; else queues it and returns null.
    /// The bytes stay while `Pictures` lives.
    pub fn get(p: *Pictures, url: []const u8) ?[]const u8 {
        if (url.len == 0) return null;
        p.mutex.lockUncancelable(p.io);
        defer p.mutex.unlock(p.io);
        if (p.map.get(url)) |e| return if (e.state == .ready) e.bytes else null;
        if (p.map.count() >= max_pictures or p.stopping) return null;
        const key = p.gpa.dupe(u8, url) catch return null;
        p.map.put(p.gpa, key, .{ .state = .queued }) catch {
            p.gpa.free(key);
            return null;
        };
        p.queue.append(p.gpa, key) catch {};
        if (p.thread == null) p.thread = std.Thread.spawn(.{}, run, .{p}) catch null;
        p.cond.signal(p.io);
        return null;
    }

    /// Puts a picture in without fetching it (tests, previews).
    pub fn put(p: *Pictures, url: []const u8, png: []const u8) !void {
        const key = try p.gpa.dupe(u8, url);
        errdefer p.gpa.free(key);
        const bytes = try p.gpa.dupe(u8, png);
        p.mutex.lockUncancelable(p.io);
        defer p.mutex.unlock(p.io);
        const gop = try p.map.getOrPut(p.gpa, key);
        if (gop.found_existing) {
            p.gpa.free(key);
            p.gpa.free(gop.value_ptr.bytes);
        }
        gop.value_ptr.* = .{ .state = .ready, .bytes = bytes };
        _ = p.version.fetchAdd(1, .release);
    }

    pub fn pending(p: *Pictures) bool {
        p.mutex.lockUncancelable(p.io);
        defer p.mutex.unlock(p.io);
        return p.queue.items.len > 0;
    }

    fn run(p: *Pictures) void {
        var hc: http.Client = .init(p.gpa, p.io);
        defer hc.deinit();
        while (true) {
            p.mutex.lockUncancelable(p.io);
            while (p.queue.items.len == 0 and !p.stopping) p.cond.waitUncancelable(p.io, &p.mutex);
            if (p.stopping) {
                p.mutex.unlock(p.io);
                return;
            }
            // Keys are owned by the map, which only grows: safe to read.
            const url = p.queue.orderedRemove(0);
            p.mutex.unlock(p.io);
            const bytes = fetch(p, &hc, url);
            p.mutex.lockUncancelable(p.io);
            if (p.map.getPtr(url)) |e| e.* = if (bytes) |b| .{ .state = .ready, .bytes = b } else .{ .state = .failed };
            p.mutex.unlock(p.io);
            _ = p.version.fetchAdd(1, .release);
        }
    }

    fn fetch(p: *Pictures, hc: *http.Client, url: []const u8) ?[]const u8 {
        var arena: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena.deinit();
        const r = hc.send(arena.allocator(), url, .{}) catch return null;
        if (!r.ok() or r.body.len > max_bytes or !isPng(r.body)) return null;
        return p.gpa.dupe(u8, r.body) catch null;
    }
};

pub fn isPng(b: []const u8) bool {
    return b.len > 8 and std.mem.eql(u8, b[0..8], "\x89PNG\r\n\x1a\n");
}

/// A 1×1 PNG, for tests.
pub const tiny_png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\x0dIDATx\x9cc\xf8\xcf\xc0\xf0\x1f\x00\x05\x00\x01\xff\x89\x99=\x1d\x00\x00\x00\x00IEND\xaeB`\x82";

test "fetches PNGs once and refuses the rest" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .path = "/e/25", .body = tiny_png },
        .{ .path = "/e/html", .body = "<html>" },
    });
    defer f.stop();
    var p: Pictures = .init(gpa, io);
    defer p.deinit();
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const good = f.url(&b1, "/e/25");
    const bad = f.url(&b2, "/e/html");
    try std.testing.expect(p.get(good) == null);
    try std.testing.expect(p.get(bad) == null);
    var tries: usize = 0;
    while (p.get(good) == null and tries < 300) : (tries += 1) try Io.sleep(io, .fromMilliseconds(10), .awake);
    try std.testing.expectEqualStrings(tiny_png, p.get(good).?);
    while (p.pending() and tries < 600) : (tries += 1) try Io.sleep(io, .fromMilliseconds(10), .awake);
    try std.testing.expect(p.get(bad) == null);
    // Each URL was fetched once.
    try std.testing.expectEqual(@as(usize, 2), f.count());
    try p.put("x", tiny_png);
    try std.testing.expect(p.get("x") != null);
}
