//! One chat message: its source, badges, author and amount, then its text
//! with the emotes in place. myzig wraps plain text but has no inline
//! pictures, so a message with emotes is laid out here: words and emotes
//! measured and packed into rows of `body_width`. After midulive's
//! `pieces` and `badge_element` in `src/ui/chat.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const model = @import("../chat/model.zig");
const Hub = @import("../chat/hub.zig").Hub;
const Command = @import("../chat/commands.zig").Command;
const L = @import("../i18n.zig").L;

/// The text's width in the side panel (its width less paddings).
pub const body_width: f32 = 290;
/// An emote's height in points.
pub const emote_size: f32 = 24;
const text_style: ui.TextStyle = .{ .size = 12 };

/// Draws `m`; returns what its menu (Twitch messages from others, while
/// one can moderate) asks to run.
pub fn view(hub: *Hub, c: *ui.Context, m: model.Message, menu: ?*ui.Menu) ?Command {
    const th = c.theme;
    if (m.author.len == 0) {
        ui.text(c, m.text, .{ .size = 11, .color = if (m.alert) th.danger else th.muted, .wrap = true });
        return null;
    }
    const paid = m.amount.len > 0;
    c.keyed(.{ m.source, m.id, m.author, m.text.ptr });
    const box = c.open(.{ .width = .fill, .gap = 2, .padding = if (paid) .all(8) else .xy(0, 1), .radius = 8, .background = if (paid) th.warning.alpha(0.16) else null }, null);
    content(hub, c, m);
    c.end();
    const mm = menu orelse return null;
    if (m.source != .twitch or m.own or m.login.len == 0 or m.deleted) return null;
    const p = ui.contextMenu(c, mm, c.interact(box, .{})) orelse return null;
    defer p.end();
    var out: ?Command = null;
    if (m.id.len > 0 and p.item(L.text(.chatMenuDelete), .{ .icon = ic.n("trash-2") })) out = .{ .delete = m.id };
    if (p.item(L.text(.chatMenuTimeout), .{ .icon = ic.n("clock") })) out = .{ .timeout = .{ .user = m.login, .seconds = 600, .reason = "" } };
    p.separator();
    if (p.item(L.t(c, .chatMenuBan, .{ .who = m.author }), .{ .icon = ic.n("ban") })) out = .{ .ban = .{ .user = m.login, .reason = "" } };
    return out;
}

fn content(hub: *Hub, c: *ui.Context, m: model.Message) void {
    const th = c.theme;
    const paid = m.amount.len > 0;
    ui.row(c, .{ .gap = 4, .align_items = .center });
    const brand: ui.Color = switch (m.source) {
        .twitch => .hex(0x9146FF),
        .youtube => .hex(0xFF0033),
        .system => th.muted,
    };
    ui.icon(c, if (m.source == .youtube) ic.n("youtube") else ic.n("twitch"), .{ .size = 12, .color = brand });
    for (m.badges) |b| badge(hub, c, b);
    const name_color: ui.Color = if (m.own) th.accent else if (m.color) |rgb| readable(th, rgb) else th.text;
    ui.text(c, m.author, .{ .size = 12, .weight = .semibold, .color = name_color });
    if (paid) ui.badge(c, m.amount, th.warning);
    ui.end(c);
    if (m.deleted) return ui.text(c, L.text(.chatDeleted), .{ .size = 12, .color = th.muted, .italic = true });
    if (m.text.len == 0) return;
    if (m.emotes.len == 0) return ui.text(c, m.text, .{ .size = 12, .wrap = true });
    body(hub, c, m);
}

// ---------- Badges ----------

/// The glyph drawn for a kind when its picture is not there.
pub fn glyph(kind: model.BadgeKind) ?struct { icon: []const u8, color: u24 } {
    return switch (kind) {
        .broadcaster => .{ .icon = ic.n("video"), .color = 0xE91916 },
        .moderator => .{ .icon = ic.n("sword"), .color = 0x00AD03 },
        .vip => .{ .icon = ic.n("gem"), .color = 0xE005B9 },
        .subscriber => .{ .icon = ic.n("star"), .color = 0x8205B4 },
        .verified, .partner => .{ .icon = ic.n("badge-check"), .color = 0x9146FF },
        .staff => .{ .icon = ic.n("wrench"), .color = 0x18181B },
        .member => .{ .icon = ic.n("star"), .color = 0x2BA640 },
        .other => null,
    };
}

fn badge(hub: *Hub, c: *ui.Context, b: model.Badge) void {
    if (hub.badges.url(b.id)) |url| if (hub.pictures.get(url)) |png| {
        if (ui.image(c, .{ .key = url, .bytes = png, .size = .{ .w = 16, .h = 16 }, .radius = 3, .label = b.id })) return;
    };
    const g = glyph(b.kind) orelse return;
    ui.column(c, .{ .width = .{ .px = 16 }, .height = .{ .px = 16 }, .radius = 4, .align_items = .center, .justify = .center, .background = .hex(g.color) });
    ui.icon(c, g.icon, .{ .size = 11, .color = .hex(0xffffff) });
    ui.end(c);
}

// ---------- Text with emotes ----------

