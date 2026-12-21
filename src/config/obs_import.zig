//! Importing OBS Studio's scenes: a scene collection's scenes and the
//! sources myobs can show, at OBS's positions, scales, bounds and crops,
//! mapped from OBS's canvas to myobs's. What myobs cannot show (filters,
//! nested scenes, plugins) is counted, not imported. After midulive's
//! `src/obs_import.rs`, for OBS on Linux and Windows too.
const std = @import("std");
const t = @import("types.zig");
const Profile = @import("profile.zig").Profile;
const Value = std.json.Value;

/// libobs's alignment bits; none on an axis is centred.
const align_left = 1;
const align_right = 2;
const align_top = 4;
const align_bottom = 8;

pub const Report = struct {
    scenes: u32 = 0,
    sources: u32 = 0,
    /// Sources myobs has no kind for (filters, plugins, nested scenes).
    skipped: u32 = 0,
    /// A microphone or system audio was in the collection: it maps to the
    /// mixer's own inputs.
    audio: bool = false,
};

/// A scene item's placement, as libobs keeps it.
pub const Item = struct {
    pos: [2]f32 = .{ 0, 0 },
    scale: [2]f32 = .{ 1, 1 },
    alignment: u64 = align_left | align_top,
    bounds_type: u64 = 0,
    bounds_align: u64 = 0,
    bounds: [2]f32 = .{ 0, 0 },
    crop: t.Crop = .{},

    pub fn parse(v: Value) Item {
        var it: Item = .{};
        if (pair(v, "pos")) |p| it.pos = p;
        if (pair(v, "scale")) |p| it.scale = p;
        if (pair(v, "bounds")) |p| it.bounds = p;
        it.alignment = uint(v, "align") orelse it.alignment;
        it.bounds_type = uint(v, "bounds_type") orelse 0;
        it.bounds_align = uint(v, "bounds_align") orelse 0;
        it.crop = .{
            .left = @max(num(v, "crop_left") orelse 0, 0),
            .top = @max(num(v, "crop_top") orelse 0, 0),
            .right = @max(num(v, "crop_right") orelse 0, 0),
            .bottom = @max(num(v, "crop_bottom") orelse 0, 0),
        };
        return it;
    }

    fn anchor(a: u64, size: [2]f32) [2]f32 {
        return .{
            if (a & align_left != 0) 0 else if (a & align_right != 0) size[0] else size[0] / 2,
            if (a & align_top != 0) 0 else if (a & align_bottom != 0) size[1] else size[1] / 2,
        };
    }

    /// The box OBS draws a source of `native` size in, cropped, on its canvas.
    pub fn rect(it: Item, native: [2]f32) [4]f32 {
        const c = it.crop;
        const vis = [2]f32{ @max(native[0] - c.left - c.right, 1), @max(native[1] - c.top - c.bottom, 1) };
        if (it.bounds_type == 0 or it.bounds[0] <= 0 or it.bounds[1] <= 0) {
            const size = [2]f32{ vis[0] * @abs(it.scale[0]), vis[1] * @abs(it.scale[1]) };
            const a = anchor(it.alignment, size);
            return .{ it.pos[0] - a[0], it.pos[1] - a[1], size[0], size[1] };
        }
        const b = it.bounds;
        const a = anchor(it.alignment, b);
        const bx = it.pos[0] - a[0];
        const by = it.pos[1] - a[1];
        const inner = @min(b[0] / vis[0], b[1] / vis[1]);
        const outer = @max(b[0] / vis[0], b[1] / vis[1]);
        const content: [2]f32 = switch (it.bounds_type) {
            1 => b, // stretch
            3 => .{ vis[0] * outer, vis[1] * outer }, // cover
            4 => .{ b[0], vis[1] * b[0] / vis[0] }, // fit the width
            5 => .{ vis[0] * b[1] / vis[1], b[1] }, // fit the height
            6 => if (vis[0] <= b[0] and vis[1] <= b[1]) vis else .{ vis[0] * inner, vis[1] * inner }, // only shrink
            else => .{ vis[0] * inner, vis[1] * inner }, // fit
        };
        const o = anchor(it.bounds_align, .{ b[0] - content[0], b[1] - content[1] });
        return .{ bx + o[0], by + o[1], content[0], content[1] };
    }
};

