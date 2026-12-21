//! The meters while nothing is live: an ffmpeg that only measures the
//! audio inputs. It stops before the pipeline opens the devices (a
//! DirectShow microphone takes one reader) and starts again after, and
//! restarts when the inputs change.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const ffmpeg = @import("ffmpeg.zig");
const audio_args = @import("audio_args.zig");
const levels = @import("levels.zig");

pub const Monitor = struct {
    gpa: std.mem.Allocator,
    io: Io,
    child: ?std.process.Child = null,
    thread: ?std.Thread = null,
    inputs: audio_args.Inputs = .{ .first = 0 },
    /// What the running process captures, to restart on a change.
    key: u64 = 0,
    /// A start that failed is not retried until the inputs change.
    failed_key: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, io: Io) Monitor {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(m: *Monitor) void {
        m.stop();
    }

    pub fn running(m: *const Monitor) bool {
        return m.child != null;
    }

    /// Runs a monitor for `audio`, unless one already does.
    pub fn ensure(m: *Monitor, path: []const u8, audio: t.AudioSettings, fake: bool, into: *levels.Levels) void {
        const key = keyOf(audio, fake);
        if (m.child != null and key == m.key) return;
        if (key == m.failed_key) return;
        m.stop();
        m.start(path, audio, fake, into) catch {
            m.failed_key = key;
            return;
        };
        m.key = key;
        m.failed_key = 0;
    }

    fn start(m: *Monitor, path: []const u8, audio: t.AudioSettings, fake: bool, into: *levels.Levels) !void {
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        var args: ffmpeg.Args = .{ .arena = arena.allocator() };
        m.inputs = try audio_args.monitorArgs(&args, path, .{ .audio = audio, .os = ffmpeg.Os.native(), .fake = fake }) orelse return error.NoInputs;
        m.child = try std.process.spawn(m.io, .{
            .argv = args.list.items,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .pipe,
            .create_no_window = true,
        });
        errdefer m.stop();
        m.thread = try std.Thread.spawn(.{}, run, .{ m, into });
    }

    fn run(m: *Monitor, into: *levels.Levels) void {
        const file = m.child.?.stderr orelse return;
        levels.pump(m.io, file, .{ .levels = into, .map = m.inputs.slice() });
    }

    pub fn stop(m: *Monitor) void {
        if (m.child) |*c| {
            if (@import("builtin").os.tag != .windows) if (c.id) |pid| std.posix.kill(pid, .KILL) catch {};
            c.kill(m.io);
        }
        if (m.thread) |th| th.join();
        m.child = null;
        m.thread = null;
        m.key = 0;
    }
};

fn keyOf(audio: t.AudioSettings, fake: bool) u64 {
    var h = std.hash.Wyhash.init(@intFromBool(fake));
    h.update(std.mem.asBytes(&[_]bool{ audio.mic_enabled, audio.mic_muted, audio.system_enabled, audio.system_muted }));
    h.update(audio.mic_device orelse "");
    return h.final() | 1;
}

test "measures test tones and stops" {
    const backend_ffmpeg = "ffmpeg";
    const io = std.testing.io;
    if (!ffmpeg.available(std.testing.allocator, io, backend_ffmpeg)) return error.SkipZigTest;
    var lv: levels.Levels = .{};
    var m: Monitor = .init(std.testing.allocator, io);
    defer m.deinit();
    m.ensure(backend_ffmpeg, .{}, true, &lv);
    try std.testing.expect(m.running());
    var tries: usize = 0;
    while (tries < 300 and !(lv.get(.mic, levels.nowMs(io)) > -30 and lv.get(.system, levels.nowMs(io)) > -50)) : (tries += 1)
        try Io.sleep(io, .fromMilliseconds(10), .awake);
    // A 440 Hz sine at full scale peaks near −18 dB in ffmpeg's `sine`.
    try std.testing.expect(lv.get(.mic, levels.nowMs(io)) > -30);
    try std.testing.expect(lv.get(.system, levels.nowMs(io)) > -50);
    const key = m.key;
    m.ensure(backend_ffmpeg, .{}, true, &lv);
    try std.testing.expectEqual(key, m.key);
    m.ensure(backend_ffmpeg, .{ .system_muted = true }, true, &lv);
    try std.testing.expect(m.key != key);
    m.stop();
    try std.testing.expect(!m.running());
}
