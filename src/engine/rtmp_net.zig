//! A connection to an RTMP server: TCP, with TLS for `rtmps://`, and the
//! publisher of `rtmp.zig` over it.
const std = @import("std");
const Io = std.Io;
const tls = std.crypto.tls;
const rtmp = @import("rtmp.zig");
const chunk = @import("rtmp_chunk.zig");

const socket_buf_len = 16 * 1024;
const tls_buf_len = tls.Client.min_buffer_len;

pub const Connection = struct {
    gpa: std.mem.Allocator,
    io: Io,
    stream: Io.net.Stream,
    stream_reader: Io.net.Stream.Reader,
    stream_writer: Io.net.Stream.Writer,
    tls_client: ?tls.Client = null,
    ca: Ca = .{},
    socket_read: [socket_buf_len]u8 = undefined,
    socket_write: [socket_buf_len]u8 = undefined,
    tls_read: [tls_buf_len]u8 = undefined,
    tls_write: [tls_buf_len]u8 = undefined,
    client: rtmp.Client = undefined,
    tc_buf: [512]u8 = undefined,

    const Ca = struct {
        bundle: std.crypto.Certificate.Bundle = .empty,
        lock: Io.RwLock = .init,
    };

    pub fn reader(c: *Connection) *Io.Reader {
        return if (c.tls_client) |*t| &t.reader else &c.stream_reader.interface;
    }

    pub fn writer(c: *Connection) *Io.Writer {
        return if (c.tls_client) |*t| &t.writer else &c.stream_writer.interface;
    }

    /// Connects to `server` and publishes `key`. The caller destroys it.
    pub fn open(gpa: std.mem.Allocator, io: Io, server: []const u8, key: []const u8, hevc: bool) !*Connection {
        const c = try gpa.create(Connection);
        errdefer gpa.destroy(c);
        const url = try chunk.parseUrl(server, &c.tc_buf);
        const host = try Io.net.HostName.init(url.host);
        const stream = try host.connect(io, url.port, .{ .mode = .stream });
        errdefer stream.close(io);
        c.* = .{
            .gpa = gpa,
            .io = io,
            .stream = stream,
            .stream_reader = undefined,
            .stream_writer = undefined,
        };
        c.stream_reader = stream.reader(io, &c.socket_read);
        c.stream_writer = stream.writer(io, &c.socket_write);
        errdefer c.ca.bundle.deinit(gpa);
        if (url.tls) {
            const now = Io.Clock.real.now(io);
            try c.ca.bundle.rescan(gpa, io, now);
            var entropy: [tls.Client.Options.entropy_len]u8 = undefined;
            io.random(&entropy);
            c.tls_client = try tls.Client.init(&c.stream_reader.interface, &c.stream_writer.interface, .{
                .host = .{ .explicit = url.host },
                .ca = .{ .bundle = .{ .gpa = gpa, .io = io, .lock = &c.ca.lock, .bundle = &c.ca.bundle } },
                .read_buffer = &c.tls_read,
                .write_buffer = &c.tls_write,
                .entropy = &entropy,
                .realtime_now = now,
            });
        }
        c.client = .init(gpa, c.reader(), c.writer());
        errdefer c.client.deinit();
        var seed: [8]u8 = undefined;
        io.random(&seed);
        try c.client.publish(url, key, hevc, std.mem.readInt(u64, &seed, .little));
        return c;
    }

    /// Closes the stream (best effort) and frees the connection.
    pub fn destroy(c: *Connection) void {
        c.client.close();
        if (c.tls_client) |*t| {
            t.end() catch {};
            c.stream_writer.interface.flush() catch {};
        }
        c.client.deinit();
        c.stream.close(c.io);
        c.ca.bundle.deinit(c.gpa);
        c.gpa.destroy(c);
    }
};

test "publishes to a server on the loopback" {
    const io = std.testing.io;
    const amf = @import("amf.zig");
    const a = std.testing.allocator;
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const port = server.socket.address.getPort();

    const Peer = struct {
        fn run(s: *Io.net.Server, pio: Io) !void {
            const conn = try s.accept(pio);
            defer conn.close(pio);
            var rb: [8192]u8 = undefined;
            var wb: [8192]u8 = undefined;
            var r = conn.reader(pio, &rb);
            var w = conn.writer(pio, &wb);
            _ = try r.interface.take(1537);
            try w.interface.writeByte(3);
            try w.interface.splatByteAll(0, 3072);
            try w.interface.flush();
            _ = try r.interface.take(1536);
            const answers = [_][]const amf.Value{
                &.{ .str("_result"), .num(1), .null, .null },
                &.{ .str("_result"), .num(4), .null, .num(1) },
                &.{ .str("onStatus"), .num(0), .null, .{ .object = &.{.{ .key = "code", .value = .str("NetStream.Publish.Start") }} } },
            };
            for (answers) |v| {
                const body = try amf.encodeAll(std.testing.allocator, v);
                defer std.testing.allocator.free(body);
                try chunk.writeChunks(&w.interface, 3, 20, 0, 0, body, 128);
            }
            try w.interface.flush();
            // Read until the client hangs up.
            while (true) {
                r.interface.fill(1) catch break;
                r.interface.tossBuffered();
            }
        }
    };
    var peer = try io.concurrent(Peer.run, .{ &server, io });
    defer _ = peer.cancel(io) catch {};

    var url_buf: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "rtmp://127.0.0.1:{d}/live", .{port});
    const c = try Connection.open(a, io, url, "key", false);
    try std.testing.expectEqual(@as(u32, 1), c.client.stream_id);
    c.destroy();
    try peer.await(io);
}
