//! Settings → Accounts: signing in to Twitch and YouTube, their client
//! ids, fetching the stream key, the Twitch channel's title and category,
//! and the chat's options. After midulive's `src/ui/accounts.rs`,
//! `twitch.rs` and `youtube.rs`.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const caption = @import("dialogs.zig").caption;
const jobs = @import("../accounts/jobs.zig");
const Platform = @import("../accounts/accounts.zig").Platform;

/// Fills the fields from the profile (when Settings opens).
pub fn load(a: *App) void {
    const s = a.cfg().accounts;
    a.tw_client.set(s.twitch_client_id);
    a.tw_channel.set(s.twitch_channel);
    a.yt_client.set(s.youtube_client_id);
    a.yt_secret.set(s.youtube_client_secret);
}

pub fn view(a: *App, c: *ui.Context) bool {
    var changed = false;
    ui.column(c, .{ .width = .fill, .gap = 10 });
    defer ui.end(c);
    if (card(a, c, .twitch)) changed = true;
    if (card(a, c, .youtube)) changed = true;
    caption(c, L.text(.chat));
    const s = &a.cfg().accounts;
    if (ui.textField(c, &a.tw_channel, .{ .width = .fill, .placeholder = L.text(.twitchChannel), .label = L.text(.twitchChannel) }).changed) {
        s.twitch_channel = a.profile.dupe(std.mem.trim(u8, a.tw_channel.text(), " #")) catch s.twitch_channel;
        changed = true;
    }
    if (ui.toggle(c, L.text(.chatOnLive), &s.chat_on_live)) changed = true;
    return changed;
}

fn card(a: *App, c: *ui.Context, p: Platform) bool {
    const th = c.theme;
    var changed = false;
    _ = c.open(.{ .width = .fill, .gap = 8, .padding = .all(12), .radius = 10, .border = th.border, .background = th.background }, if (p == .twitch) "acc-twitch" else "acc-youtube");
    defer c.end();
    ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
    const brand: ui.Color = if (p == .twitch) .hex(0x9146FF) else .hex(0xFF0033);
    ui.column(c, .{ .width = .{ .px = 26 }, .height = .{ .px = 26 }, .radius = 7, .align_items = .center, .justify = .center, .background = brand });
    ui.icon(c, if (p == .twitch) ic.n("twitch") else ic.n("youtube"), .{ .size = 15, .color = .hex(0xffffff) });
    ui.end(c);
    ui.text(c, if (p == .twitch) "Twitch" else "YouTube", .{ .size = 14, .weight = .semibold });
    ui.spacer(c);
    const signed = a.accounts.signedIn(p);
    var nb: [128]u8 = undefined;
    if (signed) ui.badge(c, a.accounts.name(p, &nb), th.success);
    ui.end(c);
    if (signed) {
        signedIn(a, c, p);
    } else if (a.accounts.signingIn(p)) {
        signingIn(a, c, p);
    } else {
        if (clientFields(a, c, p)) changed = true;
        const ready = if (p == .twitch) a.twitchClientId() != null else a.youtubeCredentials() != null;
        if (ui.button(c, if (p == .twitch) L.text(.signInTwitch) else L.text(.signInYoutube), .{ .variant = .primary, .size = 12, .icon = ic.n("log-in"), .disabled = !ready }).clicked) start(a, if (p == .twitch) .twitch_sign_in else .youtube_sign_in);
    }
    return changed;
}

