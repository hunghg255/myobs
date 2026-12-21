//! Runs the chat's moderation commands: Helix calls on a thread each,
//! their outcome or error posted to the chat as a notice in the user's
//! language. Commands need Twitch signed in (the moderator) and a chat
//! connected (its channel is the broadcaster).
const std = @import("std");
const Io = std.Io;
const http = @import("../net/http.zig");
const twitch = @import("../accounts/twitch.zig");
const oauth = @import("../accounts/oauth.zig");
const mod = @import("../accounts/twitch_mod.zig");
const commands = @import("commands.zig");
const model = @import("model.zig");
const L = @import("../i18n.zig").L;

/// The signed-in Twitch account.
pub const Auth = struct {
    ep: twitch.Endpoints,
    client_id: []const u8,
    tokens: *oauth.TokenStore,
};

pub const Source = struct {
    auth: Auth,
    /// The channel whose chat is read.
    channel: []const u8,
};

pub const Runner = struct {
    gpa: std.mem.Allocator,
    io: Io,
    running: std.atomic.Value(u32) = .init(0),

    /// Waits for the commands still out.
    pub fn deinit(r: *Runner) void {
        while (r.running.load(.acquire) > 0) Io.sleep(r.io, .fromMilliseconds(20), .awake) catch {};
    }

    /// Runs `cmd` on a thread; everything is copied. `name` is the
    /// command as typed, for errors.
    pub fn start(r: *Runner, chat: *model.Chat, src: Source, cmd: commands.Command, name: []const u8) void {
        const job = r.gpa.create(Job) catch return;
        job.* = .{ .r = r, .chat = chat, .arena = .init(r.gpa), .src = undefined, .cmd = undefined, .name = undefined };
        const a = job.arena.allocator();
        job.src = dupe(a, src) catch return job.destroy();
        job.cmd = dupe(a, cmd) catch return job.destroy();
        job.name = a.dupe(u8, name) catch return job.destroy();
        _ = r.running.fetchAdd(1, .acq_rel);
        const th = std.Thread.spawn(.{}, Job.run, .{job}) catch {
            _ = r.running.fetchSub(1, .acq_rel);
            return job.destroy();
        };
        th.detach();
    }

};

/// A notice in the danger color.
pub fn alert(chat: *model.Chat, text: []const u8) void {
    chat.push(.{ .source = .system, .author = "", .text = text, .alert = true });
}

const Job = struct {
    r: *Runner,
    chat: *model.Chat,
    arena: std.heap.ArenaAllocator,
    src: Source,
    cmd: commands.Command,
    name: []const u8,

    fn destroy(j: *Job) void {
        const gpa = j.r.gpa;
        j.arena.deinit();
        gpa.destroy(j);
    }

    fn run(j: *Job) void {
        const r = j.r;
        defer {
            j.destroy();
            _ = r.running.fetchSub(1, .acq_rel);
        }
        var hc: http.Client = .init(r.gpa, r.io);
        defer hc.deinit();
        const a = j.arena.allocator();
        const au = j.src.auth;
        const api: twitch.Api = .{ .http = &hc, .arena = a, .ep = au.ep, .client_id = au.client_id, .tokens = au.tokens };
        const done = blk: {
            const me = api.user() catch |e| break :blk e;
            const channel = if (std.ascii.eqlIgnoreCase(me.login, j.src.channel)) me else api.userByLogin(j.src.channel) catch |e| break :blk e;
            break :blk mod.run(api, .{ .broadcaster = channel.id, .moderator = me.id }, j.cmd);
        } catch |e| {
            const text = switch (e) {
                error.MissingScope, error.NeedsLogin => L.text(.cmdMissingScope),
                else => L.alloc(a, .cmdFailed, .{ .name = j.name, .reason = reason(e) }) catch return,
            };
            return alert(j.chat, text);
        };
        j.chat.notice(.twitch, outcome(a, done) catch return);
    }
};

