//! Undo and redo for the scenes: each saved edit snapshots the scenes as
//! JSON, and undo puts an earlier snapshot back. Settings, audio and
//! accounts are not part of it: a volume slider never fills the history.
//! Edits saved within `coalesce_ms` of the last one (a drag, typing) make
//! one step. After midulive's `src/history.rs`.
const std = @import("std");
const t = @import("types.zig");
const Profile = @import("profile.zig").Profile;

pub const max_steps = 100;
pub const coalesce_ms = 400;

/// What a snapshot keeps.
const Snap = struct {
    scenes: []t.Scene = &.{},
    active_scene: u64 = 0,
};

pub const History = struct {
    gpa: std.mem.Allocator,
    undo_stack: std.ArrayList([]u8) = .empty,
    redo_stack: std.ArrayList([]u8) = .empty,
    /// The scenes as last recorded; null until `reset`.
    current: ?[]u8 = null,
    /// When the last step began; edits until `coalesce_ms` after join it.
    last_ms: i64 = std.math.minInt(i64) / 2,

    pub fn init(gpa: std.mem.Allocator) History {
        return .{ .gpa = gpa };
    }

    pub fn deinit(h: *History) void {
        clear(h.gpa, &h.undo_stack);
        clear(h.gpa, &h.redo_stack);
        h.undo_stack.deinit(h.gpa);
        h.redo_stack.deinit(h.gpa);
        if (h.current) |c| h.gpa.free(c);
    }

    fn clear(gpa: std.mem.Allocator, l: *std.ArrayList([]u8)) void {
        for (l.items) |s| gpa.free(s);
        l.clearRetainingCapacity();
    }

    fn snapshot(h: *History, p: *const Profile) ![]u8 {
        return std.json.Stringify.valueAlloc(h.gpa, Snap{ .scenes = p.cfg.scenes, .active_scene = p.cfg.active_scene }, .{ .emit_null_optional_fields = false });
    }

    /// Starts over from the profile as it is (after loading it).
    pub fn reset(h: *History, p: *const Profile) !void {
        clear(h.gpa, &h.undo_stack);
        clear(h.gpa, &h.redo_stack);
        if (h.current) |c| h.gpa.free(c);
        h.current = null;
        h.current = try h.snapshot(p);
        h.last_ms = std.math.minInt(i64) / 2;
    }

    /// Called after each saved edit: a new step when the scenes changed.
    pub fn record(h: *History, p: *const Profile, now_ms: i64) !void {
        const cur = h.current orelse return h.reset(p);
        const next = try h.snapshot(p);
        if (std.mem.eql(u8, cur, next)) return h.gpa.free(next);
        if (now_ms - h.last_ms > coalesce_ms) {
            // The state before this edit becomes a step back.
            if (h.undo_stack.items.len == max_steps) h.gpa.free(h.undo_stack.orderedRemove(0));
            h.undo_stack.append(h.gpa, cur) catch |e| {
                h.gpa.free(next);
                return e;
            };
            h.last_ms = now_ms;
        } else h.gpa.free(cur);
        h.current = next;
        clear(h.gpa, &h.redo_stack);
    }

    pub fn canUndo(h: *const History) bool {
        return h.undo_stack.items.len > 0;
    }

    pub fn canRedo(h: *const History) bool {
        return h.redo_stack.items.len > 0;
    }

    /// Puts the scenes back one step; false when there is none.
    pub fn undo(h: *History, p: *Profile) !bool {
        return h.move(p, &h.undo_stack, &h.redo_stack);
    }

    pub fn redo(h: *History, p: *Profile) !bool {
        return h.move(p, &h.redo_stack, &h.undo_stack);
    }

    fn move(h: *History, p: *Profile, from: *std.ArrayList([]u8), to: *std.ArrayList([]u8)) !bool {
        const snap = from.pop() orelse return false;
        errdefer from.appendAssumeCapacity(snap);
        try apply(p, snap);
        try to.append(h.gpa, h.current.?);
        h.current = snap;
        // The next edit is a step of its own.
        h.last_ms = std.math.minInt(i64) / 2;
        return true;
    }
};

fn apply(p: *Profile, json: []const u8) !void {
    const snap = try std.json.parseFromSliceLeaky(Snap, p.arena.allocator(), json, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    p.cfg.scenes = snap.scenes;
    p.cfg.active_scene = snap.active_scene;
    // Ids stay unique: a redone source keeps its id, new ones come after.
    for (snap.scenes) |s| {
        p.next_id = @max(p.next_id, s.id + 1);
        for (s.sources) |src| p.next_id = @max(p.next_id, src.id + 1);
    }
}

test "undo and redo put the scenes back; quick edits are one step" {
    const gpa = std.testing.allocator;
    var p: Profile = .init(gpa);
    defer p.deinit();
    try p.initDefault();
    var h: History = .init(gpa);
    defer h.deinit();
    try h.reset(&p);
    try std.testing.expect(!h.canUndo());

    const scene = p.activeScene().?.id;
    const id = try p.addSource(scene, "Hi", .{ .text = .{ .text = "Hi" } });
    try h.record(&p, 1000);
    const x0 = p.source(scene, id).?.x;
    // A drag: many saves close together.
    p.source(scene, id).?.x = 10;
    try h.record(&p, 2000);
    p.source(scene, id).?.x = 20;
    try h.record(&p, 2100);
    p.source(scene, id).?.x = 30;
    try h.record(&p, 2200);
    try std.testing.expectEqual(@as(usize, 2), h.undo_stack.items.len);
    // Nothing changed in the scenes: no step.
    p.cfg.audio.mic_volume = 0.5;
    try h.record(&p, 5000);
    try std.testing.expectEqual(@as(usize, 2), h.undo_stack.items.len);

    try std.testing.expect(try h.undo(&p));
    try std.testing.expectEqual(x0, p.source(scene, id).?.x);
    try std.testing.expect(try h.undo(&p));
    try std.testing.expect(p.source(scene, id) == null);
    try std.testing.expect(!try h.undo(&p));
    // Settings are not undone.
    try std.testing.expectEqual(@as(f32, 0.5), p.cfg.audio.mic_volume);

    try std.testing.expect(try h.redo(&p));
    try std.testing.expect(try h.redo(&p));
    try std.testing.expectEqual(@as(f32, 30), p.source(scene, id).?.x);
    try std.testing.expect(!h.canRedo());
    // A new source after a redo gets a new id.
    try std.testing.expect(p.newId() > id);
    // An edit after an undo drops the steps ahead.
    _ = try h.undo(&p);
    p.source(scene, id).?.y = 5;
    try h.record(&p, 9000);
    try std.testing.expect(!h.canRedo());
}