fn clientFields(a: *App, c: *ui.Context, p: Platform) bool {
    const th = c.theme;
    const s = &a.cfg().accounts;
    var changed = false;
    switch (p) {
        .twitch => if (ui.textField(c, &a.tw_client, .{ .width = .fill, .placeholder = "MYOBS_TWITCH_CLIENT_ID", .label = L.text(.clientId) }).changed) {
            s.twitch_client_id = a.profile.dupe(std.mem.trim(u8, a.tw_client.text(), " ")) catch s.twitch_client_id;
            changed = true;
        },
        .youtube => {
            if (ui.textField(c, &a.yt_client, .{ .width = .fill, .placeholder = "MYOBS_YOUTUBE_CLIENT_ID", .label = L.text(.clientId) }).changed) {
                s.youtube_client_id = a.profile.dupe(std.mem.trim(u8, a.yt_client.text(), " ")) catch s.youtube_client_id;
                changed = true;
            }
            if (ui.textField(c, &a.yt_secret, .{ .width = .fill, .placeholder = L.text(.clientSecret), .password = true, .label = L.text(.clientSecret) }).changed) {
                s.youtube_client_secret = a.profile.dupe(std.mem.trim(u8, a.yt_secret.text(), " ")) catch s.youtube_client_secret;
                changed = true;
            }
        },
    }
    ui.text(c, if (p == .twitch) L.text(.twitchHint) else L.text(.youtubeHint), .{ .size = 11, .color = th.muted, .wrap = true });
    return changed;
}

fn signingIn(a: *App, c: *ui.Context, p: Platform) void {
    const th = c.theme;
    if (p == .twitch) {
        var code: [32]u8 = undefined;
        const n = blk: {
            a.accounts.mutex.lockUncancelable(a.io);
            defer a.accounts.mutex.unlock(a.io);
            const v = a.accounts.device_code.get();
            @memcpy(code[0..v.len], v[0..@min(v.len, code.len)]);
            break :blk @min(v.len, code.len);
        };
        if (n > 0) {
            ui.text(c, L.text(.deviceCode), .{ .size = 12, .color = th.muted });
            ui.text(c, code[0..n], .{ .size = 24, .weight = .bold, .mono = true, .color = th.accent });
        } else ui.spinner(c, .{});
    } else {
        ui.row(c, .{ .gap = 8, .align_items = .center });
        ui.spinner(c, .{});
        ui.text(c, L.text(.waitingBrowser), .{ .size = 12, .color = th.muted });
        ui.end(c);
    }
    ui.row(c, .{ .gap = 8 });
    defer ui.end(c);
    if (ui.button(c, L.text(.openBrowser), .{ .size = 12, .icon = ic.n("external-link") }).clicked) {
        a.accounts.mutex.lockUncancelable(a.io);
        a.accounts.browser_opened = false;
        a.accounts.mutex.unlock(a.io);
    }
    if (ui.button(c, L.text(.cancel), .{ .size = 12, .variant = .ghost }).clicked) a.accounts.cancelSignIn();
}

fn signedIn(a: *App, c: *ui.Context, p: Platform) void {
    ui.row(c, .{ .gap = 8 });
    if (ui.button(c, L.text(.useStreamKey), .{ .size = 12, .icon = ic.n("key-round"), .variant = .primary }).clicked) start(a, .{ .stream_key = p });
    if (ui.button(c, L.text(.signOut), .{ .size = 12, .variant = .ghost, .icon = ic.n("log-out") }).clicked) {
        a.accounts.signOut(p);
        a.hub.disconnect();
    }
    ui.end(c);
    if (p != .twitch) return;
    caption(c, L.text(.channelInfo));
    _ = ui.textField(c, &a.tw_title, .{ .width = .fill, .placeholder = L.text(.streamTitle), .label = L.text(.streamTitle) });
    _ = ui.textField(c, &a.tw_category, .{ .width = .fill, .placeholder = L.text(.category), .label = L.text(.category) });
    ui.row(c, .{ .gap = 8 });
    defer ui.end(c);
    if (ui.button(c, L.text(.load), .{ .size = 12, .icon = ic.n("download") }).clicked) start(a, .load_channel);
    if (ui.button(c, L.text(.save), .{ .size = 12, .icon = ic.n("check"), .disabled = a.tw_title.text().len == 0 }).clicked)
        start(a, .{ .save_channel = .{ .title = a.tw_title.text(), .category = a.tw_category.text() } });
}

