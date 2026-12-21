//! The chat's slash commands (`/ban`, `/slow`, ...). Twitch took them out
//! of IRC in 2023: all but `/me` run through Helix (`twitch_mod.zig`) as
//! the signed-in user. Parsing is pure: names and arguments are slices of
//! the typed text. After midulive's `src/twitch/commands.rs`.
const std = @import("std");

pub const Name = enum {
    me,
    announce,
    ban,
    unban,
    timeout,
    untimeout,
    clear,
    slow,
    slowoff,
    followers,
    followersoff,
    subscribers,
    subscribersoff,
    emoteonly,
    emoteonlyoff,
    uniquechat,
    uniquechatoff,
    shoutout,
    raid,
    unraid,
    mod,
    unmod,
    vip,
    unvip,
    marker,
    commercial,
};

/// A command's arguments, as its usage shows them (in every language: the
/// syntax is what is typed).
pub fn args(n: Name) []const u8 {
    return switch (n) {
        .me, .announce => "<message>",
        .ban => "<user> [reason]",
        .unban, .untimeout, .mod, .unmod, .vip, .unvip => "<user>",
        .timeout => "<user> [seconds] [reason]",
        .slow => "[seconds]",
        .followers => "[minutes]",
        .shoutout, .raid => "<channel>",
        .marker => "[description]",
        .commercial => "[30-180]",
        else => "",
    };
}

/// The commands that start with what follows `/`, while no argument is
/// typed, in the table's order, into `out`.
pub fn suggestions(text: []const u8, out: []Name) []Name {
    if (text.len == 0 or text[0] != '/') return out[0..0];
    const typed = text[1..];
    if (std.mem.indexOfAny(u8, typed, " \t") != null) return out[0..0];
    var n: usize = 0;
    for (std.enums.values(Name)) |name| {
        if (n == out.len) break;
        if (startsWithIgnoreCase(@tagName(name), typed)) {
            out[n] = name;
            n += 1;
        }
    }
    return out[0..n];
}

fn startsWithIgnoreCase(s: []const u8, prefix: []const u8) bool {
    return prefix.len <= s.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}

pub const Command = union(enum) {
    me: []const u8,
    announce: []const u8,
    ban: struct { user: []const u8, reason: []const u8 },
    /// `/unban` and `/untimeout`: Twitch lifts both the same way.
    unban: []const u8,
    timeout: struct { user: []const u8, seconds: u32, reason: []const u8 },
    clear,
    /// Null turns the mode off.
    slow: ?u32,
    followers: ?u32,
    subscribers: bool,
    emote_only: bool,
    unique_chat: bool,
    shoutout: []const u8,
    raid: []const u8,
    unraid,
    mod: Grant,
    vip: Grant,
    marker: []const u8,
    commercial: u32,
    /// One message deleted, from its menu (no slash command).
    delete: []const u8,
};

/// Gives (`on`) or takes a role.
pub const Grant = struct { user: []const u8, on: bool };

/// What a number counts, for its error.
pub const Unit = enum { seconds, minutes, duration };

pub const Parsed = union(enum) {
    /// Not a command: sent as a message.
    text,
    command: Command,
    /// Missing an argument: the command, whose usage to show.
    usage: Name,
    /// A number out of its range.
    range: struct { unit: Unit, lo: u32, hi: u32 },
    unknown: []const u8,
};

pub fn parse(text: []const u8) Parsed {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0 or trimmed[0] != '/') return .text;
    const rest = trimmed[1..];
    const name_end = std.mem.indexOfAny(u8, rest, " \t") orelse rest.len;
    const typed = rest[0..name_end];
    const argv = std.mem.trim(u8, rest[name_end..], " \t");
    var lower: [16]u8 = undefined;
    if (typed.len > lower.len) return .{ .unknown = typed };
    const name = std.meta.stringToEnum(Name, std.ascii.lowerString(&lower, typed)) orelse return .{ .unknown = typed };
    var words = std.mem.tokenizeAny(u8, argv, " \t");
    const first = words.next();
    const second = words.next();
    const cmd: Command = switch (name) {
        .me => if (argv.len > 0) .{ .me = argv } else return .{ .usage = name },
        .announce => if (argv.len > 0) .{ .announce = argv } else return .{ .usage = name },
        .ban => .{ .ban = .{ .user = user(first) orelse return .{ .usage = name }, .reason = after(argv, 1) } },
        .unban, .untimeout => .{ .unban = user(first) orelse return .{ .usage = name } },
        .timeout => blk: {
            const u = user(first) orelse return .{ .usage = name };
            const is_number = if (second) |s| std.fmt.parseInt(u32, s, 10) != error.InvalidCharacter else false;
            if (!is_number) break :blk .{ .timeout = .{ .user = u, .seconds = 600, .reason = after(argv, 1) } };
            const secs = number(second, 600, 1, 1_209_600) orelse return range(.seconds, 1, 1_209_600);
            break :blk .{ .timeout = .{ .user = u, .seconds = secs, .reason = after(argv, 2) } };
        },
        .clear => .clear,
        .slow => .{ .slow = number(first, 30, 3, 120) orelse return range(.seconds, 3, 120) },
        .slowoff => .{ .slow = null },
        .followers => .{ .followers = number(first, 0, 0, 129_600) orelse return range(.minutes, 0, 129_600) },
        .followersoff => .{ .followers = null },
        .subscribers, .subscribersoff => .{ .subscribers = name == .subscribers },
        .emoteonly, .emoteonlyoff => .{ .emote_only = name == .emoteonly },
        .uniquechat, .uniquechatoff => .{ .unique_chat = name == .uniquechat },
        .shoutout => .{ .shoutout = user(first) orelse return .{ .usage = name } },
        .raid => .{ .raid = user(first) orelse return .{ .usage = name } },
        .unraid => .unraid,
        .mod, .unmod => .{ .mod = .{ .user = user(first) orelse return .{ .usage = name }, .on = name == .mod } },
        .vip, .unvip => .{ .vip = .{ .user = user(first) orelse return .{ .usage = name }, .on = name == .vip } },
        .marker => .{ .marker = argv[0..@min(argv.len, 140)] },
        .commercial => .{ .commercial = number(first, 30, 30, 180) orelse return range(.duration, 30, 180) },
    };
    return .{ .command = cmd };
}

