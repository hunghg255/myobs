//! Twitch chat over IRC: the parser for its lines (IRCv3 tags) and a
//! reader thread that joins one channel, answers PINGs, reconnects, and
//! sends messages when signed in. Without a token it reads as an
//! anonymous `justinfan`. After midulive's `src/twitch/chat.rs`.
const std = @import("std");
const Io = std.Io;
const tls = std.crypto.tls;
const model = @import("model.zig");
const emotes = @import("emotes.zig");

// ---------- Parsing ----------

pub const Line = struct {
    tags: []const u8 = "",
    /// The nick of the prefix (`nick!user@host`).
    nick: []const u8 = "",
    command: []const u8 = "",
    /// The first middle parameter (the channel of a PRIVMSG).
    target: []const u8 = "",
    trailing: []const u8 = "",

    /// A tag's raw value (escapes not undone), or null.
    pub fn tag(l: Line, name: []const u8) ?[]const u8 {
        var it = std.mem.splitScalar(u8, l.tags, ';');
        while (it.next()) |kv| {
            const eq = std.mem.indexOfScalar(u8, kv, '=') orelse kv.len;
            if (std.mem.eql(u8, kv[0..eq], name)) return if (eq < kv.len) kv[eq + 1 ..] else "";
        }
        return null;
    }
};

pub fn parse(raw: []const u8) Line {
    var s = std.mem.trimEnd(u8, raw, "\r\n");
    var l: Line = .{};
    if (s.len > 0 and s[0] == '@') {
        const sp = std.mem.indexOfScalar(u8, s, ' ') orelse return l;
        l.tags = s[1..sp];
        s = std.mem.trimStart(u8, s[sp + 1 ..], " ");
    }
    if (s.len > 0 and s[0] == ':') {
        const sp = std.mem.indexOfScalar(u8, s, ' ') orelse return l;
        const prefix = s[1..sp];
        l.nick = prefix[0 .. std.mem.indexOfScalar(u8, prefix, '!') orelse prefix.len];
        s = std.mem.trimStart(u8, s[sp + 1 ..], " ");
    }
    if (std.mem.indexOf(u8, s, " :")) |i| {
        l.trailing = s[i + 2 ..];
        s = s[0..i];
    } else if (s.len > 0 and s[0] == ':') {
        l.trailing = s[1..];
        s = "";
    }
    var it = std.mem.tokenizeScalar(u8, s, ' ');
    l.command = it.next() orelse "";
    l.target = it.next() orelse "";
    return l;
}

/// Undoes IRCv3 tag escapes (`\s` space, `\:` semicolon) into `buf`.
pub fn unescape(buf: []u8, v: []const u8) []const u8 {
    var o: usize = 0;
    var i: usize = 0;
    while (i < v.len and o < buf.len) : (o += 1) {
        if (v[i] == '\\' and i + 1 < v.len) {
            buf[o] = switch (v[i + 1]) {
                's' => ' ',
                ':' => ';',
                'r' => '\r',
                'n' => '\n',
                else => v[i + 1],
            };
            i += 2;
        } else {
            buf[o] = v[i];
            i += 1;
        }
    }
    return buf[0..o];
}

/// A PRIVMSG as a chat message, its emotes and badges in `arena`; `/me`
/// actions lose their markers.
pub fn message(l: Line, name_buf: []u8, arena: std.mem.Allocator) ?model.Message {
    if (!std.mem.eql(u8, l.command, "PRIVMSG")) return null;
    var text = l.trailing;
    if (std.mem.startsWith(u8, text, "\x01ACTION ") and std.mem.endsWith(u8, text, "\x01")) text = text[8 .. text.len - 1];
    const shown = l.tag("display-name") orelse "";
    const author = if (shown.len > 0) unescape(name_buf, shown) else l.nick;
    // An action's emotes count from its text, without the markers.
    const em = emotes.twitchEmotes(arena, text, l.tag("emotes") orelse "") catch &.{};
    return .{
        .source = .twitch,
        .author = author,
        .text = text,
        .color = model.parseColor(l.tag("color") orelse ""),
        .emotes = em,
        .badges = emotes.twitchBadges(arena, l.tag("badges") orelse "") catch &.{},
        .id = l.tag("id") orelse "",
        .login = l.nick,
    };
}