/// What an OBS source becomes, and its own size when OBS knows it.
const Mapped = union(enum) {
    visual: struct { kind: t.SourceKind, native: ?[2]f32 = null },
    audio,
    unsupported,
};

fn map(src: Value, base: [2]f32) Mapped {
    const id = str(src, "id") orelse return .unsupported;
    const s = field(src, "settings") orelse Value{ .null = {} };
    const eq = struct {
        fn any(x: []const u8, names: []const []const u8) bool {
            for (names) |n| if (std.mem.eql(u8, x, n)) return true;
            return false;
        }
    }.any;
    if (eq(id, &.{ "monitor_capture", "xshm_input", "xshm_input_v2", "pipewire-desktop-capture-source", "pipewire-screen-capture-source", "screen_capture", "display_capture" }))
        return .{ .visual = .{ .kind = .{ .display = .{ .show_cursor = flag(s, "capture_cursor") orelse flag(s, "show_cursor") orelse true } }, .native = base } };
    if (eq(id, &.{ "window_capture", "xcomposite_input", "pipewire-window-capture-source", "game_capture" })) {
        // Windows: "Title:Class:app.exe". X11: "0x3a00007\r\nTitle\r\nclass".
        const w = str(s, "window") orelse str(s, "capture_window") orelse "";
        var parts = std.mem.splitAny(u8, w, if (std.mem.indexOf(u8, w, "\r\n") != null) "\r\n" else ":");
        const first = parts.first();
        const window_id = std.fmt.parseInt(u32, first, 0) catch 0;
        return .{ .visual = .{ .kind = .{ .window = .{ .window_id = window_id, .title = if (window_id == 0) first else "" } } } };
    }
    if (eq(id, &.{ "dshow_input", "v4l2_input", "av_capture_input", "av_capture_input_v2", "macos-avcapture" })) {
        const dev = str(s, "video_device_id") orelse str(s, "device_id") orelse "";
        // DirectShow's id is "Name:\\?\usb#...": the name is what ffmpeg takes.
        const name = if (std.mem.eql(u8, id, "dshow_input")) dev[0 .. std.mem.indexOfScalar(u8, dev, ':') orelse dev.len] else dev;
        return .{ .visual = .{ .kind = .{ .camera = .{ .device_id = name } } } };
    }
    if (std.mem.eql(u8, id, "image_source")) return .{ .visual = .{ .kind = .{ .image = .{ .path = str(s, "file") orelse "" } } } };
    if (std.mem.eql(u8, id, "ffmpeg_source")) return .{ .visual = .{ .kind = .{ .video = .{
        .path = str(s, "local_file") orelse "",
        .looping = flag(s, "looping") orelse false,
    } } } };
    if (std.mem.startsWith(u8, id, "color_source")) {
        return .{ .visual = .{
            .kind = .{ .color = .{ .rgb = abgrToRgb(uint(s, "color") orelse 0xFFFFFFFF) } },
            .native = .{ num(s, "width") orelse base[0], num(s, "height") orelse base[1] },
        } };
    }
    if (std.mem.startsWith(u8, id, "text_gdiplus") or std.mem.startsWith(u8, id, "text_ft2_source")) {
        const size = if (field(s, "font")) |f| num(f, "size") orelse 64 else 64;
        const rgb = abgrToRgb(uint(s, "color") orelse uint(s, "color1") orelse 0xFFFFFFFF);
        return .{ .visual = .{ .kind = .{ .text = .{ .text = str(s, "text") orelse "", .size = size, .rgb = rgb } } } };
    }
    if (std.mem.eql(u8, id, "browser_source")) return .{ .visual = .{
        .kind = .{ .browser = .{ .url = str(s, "url") orelse "" } },
        .native = .{ num(s, "width") orelse 800, num(s, "height") orelse 600 },
    } };
    if (std.mem.endsWith(u8, id, "_input_capture") or std.mem.endsWith(u8, id, "_output_capture") or std.mem.eql(u8, id, "sck_audio_capture")) return .audio;
    return .unsupported;
}

/// OBS keeps colors as 0xAABBGGRR.
fn abgrToRgb(c: u64) u32 {
    const v: u32 = @truncate(c);
    return ((v & 0xFF) << 16) | (v & 0xFF00) | ((v >> 16) & 0xFF);
}

