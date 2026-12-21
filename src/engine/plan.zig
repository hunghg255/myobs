//! What the pipeline composites: the active scene's visible sources on a
//! canvas, in whole pixels, back to front.
const std = @import("std");
const t = @import("../config/types.zig");
const geo = @import("../config/geometry.zig");

pub const Source = struct {
    id: u64,
    kind: t.SourceKind,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    opacity: f32,
    crop: t.Crop,
};

pub const Plan = struct {
    width: u32,
    height: u32,
    fps: u32,
    /// Its strings are the profile's: use the plan before the profile changes.
    sources: []const Source,

    pub fn build(gpa: std.mem.Allocator, cfg: t.Config, scene: ?*const t.Scene, canvas: t.Canvas) !Plan {
        const size = geo.canvasSize(cfg, canvas);
        var list: std.ArrayList(Source) = .empty;
        errdefer list.deinit(gpa);
        if (scene) |sc| for (sc.sources) |s| {
            const l = geo.sourceLayout(s, canvas, cfg);
            const r: geo.Rect = .{ .x = l.x, .y = l.y, .w = l.w, .h = l.h };
            if (!(l.visible and s.visible) or r.w < 1 or r.h < 1 or s.opacity <= 0) continue;
            // Even sizes: ffmpeg's scalers and encoders want them.
            const w: u32 = @intFromFloat(@max(2, @round(r.w / 2) * 2));
            const h: u32 = @intFromFloat(@max(2, @round(r.h / 2) * 2));
            if (w > 8192 or h > 8192) continue;
            try list.append(gpa, .{
                .id = s.id,
                .kind = s.kind,
                .x = @intFromFloat(@round(r.x)),
                .y = @intFromFloat(@round(r.y)),
                .w = w,
                .h = h,
                .opacity = s.opacity,
                .crop = l.crop,
            });
        };
        return .{ .width = size[0], .height = size[1], .fps = @max(cfg.video.fps, 1), .sources = try list.toOwnedSlice(gpa) };
    }

    /// The settings a canvas encodes with: the vertical one has its own
    /// bitrate.
    pub fn settings(cfg: t.Config, canvas: t.Canvas) t.Config {
        var c = cfg;
        if (canvas == .vertical) c.output.video_bitrate_kbps = cfg.vertical.bitrate_kbps;
        return c;
    }

    pub fn deinit(p: Plan, gpa: std.mem.Allocator) void {
        gpa.free(p.sources);
    }
};

test "a plan keeps visible sources in pixels" {
    const gpa = std.testing.allocator;
    var sources = [_]t.Source{
        .{ .id = 1, .w = 1920, .h = 1080 },
        .{ .id = 2, .x = 10.4, .y = 20.6, .w = 101, .h = 51, .visible = false },
        .{ .id = 3, .x = 10.4, .y = 20.6, .w = 101, .h = 51 },
    };
    const scene: t.Scene = .{ .sources = &sources };
    const p = try Plan.build(gpa, .{}, &scene, .main);
    defer p.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), p.sources.len);
    try std.testing.expectEqual(@as(i32, 21), p.sources[1].y);
    try std.testing.expectEqual(@as(u32, 102), p.sources[1].w);
    try std.testing.expectEqual(@as(u32, 1920), p.width);
}

test "the vertical canvas fits the main layout or uses its own" {
    const gpa = std.testing.allocator;
    var sources = [_]t.Source{
        .{ .id = 1, .w = 1920, .h = 1080 },
        .{ .id = 2, .w = 100, .h = 100, .vertical = .{ .x = 0, .y = 0, .w = 1080, .h = 1920, .crop = .{ .left = 0.25 } } },
    };
    const scene: t.Scene = .{ .sources = &sources };
    var cfg: t.Config = .{};
    cfg.vertical.enabled = true;
    const p = try Plan.build(gpa, cfg, &scene, .vertical);
    defer p.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1080), p.width);
    try std.testing.expectEqual(@as(u32, 1920), p.height);
    // 1920×1080 fitted into 1080 wide: 1080×608, centred.
    try std.testing.expectEqual(@as(u32, 1080), p.sources[0].w);
    try std.testing.expectEqual(@as(i32, 656), p.sources[0].y);
    try std.testing.expectEqual(@as(f32, 0.25), p.sources[1].crop.left);
    try std.testing.expectEqual(@as(u32, 1920), p.sources[1].h);
}