/// A USERNOTICE (a sub, a raid, an announcement) as a notice in the chat:
/// Twitch's own wording (`system-msg`), then the user's message if any,
/// in `buf`.
pub fn usernotice(l: Line, buf: []u8) ?model.Message {
    if (!std.mem.eql(u8, l.command, "USERNOTICE")) return null;
    const sys = unescape(buf, l.tag("system-msg") orelse return null);
    var n = sys.len;
    const sep = " · ";
    if (l.trailing.len > 0 and n + sep.len + l.trailing.len <= buf.len) {
        @memcpy(buf[n..][0..sep.len], sep);
        @memcpy(buf[n + sep.len ..][0..l.trailing.len], l.trailing);
        n += sep.len + l.trailing.len;
    }
    return .{ .source = .twitch, .author = "", .text = buf[0..n] };
}

/// What a CLEARCHAT (a ban, a timeout, the chat cleared) or CLEARMSG
/// (one message) deletes; null for other lines.
pub fn deleted(l: Line) ?model.Deleted {
    if (std.mem.eql(u8, l.command, "CLEARCHAT"))
        return if (l.trailing.len > 0) .{ .login = std.mem.trim(u8, l.trailing, " \r\n") } else .all;
    if (std.mem.eql(u8, l.command, "CLEARMSG"))
        return .{ .id = l.tag("target-msg-id") orelse return null };
    return null;
}

// ---------- The connection ----------

pub const Config = struct {
    host: []const u8 = "irc.chat.twitch.tv",
    port: u16 = 6697,
    tls: bool = true,
    /// The channel's login, without `#`.
    channel: []const u8,
    /// Signed in: the user's login and token; else anonymous, read-only.
    nick: []const u8 = "",
    token: []const u8 = "",
};

const Conn = struct {
    stream: Io.net.Stream,
    sr: Io.net.Stream.Reader,
    sw: Io.net.Stream.Writer,
    tls_client: ?tls.Client = null,
    bundle: std.crypto.Certificate.Bundle = .empty,
    lock: Io.RwLock = .init,
    socket_read: [16 * 1024]u8 = undefined,
    socket_write: [4 * 1024]u8 = undefined,
    tls_read: [tls.Client.min_buffer_len]u8 = undefined,
    tls_write: [tls.Client.min_buffer_len]u8 = undefined,

    fn reader(c: *Conn) *Io.Reader {
        return if (c.tls_client) |*t| &t.reader else &c.sr.interface;
    }

    fn writer(c: *Conn) *Io.Writer {
        return if (c.tls_client) |*t| &t.writer else &c.sw.interface;
    }
};

