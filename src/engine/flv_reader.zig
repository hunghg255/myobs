//! Reads an FLV stream (ffmpeg's output) tag by tag, as media packets.
const std = @import("std");
const flv = @import("flv.zig");

pub const Tag = struct {
    kind: flv.PacketKind,
    ts_ms: u32,
    /// Owned by the caller (the reader's allocator).
    data: []u8,

    pub fn packet(t: Tag) flv.MediaPacket {
        const d = t.data;
        return switch (t.kind) {
            .video => .{
                .kind = .video,
                .ts_ms = t.ts_ms,
                .data = d,
                .keyframe = d.len > 0 and d[0] >> 4 == 1,
                // AVC: packet type 0; Enhanced RTMP: ex-header with packet type 0.
                .header = d.len > 1 and ((d[0] & 0x80 == 0 and d[1] == 0) or (d[0] & 0x80 != 0 and d[0] & 0x0F == 0)),
            },
            .audio => .{ .kind = .audio, .ts_ms = t.ts_ms, .data = d, .header = d.len > 1 and d[1] == 0 },
            .script => .{ .kind = .script, .ts_ms = t.ts_ms, .data = d, .header = true },
        };
    }
};

pub const Error = error{ NotFlv, BadTag, OutOfMemory, ReadFailed };

pub const Reader = struct {
    gpa: std.mem.Allocator,
    in: *std.Io.Reader,
    started: bool = false,

    /// The next tag, or null at the end of the stream.
    pub fn next(r: *Reader) Error!?Tag {
        if (!r.started) {
            const head = r.in.takeArray(13) catch |e| return endOr(e);
            if (!std.mem.eql(u8, head[0..3], "FLV")) return error.NotFlv;
            const skip = std.mem.readInt(u32, head[5..9], .big);
            if (skip > 9) _ = r.in.take(skip - 9) catch |e| return endOr(e);
            r.started = true;
        }
        while (true) {
            const h = r.in.takeArray(11) catch |e| return endOr(e);
            const size = std.mem.readInt(u24, h[1..4], .big);
            const ts = @as(u32, std.mem.readInt(u24, h[4..7], .big)) | (@as(u32, h[7]) << 24);
            const data = try r.gpa.alloc(u8, size);
            errdefer r.gpa.free(data);
            r.in.readSliceAll(data) catch |e| return endOr(e);
            _ = r.in.takeArray(4) catch |e| return endOr(e); // previous tag size
            const kind: flv.PacketKind = switch (h[0] & 0x1F) {
                8 => .audio,
                9 => .video,
                18 => .script,
                else => {
                    r.gpa.free(data);
                    continue;
                },
            };
            return .{ .kind = kind, .ts_ms = ts, .data = data };
        }
    }

    fn endOr(e: std.Io.Reader.Error) Error!?Tag {
        return switch (e) {
            error.EndOfStream => null,
            error.ReadFailed => error.ReadFailed,
        };
    }
};

/// Writes FLV: what recordings are.
pub const Writer = struct {
    out: *std.Io.Writer,

    pub fn header(w: Writer, audio: bool, video: bool) !void {
        const flags: u8 = (if (audio) @as(u8, 4) else 0) | (if (video) @as(u8, 1) else 0);
        try w.out.writeAll(&.{ 'F', 'L', 'V', 1, flags, 0, 0, 0, 9, 0, 0, 0, 0 });
    }

    pub fn tag(w: Writer, kind: flv.PacketKind, ts_ms: u32, data: []const u8) !void {
        var h: [11]u8 = undefined;
        h[0] = kind.tagType();
        std.mem.writeInt(u24, h[1..4], @intCast(data.len), .big);
        std.mem.writeInt(u24, h[4..7], @truncate(ts_ms), .big);
        h[7] = @truncate(ts_ms >> 24);
        @memset(h[8..11], 0);
        try w.out.writeAll(&h);
        try w.out.writeAll(data);
        var prev: [4]u8 = undefined;
        std.mem.writeInt(u32, &prev, @intCast(data.len + 11), .big);
        try w.out.writeAll(&prev);
    }
};

const testing = std.testing;

test "FLV written and read back" {
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buf.deinit();
    const w: Writer = .{ .out = &buf.writer };
    try w.header(true, true);
    try w.tag(.video, 0, &.{ 0x17, 0, 0, 0, 0, 1, 2 });
    try w.tag(.audio, 0, &.{ 0xAF, 0, 0x11, 0x90 });
    try w.tag(.video, 0x0100_0040, &.{ 0x27, 1, 0, 0, 0, 9 });
    var in: std.Io.Reader = .fixed(buf.written());
    var r: Reader = .{ .gpa = testing.allocator, .in = &in };
    const t1 = (try r.next()).?;
    defer testing.allocator.free(t1.data);
    const p1 = t1.packet();
    try testing.expect(p1.header and p1.keyframe);
    const t2 = (try r.next()).?;
    defer testing.allocator.free(t2.data);
    try testing.expect(t2.packet().header);
    const t3 = (try r.next()).?;
    defer testing.allocator.free(t3.data);
    try testing.expectEqual(@as(u32, 0x0100_0040), t3.ts_ms);
    try testing.expect(!t3.packet().keyframe and !t3.packet().header);
    try testing.expect(try r.next() == null);
}
