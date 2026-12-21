//! Compositor speed, new against the reference: `zig build bench`.
const std = @import("std");
const c = @import("e").compositor;
const ref = @import("e").ref;
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const cw = 1920;
    const ch = 1080;
    const dst = try gpa.alloc(u8, cw * ch * 4);
    var screen = try c.Slot.init(gpa, cw, ch);
    var cam = try c.Slot.init(gpa, 540, 304);
    var logo = try c.Slot.init(gpa, 200, 200);
    const f1 = try gpa.alloc(u8, screen.pixels.len);
    @memset(f1, 255);
    screen.publish(io, f1);
    const f2 = try gpa.alloc(u8, cam.pixels.len);
    @memset(f2, 200);
    for (0..f2.len / 4) |i| f2[i * 4 + 3] = 255;
    cam.publish(io, f2);
    const f3 = try gpa.alloc(u8, logo.pixels.len);
    @memset(f3, 128);
    logo.publish(io, f3);
    const layers = [_]c.Layer{
        .{ .x = 0, .y = 0, .w = cw, .h = ch, .fill = 0x101010 },
        .{ .x = 0, .y = 0, .w = cw, .h = ch, .slot = &screen },
        .{ .x = 1340, .y = 740, .w = 540, .h = 304, .slot = &cam },
        .{ .x = 40, .y = 40, .w = 200, .h = 200, .slot = &logo, .opacity = 0.8 },
    };
    inline for (.{ "new", "ref" }) |name| {
        const t0 = std.Io.Clock.awake.now(io).nanoseconds;
        for (0..100) |_| {
            if (comptime std.mem.eql(u8, name, "new")) c.compose(io, dst, cw, ch, &layers) else ref.compose(io, dst, cw, ch, &layers);
        }
        const t1 = std.Io.Clock.awake.now(io).nanoseconds;
        std.debug.print("{s}: {d:.2} ms/frame\n", .{ name, @as(f64, @floatFromInt(t1 - t0)) / 100e6 });
    }
}
