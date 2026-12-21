//! The unified chat: Twitch's and YouTube's messages in one list, filled
//! by the readers' threads and read by the UI. The newest `capacity`
//! messages are kept. After midulive's `src/ui/chat.rs` model.
const std = @import("std");
const Io = std.Io;

pub const Source = enum { twitch, youtube, system };

pub const Status = enum(u8) { off, connecting, connected, failed };

pub const Message = struct {
    source: Source,
    author: []const u8,
    text: []const u8,
    /// 0xRRGGBB, or null for the theme's color.
    color: ?u32 = null,
    /// A paid message's amount ("$5.00"), else empty.
    amount: []const u8 = "",
    /// Sent from myobs.
    own: bool = false,
};

pub const capacity = 300;

pub const Chat = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    ring: [capacity]Message = undefined,
    /// Index of the oldest message and how many there are.
    head: usize = 0,
    len: usize = 0,
    /// Bumped by each change; the UI redraws when it moves.
    version: std.atomic.Value(u32) = .init(0),
    status: [2]std.atomic.Value(u8) = .{ .init(0), .init(0) },

    pub fn init(gpa: std.mem.Allocator, io: Io) Chat {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(c: *Chat) void {
        c.clear();
    }

    pub fn clear(c: *Chat) void {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        for (0..c.len) |i| free(c.gpa, c.ring[(c.head + i) % capacity]);
        c.head = 0;
        c.len = 0;
        _ = c.version.fetchAdd(1, .release);
    }

    /// Copies `m` in; the oldest message goes when full.
    pub fn push(c: *Chat, m: Message) void {
        const owned = dupe(c.gpa, m) catch return;
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        if (c.len == capacity) {
            free(c.gpa, c.ring[c.head]);
            c.ring[c.head] = owned;
            c.head = (c.head + 1) % capacity;
        } else {
            c.ring[(c.head + c.len) % capacity] = owned;
            c.len += 1;
        }
        _ = c.version.fetchAdd(1, .release);
    }

    /// A notice from myobs itself ("Connected to #ada").
    pub fn notice(c: *Chat, source: Source, text: []const u8) void {
        c.push(.{ .source = source, .author = "", .text = text });
    }

    pub fn setStatus(c: *Chat, source: Source, s: Status) void {
        if (source == .system) return;
        c.status[@intFromEnum(source)].store(@intFromEnum(s), .release);
        _ = c.version.fetchAdd(1, .release);
    }

    pub fn statusOf(c: *Chat, source: Source) Status {
        if (source == .system) return .connected;
        return @enumFromInt(c.status[@intFromEnum(source)].load(.acquire));
    }

    /// The newest `max` messages, oldest first, copied into `arena`.
    pub fn latest(c: *Chat, arena: std.mem.Allocator, max: usize) ![]Message {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        const n = @min(max, c.len);
        const out = try arena.alloc(Message, n);
        for (out, 0..) |*m, i| m.* = try dupe(arena, c.ring[(c.head + c.len - n + i) % capacity]);
        return out;
    }
};

fn dupe(a: std.mem.Allocator, m: Message) !Message {
    var o = m;
    o.author = try a.dupe(u8, m.author);
    errdefer a.free(o.author);
    o.text = try a.dupe(u8, m.text);
    errdefer a.free(o.text);
    o.amount = try a.dupe(u8, m.amount);
    return o;
}

fn free(a: std.mem.Allocator, m: Message) void {
    a.free(m.author);
    a.free(m.text);
    a.free(m.amount);
}

/// "#1E90FF" → 0x1E90FF.
pub fn parseColor(s: []const u8) ?u32 {
    if (s.len != 7 or s[0] != '#') return null;
    return std.fmt.parseInt(u32, s[1..], 16) catch null;
}

test "keeps the newest messages" {
    var c: Chat = .init(std.testing.allocator, std.testing.io);
    defer c.deinit();
    var buf: [16]u8 = undefined;
    for (0..capacity + 5) |i| c.push(.{ .source = .twitch, .author = "a", .text = try std.fmt.bufPrint(&buf, "m{d}", .{i}) });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const last = try c.latest(arena.allocator(), 3);
    try std.testing.expectEqual(@as(usize, 3), last.len);
    try std.testing.expectEqualStrings("m302", last[0].text);
    try std.testing.expectEqualStrings("m304", last[2].text);
    try std.testing.expectEqual(@as(usize, capacity), (try c.latest(arena.allocator(), 1000)).len);
    c.setStatus(.youtube, .connected);
    try std.testing.expectEqual(Status.connected, c.statusOf(.youtube));
    try std.testing.expectEqual(@as(?u32, 0x1E90FF), parseColor("#1E90FF"));
    try std.testing.expectEqual(@as(?u32, null), parseColor("red"));
}
