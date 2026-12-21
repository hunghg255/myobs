//! Updates: myzig's `updater` plugin checks the manifest of the latest
//! GitHub release (`update_manifest.zig`), downloads the new executable,
//! checks its SHA-256 and its Ed25519 signature, and puts it in place of
//! this one; it runs at the next start. After midulive's `src/update.rs`,
//! which trusts Apple's signing (Developer ID) where this trusts the key in
//! `update.pub`.
//!
//! A build without that key (an empty `update.pub`) installs nothing: it
//! still tells of a new version and opens its release page. Without a
//! signature, a download is only as trustworthy as whoever can publish a
//! release, and the app replaces itself with it.
const std = @import("std");
const builtin = @import("builtin");
const myzig = @import("myzig");
const ui = myzig.ui;
const updater = @import("updater");
const mf = @import("update_manifest.zig");

/// The public key of `zig build release -- keygen`, base64; empty in
/// builds that only point to the release page.
pub const public_key = std.mem.trim(u8, @embedFile("update.pub"), " \t\r\n");

pub const Kind = enum { idle, checking, up_to_date, available, downloading, ready, failed };

/// What the app does when the user answers (`Wire` in the app, a fake in
/// tests).
pub const Actions = struct {
    ctx: *anyopaque,
    check: *const fn (*anyopaque) void,
    install: *const fn (*anyopaque) void,
    skip: *const fn (*anyopaque) void,
    relaunch: *const fn (*anyopaque) void,
    automatic: *const fn (*anyopaque, bool) void,
};

/// What the update dialog and badge show. Main thread only.
pub const Model = struct {
    gpa: std.mem.Allocator,
    kind: Kind = .idle,
    version_buf: [32]u8 = undefined,
    version_len: usize = 0,
    notes: std.ArrayList(u8) = .empty,
    done: u64 = 0,
    total: ?u64 = null,
    message_buf: [64]u8 = undefined,
    message_len: usize = 0,
    dialog: ui.OverlayState = .{},
    /// Whether this build installs updates itself (it has the key).
    can_install: bool = public_key.len > 0,
    actions: ?Actions = null,

    pub fn deinit(mo: *Model) void {
        mo.notes.deinit(mo.gpa);
    }

    pub fn version(mo: *const Model) []const u8 {
        return mo.version_buf[0..mo.version_len];
    }

    pub fn message(mo: *const Model) []const u8 {
        return mo.message_buf[0..mo.message_len];
    }

    /// A version is there to install, or installed: the badge shows.
    pub fn pending(mo: *const Model) bool {
        return switch (mo.kind) {
            .available, .downloading, .ready => true,
            else => false,
        };
    }

    /// A check the user asked for: the dialog opens at once.
    pub fn begin(mo: *Model, user: bool) void {
        if (!user) return;
        mo.kind = .checking;
        mo.dialog.show();
    }

    /// Takes a state of the updater. A background check opens nothing:
    /// what it finds waits in the badge (the user may be live).
    pub fn apply(mo: *Model, st: updater.State) void {
        if (st.background and (st.kind == .failed or st.kind == .upToDate)) return;
        mo.kind = switch (st.kind) {
            .checking => .checking,
            .upToDate => .up_to_date,
            .available => .available,
            .downloading => .downloading,
            .ready => .ready,
            .failed => .failed,
        };
        if (st.version.len > 0) {
            mo.version_len = @min(st.version.len, mo.version_buf.len);
            @memcpy(mo.version_buf[0..mo.version_len], st.version[0..mo.version_len]);
        }
        if (st.kind == .available) {
            mo.notes.clearRetainingCapacity();
            mo.notes.appendSlice(mo.gpa, st.notes) catch {};
        }
        mo.done = st.done;
        mo.total = st.total;
        mo.message_len = @min(st.message.len, mo.message_buf.len);
        @memcpy(mo.message_buf[0..mo.message_len], st.message[0..mo.message_len]);
        // A failed download or install says so even when it was automatic.
        if (st.kind == .failed and !st.background) mo.dialog.show();
    }
};

