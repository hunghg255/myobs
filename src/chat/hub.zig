//! The chat panel's backend: connects Twitch's IRC and YouTube's poller
//! to one `Chat`, and sends a message to every chat that can take it.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const model = @import("model.zig");
const Irc = @import("irc.zig").Irc;
const Poller = @import("youtube_chat.zig").Poller;
const Accounts = @import("../accounts/accounts.zig").Accounts;
const youtube = @import("../accounts/youtube.zig");
const Pictures = @import("pictures.zig").Pictures;
const Badges = @import("badges.zig").Badges;

pub const Hub = struct {
    gpa: std.mem.Allocator,
    io: Io,
    chat: model.Chat,
    /// Emotes, emojis and badges, by URL.
    pictures: Pictures,
    /// Twitch's badge pictures for the channel read.
    badges: Badges,
    irc: ?*Irc = null,
    yt: ?*Poller = null,
    sending: std.atomic.Value(u32) = .init(0),

    pub fn init(gpa: std.mem.Allocator, io: Io) Hub {
        return .{ .gpa = gpa, .io = io, .chat = .init(gpa, io), .pictures = .init(gpa, io), .badges = .init(gpa, io) };
    }

    pub fn deinit(h: *Hub) void {
        h.disconnect();
        while (h.sending.load(.acquire) > 0) Io.sleep(h.io, .fromMilliseconds(20), .awake) catch {};
        h.badges.deinit();
        h.pictures.deinit();
        h.chat.deinit();
    }

    pub fn connected(h: *Hub) bool {
        return h.irc != null or h.yt != null;
    }

    /// Starts the chats that can start; returns how many did.
    pub fn connect(h: *Hub, accs: *Accounts, cfg: t.AccountSettings, yt_cred: ?youtube.Credentials, twitch_client_id: ?[]const u8) usize {
        var arena: std.heap.ArenaAllocator = .init(h.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var started: usize = 0;
        if (h.irc == null) twitch: {
            var nb: [128]u8 = undefined;
            const login = accs.name(.twitch, &nb);
            const signed = accs.signedIn(.twitch) and login.len > 0;
            const channel = if (cfg.twitch_channel.len > 0) cfg.twitch_channel else if (signed) login else break :twitch;
            const token = if (signed) (accs.twitch.tokens.snapshot(a) catch break :twitch).access else "";
            h.irc = Irc.start(h.gpa, h.io, &h.chat, .{ .channel = channel, .nick = if (signed) login else "", .token = token }) catch break :twitch;
            started += 1;
            // Badge pictures need Helix: signed in, with the app's id.
            if (signed) if (twitch_client_id) |cid|
                h.badges.load(.{ .ep = accs.twitch_ep, .client_id = cid, .tokens = &accs.twitch.tokens, .channel = channel });
        }
        if (h.yt == null and accs.signedIn(.youtube)) yt: {
            const cred = yt_cred orelse youtube.Credentials{ .id = "" };
            h.yt = Poller.start(h.gpa, h.io, &h.chat, &accs.youtube.tokens, cred, accs.youtube_ep) catch break :yt;
            started += 1;
        }
        return started;
    }

    pub fn disconnect(h: *Hub) void {
        // A send to YouTube holds the poller.
        while (h.sending.load(.acquire) > 0) Io.sleep(h.io, .fromMilliseconds(20), .awake) catch {};
        if (h.irc) |i| i.stop();
        if (h.yt) |p| p.stop();
        h.irc = null;
        h.yt = null;
    }

    /// Sends `text` to Twitch now and to YouTube from a thread. Returns
    /// false when no chat can take it.
    pub fn send(h: *Hub, text: []const u8) bool {
        const clean = std.mem.trim(u8, text, " \r\n\t");
        if (clean.len == 0) return false;
        var any = false;
        if (h.irc) |i| if (i.canSend()) {
            i.send(clean) catch |e| h.chat.notice(.twitch, @errorName(e));
            any = true;
        };
        if (h.yt) |p| ytsend: {
            const copy = h.gpa.dupe(u8, clean) catch break :ytsend;
            _ = h.sending.fetchAdd(1, .acq_rel);
            const th = std.Thread.spawn(.{}, sendYoutube, .{ h, p, copy }) catch {
                _ = h.sending.fetchSub(1, .acq_rel);
                h.gpa.free(copy);
                break :ytsend;
            };
            th.detach();
            any = true;
        }
        return any;
    }

    fn sendYoutube(h: *Hub, p: *Poller, text: []u8) void {
        defer {
            h.gpa.free(text);
            _ = h.sending.fetchSub(1, .acq_rel);
        }
        p.send(text) catch |e| {
            var buf: [96]u8 = undefined;
            h.chat.notice(.youtube, std.fmt.bufPrint(&buf, "Could not send to YouTube: {s}", .{@errorName(e)}) catch "Could not send to YouTube");
        };
        // YouTube's next poll brings the message back.
    }
};