pub const Irc = struct {
    gpa: std.mem.Allocator,
    io: Io,
    chat: *model.Chat,
    /// Where subs, gifts, raids and cheers go; null: not alerted.
    alerts: ?*@import("alerts.zig").Queue = null,
    arena: std.heap.ArenaAllocator,
    cfg: Config,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    /// Guards `conn` and every write to it.
    mutex: Io.Mutex = .init,
    conn: ?*Conn = null,

    pub fn start(gpa: std.mem.Allocator, io: Io, chat: *model.Chat, alerts_q: ?*@import("alerts.zig").Queue, cfg: Config) !*Irc {
        const i = try gpa.create(Irc);
        errdefer gpa.destroy(i);
        i.* = .{ .gpa = gpa, .io = io, .chat = chat, .alerts = alerts_q, .arena = .init(gpa), .cfg = undefined };
        errdefer i.arena.deinit();
        const a = i.arena.allocator();
        const chan = try std.ascii.allocLowerString(a, std.mem.trimStart(u8, cfg.channel, "#"));
        i.cfg = .{ .host = try a.dupe(u8, cfg.host), .port = cfg.port, .tls = cfg.tls, .channel = chan, .nick = try std.ascii.allocLowerString(a, cfg.nick), .token = try a.dupe(u8, cfg.token) };
        chat.setStatus(.twitch, .connecting);
        i.thread = try std.Thread.spawn(.{}, run, .{i});
        return i;
    }

    pub fn stop(i: *Irc) void {
        i.stopping.store(true, .release);
        i.mutex.lockUncancelable(i.io);
        if (i.conn) |c| c.stream.shutdown(i.io, .both) catch {};
        i.mutex.unlock(i.io);
        i.thread.join();
        i.chat.setStatus(.twitch, .off);
        i.arena.deinit();
        i.gpa.destroy(i);
    }

    pub fn canSend(i: *Irc) bool {
        return i.cfg.token.len > 0;
    }

    /// Sends `text` to the channel, and shows it (Twitch does not echo it).
    pub fn send(i: *Irc, text: []const u8) !void {
        if (!i.canSend()) return error.NotSignedIn;
        const clean = std.mem.trim(u8, text, " \r\n");
        if (clean.len == 0) return;
        {
            i.mutex.lockUncancelable(i.io);
            defer i.mutex.unlock(i.io);
            const c = i.conn orelse return error.NotConnected;
            for (clean) |ch| if (ch == '\r' or ch == '\n') return error.BadText;
            try c.writer().print("PRIVMSG #{s} :{s}\r\n", .{ i.cfg.channel, clean });
            try c.writer().flush();
            if (c.tls_client != null) try c.sw.interface.flush();
        }
        // An action shows as its text, as others see it.
        const shown = if (std.mem.startsWith(u8, clean, "/me ")) clean[4..] else clean;
        i.chat.push(.{ .source = .twitch, .author = i.cfg.nick, .text = shown, .own = true, .login = i.cfg.nick });
    }

    fn run(i: *Irc) void {
        var backoff: u32 = 1;
        while (!i.stopping.load(.acquire)) {
            i.session() catch |e| switch (e) {
                error.LoginFailed => {
                    i.chat.setStatus(.twitch, .failed);
                    i.chat.notice(.twitch, "Twitch refused the chat login");
                    return;
                },
                else => {},
            };
            if (i.stopping.load(.acquire)) break;
            i.chat.setStatus(.twitch, .connecting);
            // Waits, in steps so that `stop` is not held up.
            var waited: u32 = 0;
            while (waited < backoff * 4 and !i.stopping.load(.acquire)) : (waited += 1)
                Io.sleep(i.io, .fromMilliseconds(250), .awake) catch {};
            backoff = @min(backoff * 2, 30);
        }
    }

    fn session(i: *Irc) !void {
        const host = try Io.net.HostName.init(i.cfg.host);
        const stream = try host.connect(i.io, i.cfg.port, .{ .mode = .stream });
        const c = try i.gpa.create(Conn);
        c.* = .{ .stream = stream, .sr = undefined, .sw = undefined };
        c.sr = stream.reader(i.io, &c.socket_read);
        c.sw = stream.writer(i.io, &c.socket_write);
        defer {
            i.mutex.lockUncancelable(i.io);
            i.conn = null;
            i.mutex.unlock(i.io);
            stream.close(i.io);
            c.bundle.deinit(i.gpa);
            i.gpa.destroy(c);
        }
        if (i.cfg.tls) {
            const now = Io.Clock.real.now(i.io);
            try c.bundle.rescan(i.gpa, i.io, now);
            var entropy: [tls.Client.Options.entropy_len]u8 = undefined;
            i.io.random(&entropy);
            c.tls_client = try tls.Client.init(&c.sr.interface, &c.sw.interface, .{
                .host = .{ .explicit = i.cfg.host },
                .ca = .{ .bundle = .{ .gpa = i.gpa, .io = i.io, .lock = &c.lock, .bundle = &c.bundle } },
                .read_buffer = &c.tls_read,
                .write_buffer = &c.tls_write,
                .entropy = &entropy,
                .realtime_now = now,
            });
        }
        {
            i.mutex.lockUncancelable(i.io);
            defer i.mutex.unlock(i.io);
            if (i.stopping.load(.acquire)) return;
            i.conn = c;
            const w = c.writer();
            try w.writeAll("CAP REQ :twitch.tv/tags twitch.tv/commands\r\n");
            if (i.cfg.token.len > 0) {
                try w.print("PASS oauth:{s}\r\nNICK {s}\r\n", .{ i.cfg.token, i.cfg.nick });
            } else {
                var seed: [2]u8 = undefined;
                i.io.random(&seed);
                try w.print("NICK justinfan{d}\r\n", .{10000 + std.mem.readInt(u16, &seed, .little) % 50000});
            }
            try w.print("JOIN #{s}\r\n", .{i.cfg.channel});
            try i.flush(c);
        }
        var name_buf: [128]u8 = undefined;
        var notice_buf: [1024]u8 = undefined;
        var line_arena: std.heap.ArenaAllocator = .init(i.gpa);
        defer line_arena.deinit();
        while (!i.stopping.load(.acquire)) {
            _ = line_arena.reset(.retain_capacity);
            const raw = c.reader().takeDelimiterInclusive('\n') catch |e| switch (e) {
                error.StreamTooLong => {
                    _ = c.reader().discardDelimiterInclusive('\n') catch return;
                    continue;
                },
                else => return,
            };
            const l = parse(raw);
            if (std.mem.eql(u8, l.command, "PING")) {
                i.mutex.lockUncancelable(i.io);
                defer i.mutex.unlock(i.io);
                try c.writer().print("PONG :{s}\r\n", .{l.trailing});
                try i.flush(c);
            } else if (std.mem.eql(u8, l.command, "JOIN") or std.mem.eql(u8, l.command, "ROOMSTATE")) {
                if (i.chat.statusOf(.twitch) != .connected) {
                    i.chat.setStatus(.twitch, .connected);
                    var buf: [96]u8 = undefined;
                    i.chat.notice(.twitch, std.fmt.bufPrint(&buf, "Joined #{s}", .{i.cfg.channel}) catch "Joined");
                }
            } else if (std.mem.eql(u8, l.command, "NOTICE") and std.mem.indexOf(u8, l.trailing, "authentication failed") != null) {
                return error.LoginFailed;
            } else if (std.mem.eql(u8, l.command, "RECONNECT")) {
                return;
            } else if (deleted(l)) |d| {
                i.chat.markDeleted(.twitch, d);
            } else {
                if (@import("alerts.zig").fromLine(l)) |a| if (i.alerts) |q| q.push(a);
                if (message(l, &name_buf, line_arena.allocator())) |m| {
                    i.chat.push(m);
                } else if (usernotice(l, &notice_buf)) |m| i.chat.push(m);
            }
        }
    }

    fn flush(i: *Irc, c: *Conn) !void {
        _ = i;
        try c.writer().flush();
        if (c.tls_client != null) try c.sw.interface.flush();
    }
};