/// Adds the collection's scenes, in OBS's order, to `p`. `base` is OBS's
/// canvas (its base resolution); positions are scaled to `p`'s canvas.
pub fn import(p: *Profile, arena: std.mem.Allocator, json: []const u8, base: [2]f32) !Report {
    const root = try std.json.parseFromSliceLeaky(Value, arena, json, .{});
    const sources = (field(root, "sources") orelse return error.NotAnObsCollection).array.items;
    var report: Report = .{};
    const sx = @as(f32, @floatFromInt(p.cfg.video.width)) / @max(base[0], 1);
    const sy = @as(f32, @floatFromInt(p.cfg.video.height)) / @max(base[1], 1);
    var scenes: std.ArrayList(Value) = .empty;
    for (sources) |s| if (eqlField(s, "id", "scene")) try scenes.append(arena, s);
    // OBS's order: `scene_order` by name.
    if (field(root, "scene_order")) |order| if (order == .array) {
        var sorted: std.ArrayList(Value) = .empty;
        for (order.array.items) |o| for (scenes.items) |s| if (eqlStr(str(o, "name"), str(s, "name"))) try sorted.append(arena, s);
        for (scenes.items) |s| if (!containsName(sorted.items, str(s, "name"))) try sorted.append(arena, s);
        scenes = sorted;
    };
    const current = str(root, "current_program_scene") orelse str(root, "current_scene");
    for (scenes.items) |obs_scene| {
        const scene_id = try p.addScene(str(obs_scene, "name") orelse "Scene");
        report.scenes += 1;
        if (eqlStr(current, str(obs_scene, "name"))) p.cfg.active_scene = scene_id;
        const items = if (field(obs_scene, "settings")) |st| field(st, "items") else null;
        const list = if (items) |i| (if (i == .array) i.array.items else &.{}) else &.{};
        for (list) |item_v| {
            const src = findSource(sources, item_v) orelse continue;
            switch (map(src, base)) {
                .audio => report.audio = true,
                .unsupported => report.skipped += 1,
                .visual => |m| {
                    const item = Item.parse(item_v);
                    const native = m.native orelse if (item.bounds_type != 0) item.bounds else base;
                    const r = item.rect(native);
                    const id = try p.addSource(scene_id, str(src, "name") orelse "Source", m.kind);
                    const s = p.source(scene_id, id).?;
                    s.x = @round(r[0] * sx);
                    s.y = @round(r[1] * sy);
                    s.w = @max(@round(r[2] * sx), 1);
                    s.h = @max(@round(r[3] * sy), 1);
                    s.crop = item.crop;
                    s.visible = if (item_v.object.get("visible")) |v| v != .bool or v.bool else true;
                    s.locked = if (item_v.object.get("locked")) |v| v == .bool and v.bool else false;
                    report.sources += 1;
                },
            }
        }
    }
    if (report.scenes == 0) return error.NoScenes;
    return report;
}

fn findSource(sources: []const Value, item: Value) ?Value {
    if (str(item, "source_uuid")) |u| for (sources) |s| if (eqlStr(str(s, "uuid"), u)) return s;
    if (str(item, "name")) |n| for (sources) |s| if (eqlStr(str(s, "name"), n)) return s;
    return null;
}

fn containsName(list: []const Value, name: ?[]const u8) bool {
    for (list) |s| if (eqlStr(str(s, "name"), name)) return true;
    return false;
}

fn eqlStr(a: ?[]const u8, b: ?[]const u8) bool {
    return a != null and b != null and std.mem.eql(u8, a.?, b.?);
}

fn eqlField(v: Value, key: []const u8, want: []const u8) bool {
    return eqlStr(str(v, key), want);
}

fn field(v: Value, key: []const u8) ?Value {
    return if (v == .object) v.object.get(key) else null;
}

fn str(v: Value, key: []const u8) ?[]const u8 {
    const f = field(v, key) orelse return null;
    return if (f == .string) f.string else null;
}

fn num(v: Value, key: []const u8) ?f32 {
    const f = field(v, key) orelse return null;
    return switch (f) {
        .integer => |i| @floatFromInt(i),
        .float => |x| @floatCast(x),
        else => null,
    };
}