pub const Token = struct {
    start: u32,
    end: u32,
    /// The emote it is, or null for words.
    emote: ?usize = null,
    w: f32,
};

/// Splits `text` into words (each with the spaces after it) and emotes.
pub fn tokens(a: std.mem.Allocator, text: []const u8, emotes: []const model.Emote) ![]Token {
    var out: std.ArrayList(Token) = .empty;
    var at: u32 = 0;
    for (emotes, 0..) |e, i| {
        if (e.start < at or e.end > text.len) continue;
        try words(a, &out, text, at, e.start);
        try out.append(a, .{ .start = e.start, .end = e.end, .emote = i, .w = 0 });
        at = e.end;
    }
    try words(a, &out, text, at, @intCast(text.len));
    return out.items;
}

fn words(a: std.mem.Allocator, out: *std.ArrayList(Token), text: []const u8, from: u32, to: u32) !void {
    var i = from;
    while (i < to) {
        var j = i;
        while (j < to and text[j] != ' ') j += 1;
        while (j < to and text[j] == ' ') j += 1;
        try out.append(a, .{ .start = i, .end = j, .w = 0 });
        i = j;
    }
}

/// Where each row starts: indices into `toks`, by greedy packing.
pub fn rows(a: std.mem.Allocator, toks: []const Token, width: f32) ![]usize {
    var out: std.ArrayList(usize) = .empty;
    var x: f32 = 0;
    for (toks, 0..) |t, i| {
        if (i == 0 or (x > 0 and x + t.w > width)) {
            try out.append(a, i);
            x = 0;
        }
        x += t.w;
    }
    return out.items;
}

fn emoteSize(c: *ui.Context, url: []const u8, png: []const u8) ui.Size {
    const px = ui.imageSize(c, url, png) orelse return .{ .w = emote_size, .h = emote_size };
    const w = @min(emote_size * px.w / @max(px.h, 1), emote_size * 3);
    return .{ .w = @round(w), .h = emote_size };
}

fn body(hub: *Hub, c: *ui.Context, m: model.Message) void {
    const th = c.theme;
    const a = c.alloc();
    const toks = tokens(a, m.text, m.emotes) catch return ui.text(c, m.text, .{ .size = 12, .wrap = true });
    const pngs = a.alloc(?[]const u8, m.emotes.len) catch return;
    for (m.emotes, pngs) |e, *p| p.* = hub.pictures.get(e.url);
    for (toks) |*t| t.w = if (t.emote) |i| (if (pngs[i]) |png| emoteSize(c, m.emotes[i].url, png).w else c.text.width(m.text[t.start..t.end], text_style)) else c.text.width(m.text[t.start..t.end], text_style);
    const starts = rows(a, toks, body_width) catch return;
    for (starts, 0..) |s, r| {
        const end = if (r + 1 < starts.len) starts[r + 1] else toks.len;
        ui.row(c, .{ .align_items = .center, .min_height = emote_size });
        var run: ?u32 = null;
        for (toks[s..end], s..) |t, ti| {
            if (t.emote) |i| {
                if (run) |from| ui.text(c, m.text[from..t.start], text_style);
                run = null;
                const url = m.emotes[i].url;
                const code = m.text[t.start..t.end];
                const drawn = if (pngs[i]) |png| ui.image(c, .{ .key = url, .bytes = png, .size = emoteSize(c, url, png), .radius = 0, .label = code }) else false;
                if (!drawn) ui.text(c, code, .{ .size = 12, .color = th.muted });
            } else {
                if (run == null) run = t.start;
                // A word wider than the row wraps on its own.
                if (t.w > body_width) {
                    ui.text(c, m.text[run.?..t.end], .{ .size = 12, .wrap = true });
                    run = null;
                }
            }
            if (ti + 1 == end) if (run) |from| ui.text(c, m.text[from..t.end], text_style);
        }
        ui.end(c);
    }
}

/// A chatter's color, lifted toward the text color when it would be too
/// dim on this theme's background.
pub fn readable(th: ui.Theme, rgb: u32) ui.Color {
    const col: ui.Color = .hex(@truncate(rgb));
    const lum = 0.2126 * col.r + 0.7152 * col.g + 0.0722 * col.b;
    if (th.dark and lum < 0.35) return col.mix(th.text, 0.45);
    if (!th.dark and lum > 0.6) return col.mix(th.text, 0.5);
    return col;
}

test "tokens and rows" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "hi Kappa there friend";
    const t = try tokens(a, text, &.{.{ .start = 3, .end = 8, .url = "u" }});
    try std.testing.expectEqual(@as(usize, 5), t.len);
    try std.testing.expectEqualStrings("hi ", text[t[0].start..t[0].end]);
    try std.testing.expectEqual(@as(?usize, 0), t[1].emote);
    try std.testing.expectEqualStrings(" ", text[t[2].start..t[2].end]);
    try std.testing.expectEqualStrings("there ", text[t[3].start..t[3].end]);
    for (t) |*k| k.w = 10;
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 4 }, try rows(a, t, 25));
    // A too-wide token still gets a row of its own.
    t[0].w = 100;
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 3 }, try rows(a, t, 25));
}