test "parses tagged lines" {
    const l = parse("@badge-info=;color=#1E90FF;display-name=Ada\\sL;mod=0 :ada!ada@ada.tmi.twitch.tv PRIVMSG #chan :hello there :)\r\n");
    try std.testing.expectEqualStrings("PRIVMSG", l.command);
    try std.testing.expectEqualStrings("#chan", l.target);
    try std.testing.expectEqualStrings("ada", l.nick);
    try std.testing.expectEqualStrings("hello there :)", l.trailing);
    try std.testing.expectEqualStrings("#1E90FF", l.tag("color").?);
    try std.testing.expectEqualStrings("", l.tag("badge-info").?);
    try std.testing.expect(l.tag("missing") == null);
    var buf: [64]u8 = undefined;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = message(l, &buf, a).?;
    try std.testing.expectEqualStrings("Ada L", m.author);
    try std.testing.expectEqual(@as(?u32, 0x1E90FF), m.color);
    const p = parse("PING :tmi.twitch.tv");
    try std.testing.expectEqualStrings("PING", p.command);
    try std.testing.expectEqualStrings("tmi.twitch.tv", p.trailing);
    const act = message(parse("@emotes=25:6-10;badges=vip/1 :bob!b@b PRIVMSG #c :\x01ACTION waves Kappa\x01"), &buf, a).?;
    try std.testing.expectEqualStrings("waves Kappa", act.text);
    try std.testing.expectEqualStrings("Kappa", act.text[act.emotes[0].start..act.emotes[0].end]);
    try std.testing.expectEqual(model.BadgeKind.vip, act.badges[0].kind);
    try std.testing.expectEqualStrings("bob", act.author);
    try std.testing.expect(message(parse(":tmi.twitch.tv 001 justinfan1 :Welcome"), &buf, a) == null);
}

