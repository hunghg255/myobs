//! Finding OBS Studio's active scene collection and canvas size on disk:
//! `user.ini` (or `global.ini`) names them; the profile's `basic.ini` has
//! the base resolution the scenes are laid out on.
const std = @import("std");
const Io = std.Io;

pub const Collection = struct {
    json: []const u8,
    base: [2]f32,
};

/// OBS's settings folder for this system, from the environment.
pub fn defaultDir(arena: std.mem.Allocator, env: *const std.process.Environ.Map, os: std.Target.Os.Tag) ?[]const u8 {
    if (os == .windows) {
        const app = env.get("APPDATA") orelse return null;
        return std.fs.path.join(arena, &.{ app, "obs-studio" }) catch null;
    }
    if (env.get("XDG_CONFIG_HOME")) |x| if (x.len > 0) return std.fs.path.join(arena, &.{ x, "obs-studio" }) catch null;
    const home = env.get("HOME") orelse return null;
    if (os == .macos) return std.fs.path.join(arena, &.{ home, "Library", "Application Support", "obs-studio" }) catch null;
    return std.fs.path.join(arena, &.{ home, ".config", "obs-studio" }) catch null;
}

/// A value of an INI file: `key` in `[section]`.
pub fn iniGet(text: []const u8, section: []const u8, key: []const u8) ?[]const u8 {
    var in_section = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r\u{feff}");
        if (line.len == 0 or line[0] == ';' or line[0] == '#') continue;
        if (line[0] == '[') {
            in_section = std.mem.eql(u8, std.mem.trim(u8, line, "[]"), section);
            continue;
        }
        if (!in_section) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " "), key)) return std.mem.trim(u8, line[eq + 1 ..], " ");
    }
    return null;
}

/// The active collection under `dir` (OBS's settings folder).
pub fn readActive(arena: std.mem.Allocator, io: Io, dir_path: []const u8) !Collection {
    var dir = try Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);
    const limit: Io.Limit = .limited(64 << 20);
    const ini = dir.readFileAlloc(io, "user.ini", arena, limit) catch
        dir.readFileAlloc(io, "global.ini", arena, limit) catch "";
    var scenes = try dir.openDir(io, "basic/scenes", .{ .iterate = true });
    defer scenes.close(io);
    const json = blk: {
        if (iniGet(ini, "Basic", "SceneCollectionFile")) |file| {
            const name = try std.fmt.allocPrint(arena, "{s}.json", .{file});
            if (scenes.readFileAlloc(io, name, arena, limit)) |j| break :blk j else |_| {}
        }
        // The first collection there.
        var it = scenes.iterate();
        while (try it.next(io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.name, ".json")) {
            break :blk try scenes.readFileAlloc(io, e.name, arena, limit);
        };
        return error.NoSceneCollection;
    };
    var base: [2]f32 = .{ 1920, 1080 };
    const profile = iniGet(ini, "Basic", "ProfileDir") orelse iniGet(ini, "Basic", "Profile");
    if (profile) |name| {
        const path = try std.fmt.allocPrint(arena, "basic/profiles/{s}/basic.ini", .{name});
        if (dir.readFileAlloc(io, path, arena, limit)) |basic| {
            const w = std.fmt.parseFloat(f32, iniGet(basic, "Video", "BaseCX") orelse "") catch base[0];
            const h = std.fmt.parseFloat(f32, iniGet(basic, "Video", "BaseCY") orelse "") catch base[1];
            base = .{ w, h };
        } else |_| {}
    }
    return .{ .json = json, .base = base };
}

test "the active collection and its canvas are found" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "obs/basic/scenes");
    try tmp.dir.createDirPath(io, "obs/basic/profiles/Main");
    try tmp.dir.writeFile(io, .{ .sub_path = "obs/user.ini", .data = "\u{feff}[General]\nX=1\n[Basic]\nProfile=Main\nProfileDir=Main\nSceneCollectionFile=Show\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "obs/basic/scenes/Other.json", .data = "{}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "obs/basic/scenes/Show.json", .data = "{\"sources\":[]}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "obs/basic/profiles/Main/basic.ini", .data = "[Video]\r\nBaseCX=2560\r\nBaseCY=1440\r\n" });
    const a = arena.allocator();
    const path = try tmp.dir.realPathFileAlloc(io, "obs", a);
    const c = try readActive(a, io, path);
    try std.testing.expectEqualStrings("{\"sources\":[]}", c.json);
    try std.testing.expectEqual(@as(f32, 2560), c.base[0]);
    try std.testing.expectEqual(@as(f32, 1440), c.base[1]);
}
