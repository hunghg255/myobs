//! A tiny RTMP server that takes one publisher and counts what it sends:
//! for tests and `--selftest`, in place of YouTube or Twitch.
const std = @import("std");
const Io = std.Io;
const amf = @import("amf.zig");
const chunk = @import("rtmp_chunk.zig");

pub const Counts = struct {
    video: std.atomic.Value(u32) = .init(0),
    keyframes: std.atomic.Value(u32) = .init(0),
    audio: std.atomic.Value(u32) = .init(0),
    metadata: std.atomic.Value(u32) = .init(0),
    /// The key the publisher used, once it published.
    published: std.atomic.Value(bool) = .init(false),
    last_video_ts: std.atomic.Value(u32) = .init(0),
    /// The size the last metadata gave.
    width: std.atomic.Value(u32) = .init(0),
    height: std.atomic.Value(u32) = .init(0),
};

pub const Server = struct {
    server: Io.net.Server,
    counts: Counts = .{},

    pub fn listen(io: Io) !Server {
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .server = try addr.listen(io, .{ .reuse_address = true }) };
    }

    pub fn port(s: *const Server) u16 {
        return s.server.socket.address.getPort();
    }

    pub fn deinit(s: *Server, io: Io) void {
        s.server.deinit(io);
    }

    /// Serves one publisher until it hangs up.
    pub fn serveOne(s: *Server, gpa: std.mem.Allocator, io: Io) !void {
        const conn = try s.server.accept(io);
        defer conn.close(io);
        var rb: [16384]u8 = undefined;
        var wb: [4096]u8 = undefined;
        var r = conn.reader(io, &rb);
        var w = conn.writer(io, &wb);
        const in = &r.interface;
        const out = &w.interface;
        _ = try in.take(1537);
        try out.writeByte(3);
        try out.splatByteAll(0, 3072);
        try out.flush();
        _ = try in.take(1536);
        var reader = chunk.ChunkReader.init(gpa);
        defer reader.deinit();
        while (true) {
            in.fill(1) catch return;
            try reader.feed(in.buffered());
            in.tossBuffered();
            while (try reader.next()) |m| {
                defer gpa.free(m.payload);
                try s.handle(gpa, out, m);
            }
            try out.flush();
        }
    }

    fn handle(s: *Server, gpa: std.mem.Allocator, out: *Io.Writer, m: chunk.Message) !void {
        switch (m.type_id) {
            9 => {
                _ = s.counts.video.fetchAdd(1, .monotonic);
                // A keyframe, not the sequence header (AVC packet type 0).
                if (m.payload.len > 1 and m.payload[0] >> 4 == 1 and m.payload[1] != 0) _ = s.counts.keyframes.fetchAdd(1, .monotonic);
                s.counts.last_video_ts.store(m.timestamp, .monotonic);
            },
            8 => _ = s.counts.audio.fetchAdd(1, .monotonic),
            18 => {
                _ = s.counts.metadata.fetchAdd(1, .monotonic);
                var arena: std.heap.ArenaAllocator = .init(gpa);
                defer arena.deinit();
                const values = try amf.decodeAll(arena.allocator(), m.payload);
                for (values) |v| if (v.get("width")) |w| {
                    s.counts.width.store(@intFromFloat(w.asF64() orelse 0), .release);
                    s.counts.height.store(@intFromFloat((v.get("height") orelse w).asF64() orelse 0), .release);
                };
            },
            20 => {
                var arena: std.heap.ArenaAllocator = .init(gpa);
                defer arena.deinit();
                const cmd = try amf.decodeAll(arena.allocator(), m.payload);
                if (cmd.len < 2) return;
                const name = cmd[0].asStr() orelse return;
                const txn = cmd[1];
                if (std.mem.eql(u8, name, "connect")) {
                    try reply(gpa, out, 0, &.{ .str("_result"), txn, .null, .{ .object = &.{.{ .key = "code", .value = .str("NetConnection.Connect.Success") }} } });
                } else if (std.mem.eql(u8, name, "createStream")) {
                    try reply(gpa, out, 0, &.{ .str("_result"), txn, .null, .num(1) });
                } else if (std.mem.eql(u8, name, "publish")) {
                    s.counts.published.store(true, .release);
                    try reply(gpa, out, 1, &.{ .str("onStatus"), .num(0), .null, .{ .object = &.{
                        .{ .key = "level", .value = .str("status") },
                        .{ .key = "code", .value = .str("NetStream.Publish.Start") },
                    } } });
                }
            },
            else => {},
        }
    }
};

fn reply(gpa: std.mem.Allocator, out: *Io.Writer, stream_id: u32, values: []const amf.Value) !void {
    const body = try amf.encodeAll(gpa, values);
    defer gpa.free(body);
    try chunk.writeChunks(out, 3, 20, stream_id, 0, body, 128);
}
