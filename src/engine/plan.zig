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
            const r, const visible = geo.sourceRect(s, canvas, cfg);
            if (!visible or r.w < 1 or r.h < 1 or s.opacity <= 0) continue;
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
                .crop = s.crop,
            });
        };
        return .{ .width = size[0], .height = size[1], .fps = @max(cfg.video.fps, 1), .sources = try list.toOwnedSlice(gpa) };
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