fn reason(e: anyerror) []const u8 {
    return switch (e) {
        error.NotFound => "no such user",
        error.Rejected => "not allowed",
        else => @errorName(e),
    };
}

/// The notice for what was done, in the user's language.
pub fn outcome(a: std.mem.Allocator, d: mod.Done) ![]const u8 {
    var nb: [16]u8 = undefined;
    const n = std.fmt.bufPrint(&nb, "{d}", .{d.n}) catch "";
    return switch (d.what) {
        .timed_out => L.alloc(a, .mod_timed_out, .{ .who = d.who, .n = n }),
        inline .banned, .unbanned, .shoutout, .raid, .mod_added, .mod_removed, .vip_added, .vip_removed => |w| L.alloc(a, @field(L.Key, "mod_" ++ @tagName(w)), .{ .who = d.who }),
        inline .slow_on, .followers_on, .commercial => |w| L.alloc(a, @field(L.Key, "mod_" ++ @tagName(w)), .{ .n = n }),
        inline else => |w| L.text(@field(L.Key, "mod_" ++ @tagName(w))),
    };
}

/// A copy of `v` whose strings live in `a`.
fn dupe(a: std.mem.Allocator, v: anytype) !@TypeOf(v) {
    const T = @TypeOf(v);
    if (T == []const u8) return a.dupe(u8, v);
    switch (@typeInfo(T)) {
        .@"struct" => |s| {
            var o = v;
            inline for (s.field_names) |f| @field(o, f) = try dupe(a, @field(v, f));
            return o;
        },
        .@"union" => switch (v) {
            inline else => |p, tag| return @unionInit(T, @tagName(tag), try dupe(a, p)),
        },
        .optional => return if (v) |x| try dupe(a, x) else null,
        // The token store is shared, not copied.
        else => return v,
    }
}

test "a command runs on a thread and the chat says what was done" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const Fake = @import("../net/fake_http.zig").Fake;
    const f = try Fake.start(gpa, io, &.{
        .{ .path = "/helix/users?login=ada", .body = "{\"data\":[{\"id\":\"42\",\"login\":\"ada\",\"display_name\":\"Ada\"}]}" },
        .{ .path = "/helix/users?login=troll", .body = "{\"data\":[{\"id\":\"99\",\"login\":\"troll\",\"display_name\":\"Troll\"}]}" },
        .{ .path = "/helix/users", .body = "{\"data\":[{\"id\":\"7\",\"login\":\"mo\",\"display_name\":\"Mo\"}]}" },
        .{ .method = "POST", .path = "/helix/moderation/bans?broadcaster_id=42&moderator_id=7", .body = "{\"data\":[]}" },
    });
    defer f.stop();
    var store: oauth.TokenStore = .init(gpa, io);
    defer store.deinit();
    try store.set(.{ .access = "a" });
    var chat: model.Chat = .init(gpa, io);
    defer chat.deinit();
    var r: Runner = .{ .gpa = gpa, .io = io };
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const auth: Auth = .{ .ep = .{ .auth = f.url(&b1, "/oauth2"), .helix = f.url(&b2, "/helix") }, .client_id = "cid", .tokens = &store };
    // The command's strings are copied: the typed text can go.
    var typed = "/ban troll".*;
    r.start(&chat, .{ .auth = auth, .channel = "ada" }, commands.parse(&typed).command, "ban");
    @memset(&typed, 'x');
    r.start(&chat, .{ .auth = auth, .channel = "ada" }, .{ .raid = "troll" }, "raid");
    r.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const got = try chat.latest(arena.allocator(), 10);
    try std.testing.expectEqual(@as(usize, 2), got.len);
    var banned = false;
    var refused = false;
    for (got) |m| {
        if (std.mem.eql(u8, m.text, "Troll has been banned")) banned = true;
        if (m.alert and std.mem.startsWith(u8, m.text, "Twitch refused /raid")) refused = true;
    }
    try std.testing.expect(banned and refused);
}
