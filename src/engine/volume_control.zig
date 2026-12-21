//! Changes the running encoder's volumes: a thread sends the latest
//! gains to its `azmq` filter (`zmq.zig`), so the UI never waits on
//! ffmpeg, which answers at its next audio frame. A drag sends only the
//! value it ends on, plus the ones met while a request was out.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const zmq = @import("zmq.zig");
const Channel = @import("levels.zig").Channel;

/// The gain each channel's `volume@<channel>` filter applies.
pub const Gains = [2]f32;

pub fn gains(a: t.AudioSettings) Gains {
    return .{
        if (a.mic_muted) 0 else a.mic_volume,
        if (a.system_muted) 0 else a.system_volume,
    };
}

pub const Control = struct {
    io: Io,
    port: u16,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    want: Gains,
    sent: Gains,
    /// The channels the encoder has: commands to others fail.
    has: [2]bool,
    stop: bool = false,
    thread: ?std.Thread = null,
    /// Requests ffmpeg refused or never answered, for the tests.
    failures: std.atomic.Value(u32) = .init(0),

    /// `start` gains are those the encoder's graph begins with.
    pub fn init(io: Io, port: u16, start: Gains, has: [2]bool) Control {
        return .{ .io = io, .port = port, .want = start, .sent = start, .has = has };
    }

    pub fn spawn(c: *Control) !void {
        c.thread = try std.Thread.spawn(.{}, run, .{c});
    }

    pub fn set(c: *Control, g: Gains) void {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        if (std.mem.eql(f32, &c.want, &g)) return;
        c.want = g;
        c.cond.signal(c.io);
    }

    pub fn deinit(c: *Control) void {
        c.mutex.lockUncancelable(c.io);
        c.stop = true;
        c.cond.signal(c.io);
        c.mutex.unlock(c.io);
        if (c.thread) |th| th.join();
        c.thread = null;
    }

    fn run(c: *Control) void {
        c.mutex.lockUncancelable(c.io);
        defer c.mutex.unlock(c.io);
        while (!c.stop) {
            const i = c.pending() orelse {
                c.cond.waitUncancelable(c.io, &c.mutex);
                continue;
            };
            const g = c.want[i];
            c.mutex.unlock(c.io);
            const ok = send(c.io, c.port, @enumFromInt(i), g);
            if (!ok) {
                _ = c.failures.fetchAdd(1, .monotonic);
                // ffmpeg may not listen yet: try again shortly.
                Io.sleep(c.io, .fromMilliseconds(100), .awake) catch {};
            }
            c.mutex.lockUncancelable(c.io);
            if (ok) c.sent[i] = g;
        }
    }

    /// A channel whose wanted gain is not the one sent.
    fn pending(c: *const Control) ?usize {
        for (c.want, c.sent, c.has, 0..) |w, s, h, i| if (h and w != s) return i;
        return null;
    }
};

fn send(io: Io, port: u16, ch: Channel, g: f32) bool {
    var buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "volume@{t} volume {d:.3}", .{ ch, g }) catch return false;
    var reply: [128]u8 = undefined;
    _ = zmq.request(io, port, msg, &reply) catch return false;
    return true;
}

test "gains: muted is silence" {
    try std.testing.expectEqualSlices(f32, &.{ 0, 0.5 }, &gains(.{ .mic_muted = true, .system_volume = 0.5 }));
}
