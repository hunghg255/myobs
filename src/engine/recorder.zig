//! A recording: the stream's packets, no second encode. FLV is written
//! here; MP4 goes through `ffmpeg -c copy` into fragmented MP4, which
//! stays playable if the machine stops mid-recording. After midulive's
//! `src/engine/recorder.rs`.
const std = @import("std");
const Io = std.Io;
const flv = @import("flv.zig");
const flv_reader = @import("flv_reader.zig");

pub const Format = enum { flv, mp4 };

pub fn formatOf(name: []const u8) Format {
    return if (std.ascii.endsWithIgnoreCase(name, ".mp4")) .mp4 else .flv;
}

pub const Recorder = struct {
    gpa: std.mem.Allocator,
    buf: []u8,
    w: Io.File.Writer,
    /// FLV: the file. MP4: ffmpeg, the FLV on its stdin.
    sink: union(enum) { file: Io.File, remux: std.process.Child },

    pub fn open(gpa: std.mem.Allocator, io: Io, dir: Io.Dir, name: []const u8, ffmpeg: []const u8) !Recorder {
        const buf = try gpa.alloc(u8, 256 * 1024);
        errdefer gpa.free(buf);
        var r: Recorder = switch (formatOf(name)) {
            .flv => blk: {
                const file = try dir.createFile(io, name, .{});
                break :blk .{ .gpa = gpa, .buf = buf, .w = file.writerStreaming(io, buf), .sink = .{ .file = file } };
            },
            .mp4 => blk: {
                var child = try std.process.spawn(io, .{
                    .argv = &.{
                        ffmpeg,       "-hide_banner", "-loglevel", "error", "-nostdin", "-f", "flv", "-i", "pipe:0",
                        "-c",         "copy",         "-movflags", "+frag_keyframe+empty_moov+default_base_moof",
                        "-f",         "mp4",          "-y",        name,
                    },
                    .cwd = .{ .dir = dir },
                    .stdin = .pipe,
                    .stdout = .ignore,
                    .stderr = .ignore,
                    .create_no_window = true,
                });
                break :blk .{ .gpa = gpa, .buf = buf, .w = child.stdin.?.writerStreaming(io, buf), .sink = .{ .remux = child } };
            },
        };
        errdefer r.close(io);
        try (flv_reader.Writer{ .out = &r.w.interface }).header(true, true);
        return r;
    }

    pub fn write(r: *Recorder, pkt: flv.MediaPacket) !void {
        // A file's metadata has no `@setDataFrame`: skip that first string.
        var data = pkt.data;
        if (pkt.kind == .script and data.len > 16 and std.mem.eql(u8, data[3..16], "@setDataFrame")) data = data[16..];
        try (flv_reader.Writer{ .out = &r.w.interface }).tag(pkt.kind, pkt.ts_ms, data);
    }

    /// Finishes the file: for MP4, ffmpeg writes what it holds and exits.
    pub fn close(r: *Recorder, io: Io) void {
        r.w.interface.flush() catch {};
        switch (r.sink) {
            .file => |f| f.close(io),
            .remux => |*child| {
                child.stdin.?.close(io);
                child.stdin = null;
                _ = child.wait(io) catch {};
            },
        }
        r.gpa.free(r.buf);
    }
};