test "reads and sends through a fake server" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const Peer = struct {
        fn run(s: *Io.net.Server, pio: Io, got: *[256]u8, got_len: *usize) !void {
            const conn = try s.accept(pio);
            defer conn.close(pio);
            var rb: [4096]u8 = undefined;
            var wb: [4096]u8 = undefined;
            var r = conn.reader(pio, &rb);
            var w = conn.writer(pio, &wb);
            // CAP, PASS, NICK, JOIN.
            for (0..4) |_| _ = try r.interface.takeDelimiterInclusive('\n');
            try w.interface.writeAll(":ada!ada@ada JOIN #ada\r\nPING :tmi\r\n@color=#FF0000;display-name=Bob :bob!bob@bob PRIVMSG #ada :hi Ada\r\n@display-name=Dee;msg-id=raid;msg-param-displayName=Dee;msg-param-viewerCount=42;system-msg=42\\sraiders\\sfrom\\sDee :tmi.twitch.tv USERNOTICE #ada\r\n");
            try w.interface.flush();
            var n: usize = 0;
            for (0..2) |_| {
                const l = try r.interface.takeDelimiterInclusive('\n');
                @memcpy(got[n..][0..l.len], l);
                n += l.len;
            }
            got_len.* = n;
            while (true) {
                r.interface.fill(1) catch break;
                r.interface.tossBuffered();
            }
        }
    };
    var got: [256]u8 = undefined;
    var got_len: usize = 0;
    var peer = try io.concurrent(Peer.run, .{ &server, io, &got, &got_len });
    var chat: model.Chat = .init(gpa, io);
    defer chat.deinit();
    var alerts_q: @import("alerts.zig").Queue = .init(io);
    const irc = try Irc.start(gpa, io, &chat, &alerts_q, .{ .host = "127.0.0.1", .port = server.socket.address.getPort(), .tls = false, .channel = "#Ada", .nick = "Ada", .token = "tok" });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var tries: usize = 0;
    while (tries < 400) : (tries += 1) {
        if ((try chat.latest(arena.allocator(), 10)).len >= 3) break;
        try Io.sleep(io, .fromMilliseconds(10), .awake);
    }
    try std.testing.expectEqual(model.Status.connected, chat.statusOf(.twitch));
    try irc.send("hello chat");
    const msgs = try chat.latest(arena.allocator(), 10);
    try std.testing.expectEqualStrings("Bob", msgs[1].author);
    try std.testing.expectEqualStrings("hi Ada", msgs[1].text);
    // The raid: a notice in Twitch's words, and an alert.
    try std.testing.expectEqualStrings("42 raiders from Dee", msgs[2].text);
    try std.testing.expectEqualStrings("", msgs[2].author);
    try std.testing.expect(msgs[3].own);
    const shown = alerts_q.current(0).?;
    try std.testing.expectEqual(@import("alerts.zig").Kind.raid, shown.alert.kind);
    try std.testing.expectEqual(@as(u32, 42), shown.alert.n);
    tries = 0;
    while (tries < 400 and @atomicLoad(usize, &got_len, .acquire) == 0) : (tries += 1) try Io.sleep(io, .fromMilliseconds(10), .awake);
    irc.stop();
    try peer.await(io);
    try std.testing.expectEqualStrings("PONG :tmi\r\nPRIVMSG #ada :hello chat\r\n", got[0..got_len]);
}

test "bans, timeouts and deleted messages mark the chat" {
    const gpa = std.testing.allocator;
    var chat: model.Chat = .init(gpa, std.testing.io);
    defer chat.deinit();
    var buf: [64]u8 = undefined;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const lines = [_][]const u8{
        "@id=m1;display-name=Troll :troll!troll@troll PRIVMSG #ada :spam",
        "@id=m2 :bob!bob@bob PRIVMSG #ada :hi",
        "@id=m3 :bob!bob@bob PRIVMSG #ada :again",
    };
    for (lines) |raw| chat.push(message(parse(raw), &buf, arena.allocator()).?);
    try std.testing.expectEqualDeep(model.Deleted{ .login = "troll" }, deleted(parse("@room-id=1;ban-duration=60 :tmi.twitch.tv CLEARCHAT #ada :troll\r\n")).?);
    try std.testing.expectEqualDeep(model.Deleted.all, deleted(parse(":tmi.twitch.tv CLEARCHAT #ada")).?);
    try std.testing.expect(deleted(parse(lines[0])) == null);

    chat.markDeleted(.twitch, deleted(parse("@room-id=1 :tmi.twitch.tv CLEARCHAT #ada :TROLL")).?);
    chat.markDeleted(.twitch, deleted(parse("@login=bob;target-msg-id=m3 :tmi.twitch.tv CLEARMSG #ada :again")).?);
    const got = try chat.latest(arena.allocator(), 10);
    try std.testing.expectEqualStrings("m1", got[0].id);
    try std.testing.expectEqualStrings("troll", got[0].login);
    try std.testing.expectEqualDeep([_]bool{ true, false, true }, [_]bool{ got[0].deleted, got[1].deleted, got[2].deleted });
}
