//! A source read by an ffmpeg process: frames of its box's size, kept in
//! a slot for the compositor. Stills (images, text) read one frame.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const ffmpeg = @import("ffmpeg.zig");
const Slot = @import("compositor.zig").Slot;

pub const Capture = struct {
    gpa: std.mem.Allocator,
    io: Io,
    id: u64,
    tag: t.SourceKind.Tag,
    slot: Slot,
    child: std.process.Child,
    thread: std.Thread,
    stop: std.atomic.Value(bool) = .init(false),

    /// Starts reading `kind` at `w`×`h`; null when ffmpeg cannot read it here.
    pub fn start(gpa: std.mem.Allocator, io: Io, path: []const u8, id: u64, kind: t.SourceKind, w: u32, h: u32, fps: u32, crop: t.Crop, fake: bool) !?*Capture {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var args: ffmpeg.Args = .{ .arena = arena.allocator() };
        if (!try ffmpeg.captureArgs(&args, ffmpeg.Os.native(), path, kind, w, h, fps, crop, fake)) return null;
        const c = try gpa.create(Capture);
        errdefer gpa.destroy(c);
        c.* = .{
            .gpa = gpa,
            .io = io,
            .id = id,
            .tag = kind,
            .slot = try Slot.init(gpa, w, h),
            .child = undefined,
            .thread = undefined,
        };
        errdefer c.slot.deinit(gpa);
        c.child = try std.process.spawn(io, .{
            .argv = args.list.items,
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
            .create_no_window = true,
        });
        errdefer c.child.kill(io);
        c.thread = try std.Thread.spawn(.{}, run, .{c});
        return c;
    }

    fn run(c: *Capture) void {
        const frame = c.gpa.alloc(u8, c.slot.pixels.len) catch return;
        defer c.gpa.free(frame);
        var buf: [64 * 1024]u8 = undefined;
        var r = c.child.stdout.?.readerStreaming(c.io, &buf);
        while (!c.stop.load(.acquire)) {
            r.interface.readSliceAll(frame) catch return;
            c.slot.publish(c.io, frame);
        }
    }

    pub fn destroy(c: *Capture) void {
        c.stop.store(true, .release);
        // At once: ffmpeg finishing on SIGTERM can block on a pipe that
        // nobody reads any more.
        if (@import("builtin").os.tag != .windows) if (c.child.id) |pid| std.posix.kill(pid, .KILL) catch {};
        c.child.kill(c.io);
        c.thread.join();
        c.slot.deinit(c.gpa);
        c.gpa.destroy(c);
    }
};
