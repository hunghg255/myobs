//! The profile in memory: a `Config` whose strings and lists live in an
//! arena, the edits the app makes to it, and loading and saving it as
//! JSON. A save and reload compacts the arena.
const std = @import("std");
const t = @import("types.zig");
const geo = @import("geometry.zig");

pub const file_name = "profile.json";

pub const Profile = struct {
    arena: std.heap.ArenaAllocator,
    cfg: t.Config = .{},
    next_id: u64 = 1,

    pub fn init(gpa: std.mem.Allocator) Profile {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(p: *Profile) void {
        p.arena.deinit();
    }

    fn a(p: *Profile) std.mem.Allocator {
        return p.arena.allocator();
    }

    pub fn newId(p: *Profile) u64 {
        defer p.next_id += 1;
        return p.next_id;
    }

    pub fn dupe(p: *Profile, s: []const u8) ![]const u8 {
        return p.a().dupe(u8, s);
    }

    /// A first profile: one scene with a screen.
    pub fn initDefault(p: *Profile) !void {
        const first = try p.addScene("Scene 1");
        _ = try p.addSource(first, "Screen", .{ .display = .{} });
    }

    // ---------- Scenes ----------

    pub fn scene(p: *Profile, id: u64) ?*t.Scene {
        for (p.cfg.scenes) |*s| if (s.id == id) return s;
        return null;
    }

    pub fn activeScene(p: *Profile) ?*t.Scene {
        return p.scene(p.cfg.active_scene) orelse if (p.cfg.scenes.len > 0) &p.cfg.scenes[0] else null;
    }

    pub fn addScene(p: *Profile, name: []const u8) !u64 {
        const id = p.newId();
        p.cfg.scenes = try append(p.a(), t.Scene, p.cfg.scenes, .{ .id = id, .name = try p.dupe(name) });
        if (p.cfg.scenes.len == 1) p.cfg.active_scene = id;
        return id;
    }

    pub fn removeScene(p: *Profile, id: u64) void {
        const i = indexOf(t.Scene, p.cfg.scenes, id) orelse return;
        p.cfg.scenes = remove(t.Scene, p.cfg.scenes, i);
        if (p.cfg.active_scene == id) p.cfg.active_scene = if (p.cfg.scenes.len > 0) p.cfg.scenes[@min(i, p.cfg.scenes.len - 1)].id else 0;
    }

    pub fn renameScene(p: *Profile, id: u64, name: []const u8) !void {
        if (p.scene(id)) |s| s.name = try p.dupe(name);
    }

    pub fn moveScene(p: *Profile, id: u64, delta: i32) void {
        moveBy(t.Scene, p.cfg.scenes, id, delta);
    }

    // ---------- Sources ----------

    /// Adds a source to scene `scene_id`, in front, at its default box.
    pub fn addSource(p: *Profile, scene_id: u64, name: []const u8, kind: t.SourceKind) !u64 {
        const s = p.scene(scene_id) orelse return error.NoScene;
        const cw: f32 = @floatFromInt(p.cfg.video.width);
        const ch: f32 = @floatFromInt(p.cfg.video.height);
        const r = geo.defaultRect(kind, cw, ch);
        const id = p.newId();
        s.sources = try append(p.a(), t.Source, s.sources, .{
            .id = id,
            .name = try p.dupe(name),
            .kind = try p.dupeKind(kind),
            .x = r.x,
            .y = r.y,
            .w = r.w,
            .h = r.h,
        });
        return id;
    }

    fn dupeKind(p: *Profile, kind: t.SourceKind) !t.SourceKind {
        var k = kind;
        switch (k) {
            .window => |*w| w.title = try p.dupe(w.title),
            .camera => |*c| c.device_id = try p.dupe(c.device_id),
            .image => |*i| i.path = try p.dupe(i.path),
            .video => |*v| v.path = try p.dupe(v.path),
            .text => |*x| x.text = try p.dupe(x.text),
            .browser => |*b| b.url = try p.dupe(b.url),
            else => {},
        }
        return k;
    }

    pub fn source(p: *Profile, scene_id: u64, id: u64) ?*t.Source {
        const s = p.scene(scene_id) orelse return null;
        for (s.sources) |*src| if (src.id == id) return src;
        return null;
    }

    pub fn removeSource(p: *Profile, scene_id: u64, id: u64) void {
        const s = p.scene(scene_id) orelse return;
        const i = indexOf(t.Source, s.sources, id) orelse return;
        s.sources = remove(t.Source, s.sources, i);
    }

    /// Moves a source forward (+1) or back (-1) in paint order.
    pub fn moveSource(p: *Profile, scene_id: u64, id: u64, delta: i32) void {
        const s = p.scene(scene_id) orelse return;
        moveBy(t.Source, s.sources, id, delta);
    }

    pub fn duplicateSource(p: *Profile, scene_id: u64, id: u64) !?u64 {
        const s = p.scene(scene_id) orelse return null;
        const i = indexOf(t.Source, s.sources, id) orelse return null;
        var copy = s.sources[i];
        copy.id = p.newId();
        copy.x += 24;
        copy.y += 24;
        s.sources = try append(p.a(), t.Source, s.sources, copy);
        return copy.id;
    }

    // ---------- Destinations ----------

    pub fn addDestination(p: *Profile, platform: t.Platform) !u64 {
        const id = p.newId();
        p.cfg.destinations = try append(p.a(), t.Destination, p.cfg.destinations, .{
            .id = id,
            .platform = platform,
            .name = platform.label(),
            .server = platform.defaultServer(),
            .canvas = if (platform.isVertical()) .vertical else .main,
        });
        return id;
    }

    pub fn destination(p: *Profile, id: u64) ?*t.Destination {
        for (p.cfg.destinations) |*d| if (d.id == id) return d;
        return null;
    }

    pub fn removeDestination(p: *Profile, id: u64) void {
        const i = indexOf(t.Destination, p.cfg.destinations, id) orelse return;
        p.cfg.destinations = remove(t.Destination, p.cfg.destinations, i);
    }

    // ---------- JSON ----------

    pub fn toJson(p: *const Profile, gpa: std.mem.Allocator) ![]u8 {
        return std.json.Stringify.valueAlloc(gpa, p.cfg, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
    }

    /// Replaces the profile with the one in `json`.
    pub fn loadJson(p: *Profile, json: []const u8) !void {
        var fresh: std.heap.ArenaAllocator = .init(p.arena.child_allocator);
        errdefer fresh.deinit();
        const cfg = try std.json.parseFromSliceLeaky(t.Config, fresh.allocator(), json, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        });
        p.arena.deinit();
        p.arena = fresh;
        p.cfg = cfg;
        p.next_id = maxId(cfg) + 1;
    }

    pub fn load(p: *Profile, io: std.Io, dir: std.Io.Dir) !void {
        const gpa = p.arena.child_allocator;
        const json = try dir.readFileAlloc(io, file_name, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(json);
        try p.loadJson(json);
    }

    /// Writes the profile, replacing the old file in one step.
    pub fn save(p: *const Profile, io: std.Io, dir: std.Io.Dir) !void {
        const gpa = p.arena.child_allocator;
        const json = try p.toJson(gpa);
        defer gpa.free(json);
        const tmp = file_name ++ ".tmp";
        try dir.writeFile(io, .{ .sub_path = tmp, .data = json });
        try dir.rename(tmp, dir, file_name, io);
    }
};

fn maxId(cfg: t.Config) u64 {
    var m: u64 = 0;
    for (cfg.scenes) |s| {
        m = @max(m, s.id);
        for (s.sources) |src| m = @max(m, src.id);
    }
    for (cfg.destinations) |d| m = @max(m, d.id);
    return m;
}

fn append(arena: std.mem.Allocator, comptime T: type, items: []T, item: T) ![]T {
    const out = try arena.alloc(T, items.len + 1);
    @memcpy(out[0..items.len], items);
    out[items.len] = item;
    return out;
}

fn remove(comptime T: type, items: []T, i: usize) []T {
    std.mem.copyForwards(T, items[i .. items.len - 1], items[i + 1 ..]);
    return items[0 .. items.len - 1];
}

fn indexOf(comptime T: type, items: []const T, id: u64) ?usize {
    for (items, 0..) |it, i| if (it.id == id) return i;
    return null;
}

fn moveBy(comptime T: type, items: []T, id: u64, delta: i32) void {
    const i = indexOf(T, items, id) orelse return;
    const j: i64 = @as(i64, @intCast(i)) + delta;
    if (j < 0 or j >= items.len) return;
    std.mem.swap(T, &items[i], &items[@intCast(j)]);
}

const testing = std.testing;

test "edits and a JSON round trip" {
    var p = Profile.init(testing.allocator);
    defer p.deinit();
    try p.initDefault();
    const s1 = p.cfg.active_scene;
    const cam = try p.addSource(s1, "Camera", .{ .camera = .{ .device_id = "cam0" } });
    _ = try p.addSource(s1, "Title", .{ .text = .{ .text = "Hello", .size = 50 } });
    p.moveSource(s1, cam, 1);
    try testing.expectEqualStrings("Title", p.scene(s1).?.sources[1].name);
    const d = try p.addDestination(.tiktok);
    try testing.expectEqual(t.Canvas.vertical, p.destination(d).?.canvas);
    const s2 = try p.addScene("Scene 2");

    const json = try p.toJson(testing.allocator);
    defer testing.allocator.free(json);
    var q = Profile.init(testing.allocator);
    defer q.deinit();
    try q.loadJson(json);
    try testing.expectEqual(@as(usize, 2), q.cfg.scenes.len);
    try testing.expectEqualStrings("cam0", q.scene(s1).?.sources[2].kind.camera.device_id);
    try testing.expect(q.newId() > s2);
    q.removeScene(s1);
    try testing.expectEqual(s2, q.cfg.active_scene);
}

test "an older profile with missing fields loads with defaults" {
    var p = Profile.init(testing.allocator);
    defer p.deinit();
    try p.loadJson(
        \\{"scenes":[{"id":3,"name":"A","sources":[{"id":9,"name":"Bg","kind":{"color":{"rgb":255}}}]}],
        \\ "active_scene":3, "unknown_field": true}
    );
    try testing.expectEqual(@as(u32, 1920), p.cfg.video.width);
    try testing.expectEqual(@as(u32, 255), p.activeScene().?.sources[0].kind.color.rgb);
    try testing.expectEqual(@as(u64, 10), p.newId());
}

test "saves and loads in a directory" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var p = Profile.init(testing.allocator);
    defer p.deinit();
    try p.initDefault();
    try p.save(io, tmp.dir);
    var q = Profile.init(testing.allocator);
    defer q.deinit();
    try q.load(io, tmp.dir);
    try testing.expectEqualStrings("Screen", q.activeScene().?.sources[0].name);
}
