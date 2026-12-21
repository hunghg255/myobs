//! Twitch's alerts: subscriptions, gifted subs, raids and cheers, read
//! from the chat's USERNOTICE lines and bits tags, queued and shown one
//! at a time by "Alerts" sources, each for `show_ms`. Follows are not in
//! the chat (they need EventSub), so they are not alerted. After
//! midulive's Twitch alerts.
const std = @import("std");
const Io = std.Io;
const irc = @import("irc.zig");

pub const Kind = enum { sub, resub, gift, gift_bomb, raid, cheer };

/// How long an alert shows, fades included.
pub const show_ms = 6000;
/// The fade in and the fade out.
pub const fade_ms = 400;
pub const capacity = 32;

pub const Alert = struct {
    kind: Kind = .sub,
    /// Months (resub), subs (gift bomb), viewers (raid), bits (cheer).
    n: u32 = 0,
    user_buf: [64]u8 = undefined,
    user_len: u8 = 0,
    /// The gift's recipient.
    to_buf: [64]u8 = undefined,
    to_len: u8 = 0,
    message_buf: [300]u8 = undefined,
    message_len: u16 = 0,

    pub fn user(a: *const Alert) []const u8 {
        return a.user_buf[0..a.user_len];
    }
    pub fn to(a: *const Alert) []const u8 {
        return a.to_buf[0..a.to_len];
    }
    pub fn message(a: *const Alert) []const u8 {
        return a.message_buf[0..a.message_len];
    }

    pub fn init(kind: Kind, who: []const u8, n: u32, recipient: []const u8, msg: []const u8) Alert {
        var a: Alert = .{ .kind = kind, .n = n };
        a.user_len = @intCast(copy(&a.user_buf, who));
        a.to_len = @intCast(copy(&a.to_buf, recipient));
        a.message_len = @intCast(copy(&a.message_buf, msg));
        return a;
    }

    fn copy(dst: []u8, src: []const u8) usize {
        // Cut on a character boundary.
        var n: usize = @min(src.len, dst.len);
        while (n < src.len and n > 0 and src[n] & 0xC0 == 0x80) n -= 1;
        @memcpy(dst[0..n], src[0..n]);
        return n;
    }
};

fn num(l: irc.Line, tag: []const u8) u32 {
    return std.fmt.parseInt(u32, l.tag(tag) orelse "", 10) catch 0;
}

/// The alert a chat line carries, if any.
pub fn fromLine(l: irc.Line) ?Alert {
    var name_buf: [64]u8 = undefined;
    const shown = l.tag("display-name") orelse "";
    const who = if (shown.len > 0) irc.unescape(&name_buf, shown) else l.tag("login") orelse l.nick;
    if (std.mem.eql(u8, l.command, "PRIVMSG")) {
        const bits = num(l, "bits");
        if (bits == 0) return null;
        return .init(.cheer, who, bits, "", l.trailing);
    }
    if (!std.mem.eql(u8, l.command, "USERNOTICE")) return null;
    const id = l.tag("msg-id") orelse return null;
    if (std.mem.eql(u8, id, "sub")) return .init(.sub, who, 1, "", l.trailing);
    if (std.mem.eql(u8, id, "resub")) return .init(.resub, who, num(l, "msg-param-cumulative-months"), "", l.trailing);
    if (std.mem.eql(u8, id, "subgift")) {
        // The gifts of a gift bomb come after it, one by one: it shows once.
        if (l.tag("msg-param-community-gift-id") != null) return null;
        var to_buf: [64]u8 = undefined;
        const to = irc.unescape(&to_buf, l.tag("msg-param-recipient-display-name") orelse "");
        return .init(.gift, who, 1, to, "");
    }
    if (std.mem.eql(u8, id, "submysterygift")) return .init(.gift_bomb, who, num(l, "msg-param-mass-gift-count"), "", "");
    if (std.mem.eql(u8, id, "raid")) {
        var raider_buf: [64]u8 = undefined;
        const raider = irc.unescape(&raider_buf, l.tag("msg-param-displayName") orelse who);
        return .init(.raid, raider, num(l, "msg-param-viewerCount"), "", "");
    }
    return null;
}

/// A made-up alert of each kind in turn, to try a source.
pub fn sample(i: u8) Alert {
    const kinds = std.enums.values(Kind);
    return switch (kinds[i % kinds.len]) {
        .sub => .init(.sub, "Ada", 1, "", "Hello from the test alert!"),
        .resub => .init(.resub, "Ada", 12, "", "A year already!"),
        .gift => .init(.gift, "Bo", 1, "Cy", ""),
        .gift_bomb => .init(.gift_bomb, "Bo", 5, "", ""),
        .raid => .init(.raid, "Dee", 42, "", ""),
        .cheer => .init(.cheer, "Eve", 100, "", "Cheer100 great stream"),
    };
}

/// An alert on screen: how far into its `show_ms` it is.
pub const Shown = struct {
    alert: Alert,
    /// Bumped by each alert, to tell two alike apart.
    seq: u32,
    elapsed_ms: u32,

    /// 0 to 1: fading in, shown, fading out.
    pub fn opacity(s: Shown) f32 {
        const e: f32 = @floatFromInt(s.elapsed_ms);
        const left: f32 = @floatFromInt(show_ms -| s.elapsed_ms);
        return std.math.clamp(@min(e, left) / fade_ms, 0, 1);
    }
};