fn start(a: *App, work: jobs.Work) void {
    const cred = a.youtubeCredentials() orelse @import("../accounts/youtube.zig").Credentials{ .id = "" };
    jobs.spawn(&a.accounts, work, a.twitchClientId() orelse "", cred) catch |e| {
        if (e != error.Busy) _ = a.toasts.add(.{ .title = L.text(.requestFailed), .description = @errorName(e), .kind = .@"error", .timeout = 5 });
    };
}

/// Each frame: opens the sign-in page once, shows the workers' outcomes,
/// puts fetched keys into destinations and saves changed tokens.
pub fn pump(a: *App, c: *ui.Context) void {
    var url_buf: [2048]u8 = undefined;
    var url: []const u8 = "";
    {
        a.accounts.mutex.lockUncancelable(a.io);
        defer a.accounts.mutex.unlock(a.io);
        if (!a.accounts.browser_opened and a.accounts.browser_url.items.len > 0 and a.accounts.browser_url.items.len <= url_buf.len) {
            a.accounts.browser_opened = true;
            url = url_buf[0..a.accounts.browser_url.items.len];
            @memcpy(url_buf[0..url.len], a.accounts.browser_url.items);
        }
    }
    if (url.len > 0 and a.dir != null) _ = myzig.shell.openUrl(url);
    var out: [8]@import("../accounts/accounts.zig").Outcome = undefined;
    for (a.accounts.take(&out)) |*o| outcome(a, c, o);
    if (a.dir) |dir| a.accounts.saveIfDirty(dir) catch |e| {
        _ = a.toasts.add(.{ .title = L.text(.requestFailed), .description = @errorName(e), .kind = .@"error", .timeout = 5 });
    };
    // Workers report from their threads: look again soon while they run.
    if (a.accounts.busy()) c.frameIn(0.25);
}

fn outcome(a: *App, c: *ui.Context, o: *const @import("../accounts/accounts.zig").Outcome) void {
    if (o.err) |e| {
        const title = if (o.kind == .sign_in_failed) L.text(.signInFailed) else L.text(.requestFailed);
        _ = a.toasts.add(.{ .title = title, .description = @errorName(e), .kind = .@"error", .timeout = 6 });
        return;
    }
    switch (o.kind) {
        .signed_in => {
            const msg = L.t(c, .signedInAs, .{ .name = o.a.get() });
            _ = a.toasts.add(.{ .title = msg, .kind = .success, .timeout = 4 });
            if (o.platform == .twitch) start(a, .load_channel);
        },
        .stream_key => applyKey(a, c, o.platform, o.a.get(), o.b.get()),
        .channel => {
            a.tw_title.set(o.a.get());
            a.tw_category.set(o.b.get());
        },
        .channel_saved => {
            if (o.b.len > 0) a.tw_category.set(o.b.get());
            _ = a.toasts.add(.{ .title = L.text(.channelSaved), .kind = .success, .timeout = 4 });
        },
        .sign_in_failed, .chat_sent => {},
    }
}

/// Puts the key into the platform's first destination, adding one if none.
pub fn applyKey(a: *App, c: *ui.Context, p: Platform, server: []const u8, key: []const u8) void {
    const t = @import("../config/types.zig");
    const plat: t.Platform = if (p == .twitch) .twitch else .youtube;
    const d = for (a.cfg().destinations) |*d| {
        if (d.platform == plat) break d;
    } else blk: {
        const id = a.profile.addDestination(plat) catch return;
        break :blk a.profile.destination(id) orelse return;
    };
    d.server = a.profile.dupe(server) catch d.server;
    d.key = a.profile.dupe(key) catch d.key;
    if (a.edit_dest == d.id) {
        a.dest_server.set(d.server);
        a.dest_key.set(d.key);
    }
    a.commit();
    _ = a.toasts.add(.{ .title = L.t(c, .streamKeyAdded, .{ .name = d.name }), .kind = .success, .timeout = 4 });
}
