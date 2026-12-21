//! The unified chat: Twitch's and YouTube's messages in one list, filled
//! by the readers' threads and read by the UI. The newest `capacity`
//! messages are kept. After midulive's `src/ui/chat.rs` model.
const std = @import("std");
const Io = std.Io;

pub const Source = enum { twitch, youtube, system };

pub const Status = enum(u8) { off, connecting, connected, failed };

/// An emote or emoji drawn in place of bytes [start, end) of the text.
pub const Emote = struct {
    start: u32,
    end: u32,
    url: []const u8,
};

pub const BadgeKind = enum { broadcaster, moderator, vip, subscriber, verified, partner, staff, member, other };

/// A badge before the author's name: its kind, for the fallback glyph,
/// and Twitch's `set/version`, to find its picture.
pub const Badge = struct {
    kind: BadgeKind,
    id: []const u8 = "",
};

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
    /// Sorted, not overlapping.
    emotes: []const Emote = &.{},
    badges: []const Badge = &.{},
    /// The platform's id for the message (Twitch's `id` tag), to delete it.
    id: []const u8 = "",
    /// The author's login, which moderation commands take.
    login: []const u8 = "",
    /// Deleted by a moderator: shown as such.
    deleted: bool = false,
    /// A notice that something failed: drawn in the danger color.
    alert: bool = false,
};

/// Which messages a moderator's action deletes.
pub const Deleted = union(enum) {
    /// The chat was cleared.
    all,
    /// A user's messages (ban, timeout).
    login: []const u8,
    /// One message.
    id: []const u8,
};

pub const capacity = 300;

pub const Chat = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    ring: [capacity]Owned = undefined,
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
        for (0..c.len) |i| c.gpa.free(c.ring[(c.head + i) % capacity].block);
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
            c.gpa.free(c.ring[c.head].block);
            c.ring[c.head] = owned;
            c.head = (c.head + 1) % capacity;
        } else {
            c.ring[(c.head + c.len) % capacity] = owned;
            c.len += 1;
        }
        _ = c.version.fetchAdd(1, .release);
    }

    /// Marks `source`'s messages that `which` names as deleted.
    pub fn markDeleted(c: *Chat, source: Source, which: Deleted) void {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        for (0..c.len) |i| {
            const m = &c.ring[(c.head + i) % capacity].msg;
            if (m.source != source or m.author.len == 0) continue;
            m.deleted = m.deleted or switch (which) {
                .all => true,
                .login => |l| std.ascii.eqlIgnoreCase(m.login, l),
                .id => |id| std.mem.eql(u8, m.id, id),
            };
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
        for (out, 0..) |*m, i| m.* = (try dupe(arena, c.ring[(c.head + c.len - n + i) % capacity].msg)).msg;
        return out;
    }
};

const Owned = struct {
    msg: Message,
    block: []align(@alignOf(Emote)) u8,
};

/// Copies `m` into one allocation: its emotes and badges, then its bytes.
fn dupe(a: std.mem.Allocator, m: Message) !Owned {
    const e_bytes = m.emotes.len * @sizeOf(Emote);
    const b_at = std.mem.alignForward(usize, e_bytes, @alignOf(Badge));
    var at = b_at + m.badges.len * @sizeOf(Badge);
    var len = at + m.author.len + m.text.len + m.amount.len + m.id.len + m.login.len;
    for (m.emotes) |e| len += e.url.len;
    for (m.badges) |b| len += b.id.len;
    const buf = try a.alignedAlloc(u8, .fromByteUnits(@alignOf(Emote)), len);
    const emotes: []Emote = @alignCast(std.mem.bytesAsSlice(Emote, buf[0..e_bytes]));
    const badges: []Badge = @alignCast(std.mem.bytesAsSlice(Badge, buf[b_at..at]));
    var o = m;
    o.author = put(buf, &at, m.author);
    o.text = put(buf, &at, m.text);
    o.amount = put(buf, &at, m.amount);
    o.id = put(buf, &at, m.id);
    o.login = put(buf, &at, m.login);
    for (m.emotes, emotes) |e, *d| d.* = .{ .start = e.start, .end = e.end, .url = put(buf, &at, e.url) };
    for (m.badges, badges) |b, *d| d.* = .{ .kind = b.kind, .id = put(buf, &at, b.id) };
    o.emotes = emotes;
    o.badges = badges;
    return .{ .msg = o, .block = buf };
}

fn put(b: []u8, pos: *usize, s: []const u8) []const u8 {
    const out = b[pos.*..][0..s.len];
    @memcpy(out, s);
    pos.* += s.len;
    return out;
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
    for (0..capacity + 5) |i| c.push(.{ .source = .twitch, .author = "a", .text = try std.fmt.bufPrint(&buf, "m{d}", .{i}), .emotes = &.{.{ .start = 0, .end = 1, .url = "u" }}, .badges = &.{.{ .kind = .vip, .id = "vip/1" }} });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const last = try c.latest(arena.allocator(), 3);
    try std.testing.expectEqual(@as(usize, 3), last.len);
    try std.testing.expectEqualStrings("m302", last[0].text);
    try std.testing.expectEqualStrings("m304", last[2].text);
    try std.testing.expectEqualStrings("u", last[2].emotes[0].url);
    try std.testing.expectEqualStrings("vip/1", last[2].badges[0].id);
    try std.testing.expectEqual(@as(usize, capacity), (try c.latest(arena.allocator(), 1000)).len);
    c.setStatus(.youtube, .connected);
    try std.testing.expectEqual(Status.connected, c.statusOf(.youtube));
    try std.testing.expectEqual(@as(?u32, 0x1E90FF), parseColor("#1E90FF"));
    try std.testing.expectEqual(@as(?u32, null), parseColor("red"));
}
