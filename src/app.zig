//! The app's state: the profile, what is selected, the dialogs' fields and
//! the live session. Views read and change it; `commit` saves the profile.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("config/types.zig");
const Profile = @import("config/profile.zig").Profile;
const Session = @import("engine/session.zig").Session;
const Live = @import("engine/live.zig").Live;
const DestState = @import("engine/session.zig").DestState;
const Accounts = @import("accounts/accounts.zig").Accounts;
const Hub = @import("chat/hub.zig").Hub;
const Levels = @import("engine/levels.zig").Levels;
const Monitor = @import("engine/audio_monitor.zig").Monitor;
const History = @import("config/history.zig").History;
const twitch = @import("accounts/twitch.zig");
const youtube = @import("accounts/youtube.zig");

pub const version = "0.1.0";

pub const Drag = struct {
    source: u64,
    canvas: t.Canvas,
    mouse: ui.Point,
    /// The box when the drag began, in canvas pixels.
    x: f32,
    y: f32,
    w: f32 = 0,
    h: f32 = 0,
    scale: f32,
    /// By the corner handle: the size changes, the ratio kept.
    resize: bool = false,
    /// By an edge's crop handle: that edge is cropped, the box shrinks
    /// with it.
    edge: ?@import("ui/canvas_drag.zig").Edge = null,
    /// The crop when the drag began.
    crop: t.Crop = .{},
};

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    profile: Profile,
    /// Undo and redo for the scenes.
    history: History,
    /// Where the profile is saved; null in tests and headless checks.
    dir: ?std.Io.Dir = null,
    selected_source: u64 = 0,
    session: Session = .{},
    /// The pipeline feeding the session (Linux and Windows).
    live: Live,
    toasts: ui.Toasts = .{},
    /// What the updater found (`update.zig`).
    update: @import("update.zig").Model,
    /// Twitch and YouTube sign-ins, and the unified chat.
    accounts: Accounts,
    hub: Hub,
    /// The audio meters: measured by the encoder while live, else by the
    /// monitor; `meters` is what is drawn, easing down.
    levels: Levels = .{},
    monitor: Monitor,
    meters: [2]f32 = .{ 0, 0 },
    /// The meters' clip warnings.
    clip: @import("engine/voice.zig").Clip = .{},
    /// For the client ids' fallbacks; null in tests.
    env: ?*const std.process.Environ.Map = null,
    /// The theme shown, easing to the one chosen.
    theme: ui.themes.Switcher = .{},
    drag: ?Drag = null,
    /// How many test alerts were sent: the next is the next kind.
    test_alerts: u8 = 0,
    /// Milliseconds of a monotonic clock, set each frame (the elapsed times).
    now_ms: i64 = 0,

    // Menus and dialogs.
    add_source_menu: ui.Menu = .{},
    add_dest_menu: ui.Menu = .{},
    settings: ui.OverlayState = .{},
    settings_tab: usize = 0,
    about: ui.OverlayState = .{},
    add_source: ui.OverlayState = .{},
    add_kind: t.SourceKind.Tag = .text,
    add_name: ui.TextBuffer = .{},
    add_value: ui.TextBuffer = .{},
    rename: ui.OverlayState = .{},
    rename_scene: u64 = 0,
    rename_buf: ui.TextBuffer = .{},
    /// The destination whose fields are open in the live panel.
    edit_dest: u64 = 0,
    dest_name: ui.TextBuffer = .{},
    dest_server: ui.TextBuffer = .{},
    dest_key: ui.TextBuffer = .{},

    // Settings' fields.
    lang_sel: usize = 0,
    lang_box: ui.SelectState = .{},
    res_sel: usize = 1,
    res_box: ui.SelectState = .{},
    fps_sel: usize = 2,
    fps_box: ui.SelectState = .{},
    vres_sel: usize = 1,
    vres_box: ui.SelectState = .{},
    abr_sel: usize = 2,
    abr_box: ui.SelectState = .{},
    enc_sel: usize = 0,
    enc_box: ui.SelectState = .{},
    rq_sel: usize = 0,
    rq_box: ui.SelectState = .{},
    vbitrate: f32 = 6000,
    record_dir: ui.TextBuffer = .{},
    transition_box: ui.SelectState = .{},

    // Accounts and chat.
    live_tab: usize = 0,
    chat_input: ui.TextBuffer = .{},
    /// The menu of a chat message: delete, timeout, ban.
    chat_menu: ui.Menu = .{},
    tw_client: ui.TextBuffer = .{},
    tw_channel: ui.TextBuffer = .{},
    tw_title: ui.TextBuffer = .{},
    tw_category: ui.TextBuffer = .{},
    yt_client: ui.TextBuffer = .{},
    yt_secret: ui.TextBuffer = .{},
    duration_box: ui.SelectState = .{},

    pub fn init(gpa: std.mem.Allocator, io: std.Io) App {
        return .{ .gpa = gpa, .io = io, .profile = .init(gpa), .history = .init(gpa), .live = .{ .gpa = gpa, .io = io }, .accounts = .init(gpa, io), .hub = .init(gpa, io), .monitor = .init(gpa, io), .update = .{ .gpa = gpa } };
    }

    pub fn deinit(a: *App) void {
        a.update.deinit();
        a.monitor.deinit();
        a.hub.deinit();
        a.accounts.deinit();
        a.live.deinit();
        a.history.deinit();
        a.profile.deinit();
    }

    pub fn cfg(a: *App) *t.Config {
        return &a.profile.cfg;
    }

    /// The scene shown, if any.
    pub fn scene(a: *App) ?*t.Scene {
        return a.profile.activeScene();
    }

    pub fn selectedSource(a: *App) ?*t.Source {
        const s = a.scene() orelse return null;
        return a.profile.source(s.id, a.selected_source);
    }

    /// Shows the profile's theme and icons (at startup, without easing).
    pub fn applyLook(a: *App) void {
        a.theme.switchTo(@import("ui/theme.zig").theme(a.cfg().ui.theme));
        a.theme.progress = 1;
        @import("ui/icons.zig").style = a.cfg().ui.icons;
    }

    /// Saves the profile after an edit, a step of the history when the
    /// scenes changed; a failure shows a toast.
    pub fn commit(a: *App) void {
        a.history.record(&a.profile, a.now_ms) catch {};
        a.save();
    }

    /// Puts the scenes back one step (`redo`: forward); false when there
    /// is none.
    pub fn undo(a: *App, forward: bool) bool {
        const done = (if (forward) a.history.redo(&a.profile) else a.history.undo(&a.profile)) catch false;
        if (done) a.save();
        return done;
    }

    fn save(a: *App) void {
        const dir = a.dir orelse return;
        a.profile.save(a.io, dir) catch |e| {
            _ = a.toasts.add(.{ .title = "Could not save the profile", .description = @errorName(e), .kind = .@"error" });
        };
    }

    /// A destination's state: the sender's own while it runs.
    pub fn destState(a: *App, id: u64) DestState {
        return a.live.status(id) orelse a.session.status(id);
    }

    /// Twitch's client id from Settings or the environment.
    pub fn twitchClientId(a: *App) ?[]const u8 {
        const s = a.cfg().accounts.twitch_client_id;
        if (s.len > 0) return s;
        return twitch.clientId("", a.env orelse return null);
    }

    /// The signed-in Twitch account, for the chat's moderation commands.
    pub fn twitchAuth(a: *App) ?@import("chat/moderation.zig").Auth {
        if (!a.accounts.signedIn(.twitch)) return null;
        return .{ .ep = a.accounts.twitch_ep, .client_id = a.twitchClientId() orelse return null, .tokens = &a.accounts.twitch.tokens };
    }

    pub fn youtubeCredentials(a: *App) ?youtube.Credentials {
        const s = a.cfg().accounts;
        if (s.youtube_client_id.len > 0) return .{ .id = s.youtube_client_id, .secret = s.youtube_client_secret };
        return youtube.credentials("", "", a.env orelse return null);
    }

    pub fn toastError(a: *App, title: []const u8) void {
        _ = a.toasts.add(.{ .title = title, .kind = .@"error", .timeout = 5 });
    }
};