fn uint(v: Value, key: []const u8) ?u64 {
    const f = field(v, key) orelse return null;
    return if (f == .integer and f.integer >= 0) @intCast(f.integer) else null;
}

fn flag(v: Value, key: []const u8) ?bool {
    const f = field(v, key) orelse return null;
    return if (f == .bool) f.bool else null;
}

fn pair(v: Value, key: []const u8) ?[2]f32 {
    const f = field(v, key) orelse return null;
    return .{ num(f, "x") orelse return null, num(f, "y") orelse return null };
}

test "an OBS collection becomes scenes and sources on myobs's canvas" {
    var p: Profile = .init(std.testing.allocator);
    defer p.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\{"current_program_scene":"Talk","scene_order":[{"name":"Talk"},{"name":"BRB"}],
        \\ "sources":[
        \\  {"name":"BRB","uuid":"s2","id":"scene","settings":{"items":[
        \\    {"name":"Bg","source_uuid":"c1","pos":{"x":0,"y":0},"scale":{"x":1,"y":1}}]}},
        \\  {"name":"Talk","uuid":"s1","id":"scene","settings":{"items":[
        \\    {"name":"Screen","source_uuid":"d1","pos":{"x":0,"y":0},"scale":{"x":1,"y":1}},
        \\    {"name":"Cam","source_uuid":"v1","pos":{"x":1280,"y":720},"align":10,"bounds_type":2,"bounds":{"x":640,"y":360},"crop_left":10},
        \\    {"name":"Title","source_uuid":"t1","pos":{"x":1280,"y":100},"align":0,"scale":{"x":1,"y":1},"visible":false},
        \\    {"name":"Mic","source_uuid":"m1"},
        \\    {"name":"Blur","source_uuid":"x1"}]}},
        \\  {"name":"Screen","uuid":"d1","id":"xshm_input","settings":{"show_cursor":false}},
        \\  {"name":"Cam","uuid":"v1","id":"dshow_input","settings":{"video_device_id":"HD Webcam:\\\\?\\usb#vid"}},
        \\  {"name":"Title","uuid":"t1","id":"text_ft2_source_v2","settings":{"text":"Hello","font":{"size":48},"color1":4278190335}},
        \\  {"name":"Bg","uuid":"c1","id":"color_source_v3","settings":{"color":4284896580,"width":2560,"height":1440}},
        \\  {"name":"Mic","uuid":"m1","id":"pulse_input_capture"},
        \\  {"name":"Blur","uuid":"x1","id":"some_plugin_source"}
        \\]}
    ;
    const r = try import(&p, arena.allocator(), json, .{ 2560, 1440 });
    try std.testing.expectEqual(@as(u32, 2), r.scenes);
    try std.testing.expectEqual(@as(u32, 4), r.sources);
    try std.testing.expectEqual(@as(u32, 1), r.skipped);
    try std.testing.expect(r.audio);
    const talk = p.activeScene().?;
    try std.testing.expectEqualStrings("Talk", talk.name);
    try std.testing.expectEqualStrings("Talk", p.cfg.scenes[0].name);
    const screen = talk.sources[0];
    try std.testing.expect(screen.kind == .display and !screen.kind.display.show_cursor);
    try std.testing.expectEqual(@as(f32, 1920), screen.w);
    // Bounds 640×360 bottom-right-aligned at (1280, 720) on 2560×1440: the
    // box's top-left at (640, 360). Cropped to 630×360, it is centred in it
    // (x 645), then scaled by 0.75 onto 1920×1080.
    const cam = talk.sources[1];
    try std.testing.expectEqualStrings("HD Webcam", cam.kind.camera.device_id);
    try std.testing.expectEqual(@as(f32, 484), cam.x);
    try std.testing.expectEqual(@as(f32, 270), cam.y);
    try std.testing.expectEqual(@as(f32, 473), cam.w);
    try std.testing.expectEqual(@as(f32, 10), cam.crop.left);
    const title = talk.sources[2];
    try std.testing.expectEqualStrings("Hello", title.kind.text.text);
    try std.testing.expectEqual(@as(u32, 0xFF0000), title.kind.text.rgb);
    try std.testing.expect(!title.visible);
    const bg = p.cfg.scenes[1].sources[0];
    try std.testing.expectEqual(@as(u32, 0x445566), bg.kind.color.rgb);
}