/// The updater's service, feeding a `Model`: checks run on a task of the
/// app's Io; states come back on the main thread.
pub const Wire = struct {
    service: updater.Service,
    model: *Model,
    /// Redrawn when a state comes in: nothing else wakes the UI.
    window: ?*myzig.Window = null,

    /// `current` is this version; MYOBS_UPDATE_URL replaces the manifest's
    /// URL (a feed of one's own, a test server).
    pub fn init(w: *Wire, gpa: std.mem.Allocator, app: *myzig.App, model: *Model, current: []const u8, env: ?*const std.process.Environ.Map) !void {
        var buf: [256]u8 = undefined;
        const url = if (env) |e| e.get("MYOBS_UPDATE_URL") orelse try mf.manifestUrl(&buf, mf.target(builtin.os.tag, builtin.cpu.arch)) else try mf.manifestUrl(&buf, mf.target(builtin.os.tag, builtin.cpu.arch));
        w.* = .{ .model = model, .service = undefined };
        w.service = try .init(gpa, app, .{
            .manifest_url = try gpa.dupe(u8, url),
            .current = current,
            .public_key = if (public_key.len > 0) public_key else null,
        });
        w.service.listener = .{ .ctx = w, .state = onState, .begin = onBegin };
        model.actions = .{ .ctx = w, .check = check, .install = install, .skip = skip, .relaunch = relaunch, .automatic = automatic };
    }

    pub fn deinit(w: *Wire) void {
        w.model.actions = null;
        const url = w.service.options.manifest_url;
        w.service.deinit();
        w.service.gpa.free(url);
    }

    /// Background checks: the first soon after start, then once a day.
    pub fn start(w: *Wire, automatic_checks: bool) void {
        if (w.service.preferences().automaticChecks != automatic_checks) w.service.setAutomaticChecks(automatic_checks) catch {};
        w.service.startBackgroundChecks(15_000);
    }

    fn onState(ctx: *anyopaque, st: updater.State) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.model.apply(st);
        if (w.window) |win| win.redraw();
    }

    fn onBegin(ctx: *anyopaque, user: bool) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.model.begin(user);
        if (w.window) |win| win.redraw();
    }

    fn check(ctx: *anyopaque) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.service.check() catch {};
    }

    fn install(ctx: *anyopaque) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        // Unsigned builds never replace themselves (see the top).
        if (public_key.len == 0) return;
        w.service.install() catch {};
    }

    fn skip(ctx: *anyopaque) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.service.skip() catch {};
        w.model.kind = .idle;
    }

    fn relaunch(ctx: *anyopaque) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.service.relaunch() catch |e| std.log.warn("restart after the update failed ({t})", .{e});
    }

    fn automatic(ctx: *anyopaque, on: bool) void {
        const w: *Wire = @ptrCast(@alignCast(ctx));
        w.service.setAutomaticChecks(on) catch {};
    }
};

test "the model follows the updater's states" {
    var mo: Model = .{ .gpa = std.testing.allocator };
    defer mo.deinit();
    // A background check that found nothing, or failed, shows nothing.
    mo.apply(.{ .kind = .failed, .message = "HttpStatus", .background = true });
    try std.testing.expectEqual(Kind.idle, mo.kind);
    try std.testing.expect(!mo.dialog.open);
    // One that found a version waits in the badge, the dialog closed.
    mo.apply(.{ .kind = .available, .version = "0.2.0", .notes = "- HEVC", .background = true });
    try std.testing.expect(mo.pending() and !mo.dialog.open);
    try std.testing.expectEqualStrings("0.2.0", mo.version());
    try std.testing.expectEqualStrings("- HEVC", mo.notes.items);
    mo.apply(.{ .kind = .downloading, .done = 5, .total = 10 });
    try std.testing.expectEqual(@as(?u64, 10), mo.total);
    try std.testing.expectEqualStrings("0.2.0", mo.version());
    // A check the user asked for opens the dialog at once.
    mo.begin(true);
    try std.testing.expect(mo.dialog.open and mo.kind == .checking);
    mo.apply(.{ .kind = .failed, .message = "BadSignature" });
    try std.testing.expectEqualStrings("BadSignature", mo.message());
}