/// The alerts waiting, the first one on screen. Filled by the chat's
/// thread, read by the preview and by the stream's sources.
pub const Queue = struct {
    io: Io,
    mutex: Io.Mutex = .init,
    ring: [capacity]Alert = undefined,
    head: usize = 0,
    len: usize = 0,
    seq: u32 = 0,
    /// When the first one began showing (ms of the monotonic clock).
    started_ms: ?i64 = null,
    /// Bumped by each push.
    version: std.atomic.Value(u32) = .init(0),

    pub fn init(io: Io) Queue {
        return .{ .io = io };
    }

    /// Queues `a`; when full, the newest waiting one is replaced.
    pub fn push(q: *Queue, a: Alert) void {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        if (q.len == capacity) {
            q.ring[(q.head + q.len - 1) % capacity] = a;
        } else {
            q.ring[(q.head + q.len) % capacity] = a;
            q.len += 1;
        }
        _ = q.version.fetchAdd(1, .release);
    }

    pub fn nowMs(q: *const Queue) i64 {
        return Io.Clock.awake.now(q.io).toMilliseconds();
    }

    /// The alert on screen at `now_ms`, if any: those whose time ran out
    /// leave, the next starts.
    pub fn current(q: *Queue, now_ms: i64) ?Shown {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        while (q.len > 0) {
            const start = q.started_ms orelse blk: {
                q.started_ms = now_ms;
                q.seq +%= 1;
                break :blk now_ms;
            };
            const e = now_ms - start;
            if (e < show_ms) return .{ .alert = q.ring[q.head], .seq = q.seq, .elapsed_ms = @intCast(@max(e, 0)) };
            q.head = (q.head + 1) % capacity;
            q.len -= 1;
            q.seq +%= 1;
            // The next starts where this one ended, unless the queue sat
            // unread (no source shown): then now.
            q.started_ms = if (e < 2 * show_ms) start + show_ms else null;
        }
        q.started_ms = null;
        return null;
    }

    pub fn pending(q: *Queue) usize {
        q.mutex.lockUncancelable(q.io);
        defer q.mutex.unlock(q.io);
        return q.len;
    }
};

const testing = std.testing;

test "USERNOTICE lines and cheers become alerts" {
    const sub = fromLine(irc.parse("@display-name=Ada;login=ada;msg-id=resub;msg-param-cumulative-months=7 :tmi.twitch.tv USERNOTICE #chan :love it")).?;
    try testing.expectEqual(Kind.resub, sub.kind);
    try testing.expectEqualStrings("Ada", sub.user());
    try testing.expectEqual(@as(u32, 7), sub.n);
    try testing.expectEqualStrings("love it", sub.message());

    const gift = fromLine(irc.parse("@display-name=Bo;msg-id=subgift;msg-param-recipient-display-name=Cy\\sZ :tmi.twitch.tv USERNOTICE #chan")).?;
    try testing.expectEqual(Kind.gift, gift.kind);
    try testing.expectEqualStrings("Cy Z", gift.to());
    // One of a bomb's gifts: no alert of its own.
    try testing.expect(fromLine(irc.parse("@display-name=Bo;msg-id=subgift;msg-param-community-gift-id=123 :tmi.twitch.tv USERNOTICE #chan")) == null);
    const bomb = fromLine(irc.parse("@display-name=Bo;msg-id=submysterygift;msg-param-mass-gift-count=5 :tmi.twitch.tv USERNOTICE #chan")).?;
    try testing.expectEqual(@as(u32, 5), bomb.n);

    const raid = fromLine(irc.parse("@display-name=x;msg-id=raid;msg-param-displayName=Dee;msg-param-viewerCount=42 :tmi.twitch.tv USERNOTICE #chan")).?;
    try testing.expectEqual(Kind.raid, raid.kind);
    try testing.expectEqualStrings("Dee", raid.user());
    try testing.expectEqual(@as(u32, 42), raid.n);

    const cheer = fromLine(irc.parse("@bits=100;display-name=Eve :eve!eve@eve.tmi.twitch.tv PRIVMSG #chan :Cheer100 hi")).?;
    try testing.expectEqual(Kind.cheer, cheer.kind);
    try testing.expectEqual(@as(u32, 100), cheer.n);
    // A plain message, other notices: none.
    try testing.expect(fromLine(irc.parse(":eve!eve@eve.tmi.twitch.tv PRIVMSG #chan :hi")) == null);
    try testing.expect(fromLine(irc.parse("@msg-id=announcement :tmi.twitch.tv USERNOTICE #chan :hey")) == null);
}

test "the queue shows each alert for its time, in order" {
    var q: Queue = .init(testing.io);
    try testing.expect(q.current(0) == null);
    q.push(.init(.sub, "a", 1, "", ""));
    q.push(.init(.raid, "b", 3, "", ""));
    const first = q.current(1000).?;
    try testing.expectEqualStrings("a", first.alert.user());
    try testing.expectEqual(@as(f32, 0), first.opacity());
    try testing.expectEqual(@as(f32, 1), q.current(1000 + show_ms / 2).?.opacity());
    // The second starts as the first ends.
    const second = q.current(1000 + show_ms + 100).?;
    try testing.expectEqualStrings("b", second.alert.user());
    try testing.expectEqual(@as(u32, 100), second.elapsed_ms);
    try testing.expect(second.seq != first.seq);
    try testing.expect(q.current(1000 + 2 * show_ms + 1) == null);
    try testing.expectEqual(@as(usize, 0), q.pending());
    // Long names are cut on a character boundary.
    var e_buf: [80]u8 = undefined;
    for (0..40) |i| @memcpy(e_buf[i * 2 ..][0..2], "é");
    const long = Alert.init(.sub, &e_buf, 1, "", "");
    try testing.expectEqual(@as(usize, 64), long.user().len);
    try testing.expect(std.unicode.utf8ValidateSlice(long.user()));
}