fn range(unit: Unit, lo: u32, hi: u32) Parsed {
    return .{ .range = .{ .unit = unit, .lo = lo, .hi = hi } };
}

/// A login without its `@`, or null.
fn user(word: ?[]const u8) ?[]const u8 {
    const w = std.mem.trimStart(u8, word orelse return null, "@");
    return if (w.len > 0) w else null;
}

/// `default` when absent; null when not a number in [lo, hi].
fn number(word: ?[]const u8, default: u32, lo: u32, hi: u32) ?u32 {
    const w = word orelse return default;
    const n = std.fmt.parseInt(u32, w, 10) catch return null;
    return if (n >= lo and n <= hi) n else null;
}

/// The text after the first `skip` words.
fn after(argv: []const u8, skip: usize) []const u8 {
    var rest = argv;
    for (0..skip) |_| {
        const sp = std.mem.indexOfAny(u8, rest, " \t") orelse return "";
        rest = std.mem.trimStart(u8, rest[sp..], " \t");
    }
    return std.mem.trimEnd(u8, rest, " \t");
}

test "suggests by prefix" {
    var buf: [32]Name = undefined;
    try std.testing.expectEqualSlices(Name, &.{ .unban, .untimeout, .uniquechat, .uniquechatoff, .unraid, .unmod, .unvip }, suggestions("/un", &buf));
    try std.testing.expectEqual(std.enums.values(Name).len, suggestions("/", &buf).len);
    try std.testing.expectEqualSlices(Name, &.{.ban}, suggestions("/BA", &buf));
    try std.testing.expectEqual(@as(usize, 0), suggestions("/ban troll", &buf).len);
    try std.testing.expectEqual(@as(usize, 0), suggestions("hello", &buf).len);
}

test "parses commands" {
    const eq = std.testing.expectEqualDeep;
    try eq(Parsed.text, parse("hello"));
    try eq(Parsed{ .command = .{ .me = "waves" } }, parse("/me waves"));
    try eq(Parsed{ .command = .{ .ban = .{ .user = "Troll", .reason = "link spam" } } }, parse("/ban @Troll link spam"));
    try eq(Parsed{ .command = .{ .timeout = .{ .user = "troll", .seconds = 60, .reason = "calm down" } } }, parse("/timeout   troll    60   calm down "));
    try eq(Parsed{ .command = .{ .timeout = .{ .user = "troll", .seconds = 600, .reason = "calm" } } }, parse("/timeout troll calm"));
    try eq(Parsed{ .command = .{ .unban = "troll" } }, parse("/untimeout troll"));
    try eq(Parsed{ .command = .{ .slow = 30 } }, parse("/slow"));
    try eq(Parsed{ .command = .{ .slow = null } }, parse("/SlowOff"));
    try eq(Parsed{ .command = .{ .followers = 10 } }, parse("/followers 10"));
    try eq(Parsed{ .command = .{ .commercial = 90 } }, parse("/commercial 90"));
    try eq(Parsed{ .command = .{ .mod = .{ .user = "ada", .on = false } } }, parse("/unmod ada"));
    try eq(Parsed{ .range = .{ .unit = .duration, .lo = 30, .hi = 180 } }, parse("/commercial 500"));
    try eq(Parsed{ .range = .{ .unit = .seconds, .lo = 1, .hi = 1_209_600 } }, parse("/timeout troll 0"));
    try eq(Parsed{ .usage = .ban }, parse("/ban"));
    try eq(Parsed{ .usage = .ban }, parse("/ban @"));
    try eq(Parsed{ .unknown = "nope" }, parse("/nope x"));
}
