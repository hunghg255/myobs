//! ffmpeg's audio inputs (microphone, system audio) and the meters'
//! branch, shared by the encoder and the idle monitor. Each input is
//! split: one copy to the mix, one downmixed and measured by `astats`,
//! whose peaks go to stderr for `levels.zig`.
const std = @import("std");
const t = @import("../config/types.zig");
const Args = @import("ffmpeg.zig").Args;
const Os = @import("ffmpeg.zig").Os;
const Channel = @import("levels.zig").Channel;

pub const Inputs = struct {
    /// ffmpeg's index of the first audio input.
    first: u32,
    /// The inputs' channels, in order.
    channels: [2]Channel = undefined,
    len: usize = 0,

    pub fn slice(in: *const Inputs) []const Channel {
        return in.channels[0..in.len];
    }
};

pub const Want = struct {
    audio: t.AudioSettings,
    os: Os,
    /// Test tones instead of the devices.
    fake: bool = false,
    /// Muted inputs kept, silenced by their volume: they can be unmuted
    /// while the encoder runs (`volume_control.zig`).
    keep_muted: bool = false,
};

/// Adds the live inputs: the microphone (PulseAudio, or DirectShow with
/// a device chosen) and system audio (PulseAudio's monitor, Linux only).
/// Disabled inputs are left out, muted ones too unless `keep_muted`.
pub fn addInputs(a: *Args, w: Want, first: u32) !Inputs {
    var in: Inputs = .{ .first = first };
    const au = w.audio;
    if (au.mic_enabled and (w.keep_muted or !au.mic_muted) and (w.fake or w.os == .linux or au.mic_device != null)) {
        if (w.fake) {
            try a.add(&.{ "-re", "-f", "lavfi", "-i", "sine=f=440:r=48000" });
        } else switch (w.os) {
            .linux => try a.add(&.{ "-f", "pulse", "-i", au.mic_device orelse "default" }),
            else => {
                try a.add(&.{ "-f", "dshow", "-i" });
                try a.fmt("audio={s}", .{au.mic_device.?});
            },
        }
        in.channels[in.len] = .mic;
        in.len += 1;
    }
    if (au.system_enabled and (w.keep_muted or !au.system_muted) and (w.fake or w.os == .linux)) {
        if (w.fake) {
            try a.add(&.{ "-re", "-f", "lavfi", "-i", "anoisesrc=a=0.05:r=48000" });
        } else try a.add(&.{ "-f", "pulse", "-i", "@DEFAULT_MONITOR@" });
        in.channels[in.len] = .system;
        in.len += 1;
    }
    return in;
}

/// The input's label for the mix: `[rN]` once split.
pub fn mixLabel(buf: []u8, in: Inputs, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "[r{d}]", .{in.first + i}) catch unreachable;
}

pub const Tail = enum {
    /// The measured stream ends in a sink (the encoder has other outputs).
    sink,
    /// It ends as `[meter]`, for an output of its own (the monitor).
    label,
};

/// Splits each input and measures one copy: `[N:a]asplit[rN][sN]`, then
/// the copies merged into one channel each, peaks every 50 ms.
pub fn meterFilter(f: *std.ArrayList(u8), arena: std.mem.Allocator, in: Inputs, tail: Tail) !void {
    for (0..in.len) |i| {
        const n = in.first + i;
        try f.print(arena, "[{d}:a]asplit=2[r{d}][s{d}];[s{d}]aresample=48000,aformat=channel_layouts=mono[m{d}];", .{ n, n, n, n, n });
    }
    for (0..in.len) |i| try f.print(arena, "[m{d}]", .{in.first + i});
    if (in.len > 1) try f.print(arena, "amerge=inputs={d},", .{in.len});
    // Two levels of escaping: the graph's, then the option's.
    try f.appendSlice(arena, "asetnsamples=n=2400,astats=metadata=1:reset=1:measure_perchannel=Peak_level:measure_overall=none,ametadata=mode=print:direct=1:file=pipe\\\\:2");
    try f.appendSlice(arena, if (tail == .sink) ",anullsink;" else "[meter]");
}

/// The idle monitor: the inputs measured, nothing encoded. Null when no
/// input is captured.
pub fn monitorArgs(a: *Args, path: []const u8, w: Want) !?Inputs {
    try a.add(&.{ path, "-hide_banner", "-loglevel", "error", "-nostdin" });
    const in = try addInputs(a, w, 0);
    if (in.len == 0) return null;
    var f: std.ArrayList(u8) = .empty;
    try meterFilter(&f, a.arena, in, .label);
    // The mix copies are not used: send them to a sink.
    for (0..in.len) |i| try f.print(a.arena, ";[r{d}]anullsink", .{in.first + i});
    try a.add(&.{ "-filter_complex", f.items, "-map", "[meter]", "-f", "null", "-" });
    return in;
}

test "the monitor measures both inputs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var a: Args = .{ .arena = arena.allocator() };
    const in = (try monitorArgs(&a, "ffmpeg", .{ .audio = .{}, .os = .linux })).?;
    try std.testing.expectEqualSlices(Channel, &.{ .mic, .system }, in.slice());
    const s = try std.mem.join(arena.allocator(), " ", a.list.items);
    try std.testing.expect(std.mem.indexOf(u8, s, "-f pulse -i default -f pulse -i @DEFAULT_MONITOR@") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "[m0][m1]amerge=inputs=2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "direct=1:file=pipe\\\\:2[meter]") != null);
    // Windows without a microphone chosen, and everything muted: nothing.
    var b: Args = .{ .arena = arena.allocator() };
    try std.testing.expect(try monitorArgs(&b, "ffmpeg", .{ .audio = .{}, .os = .windows }) == null);
    var c: Args = .{ .arena = arena.allocator() };
    try std.testing.expect(try monitorArgs(&c, "ffmpeg", .{ .audio = .{ .mic_muted = true, .system_muted = true }, .os = .linux }) == null);
}
