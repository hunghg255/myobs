//! A loopback HTTP server for tests: canned replies by method and path
//! prefix, and a log of what the client sent. Each reply closes the
//! connection.
const std = @import("std");
const Io = std.Io;

pub const Route = struct {
    method: []const u8 = "GET",
    /// Matches when the request target starts with it.
    path: []const u8,
    status: u16 = 200,
    body: []const u8 = "",
    /// Answered once, then skipped (a poll that changes its answer).
    once: bool = false,
};

pub const Fake = struct {
    gpa: std.mem.Allocator,
    io: Io,
    server: Io.net.Server,
    port: u16,
    routes: []const Route,
    used: [32]bool = @splat(false),
    mutex: Io.Mutex = .init,
    /// "METHOD target\nbody" of each request.
    log: std.ArrayList([]u8) = .empty,
    task: Io.Future(void) = undefined,

    pub fn start(gpa: std.mem.Allocator, io: Io, routes: []const Route) !*Fake {
        const f = try gpa.create(Fake);
        errdefer gpa.destroy(f);
        const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const server = try addr.listen(io, .{ .reuse_address = true });
        f.* = .{ .gpa = gpa, .io = io, .server = server, .port = server.socket.address.getPort(), .routes = routes };
        f.task = try io.concurrent(serve, .{f});
        return f;
    }

    pub fn stop(f: *Fake) void {
        f.task.cancel(f.io);
        f.server.deinit(f.io);
        for (f.log.items) |l| f.gpa.free(l);
        f.log.deinit(f.gpa);
        f.gpa.destroy(f);
    }

    /// `http://127.0.0.1:PORT` + `path`.
    pub fn url(f: *Fake, buf: []u8, path: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}{s}", .{ f.port, path }) catch unreachable;
    }

    /// The `i`-th request seen, or "".
    pub fn request(f: *Fake, i: usize) []const u8 {
        f.mutex.lockUncancelable(f.io);
        defer f.mutex.unlock(f.io);
        return if (i < f.log.items.len) f.log.items[i] else "";
    }

    pub fn count(f: *Fake) usize {
        f.mutex.lockUncancelable(f.io);
        defer f.mutex.unlock(f.io);
        return f.log.items.len;
    }

    fn serve(f: *Fake) void {
        while (true) {
            const conn = f.server.accept(f.io) catch return;
            f.answer(conn) catch {};
            conn.close(f.io);
        }
    }

    fn answer(f: *Fake, conn: Io.net.Stream) !void {
        var rb: [16 * 1024]u8 = undefined;
        var wb: [16 * 1024]u8 = undefined;
        var r = conn.reader(f.io, &rb);
        var w = conn.writer(f.io, &wb);
        const line = try r.interface.takeDelimiterInclusive('\n');
        var parts = std.mem.tokenizeAny(u8, line, " \r\n");
        const method = parts.next() orelse return;
        const target = parts.next() orelse return;
        var head = try std.fmt.allocPrint(f.gpa, "{s} {s}\n", .{ method, target });
        var len: usize = 0;
        while (true) {
            const h = try r.interface.takeDelimiterInclusive('\n');
            if (h.len <= 2) break;
            if (std.ascii.startsWithIgnoreCase(h, "content-length:"))
                len = std.fmt.parseInt(usize, std.mem.trim(u8, h[15..], " \r\n"), 10) catch 0;
        }
        const body = try r.interface.take(len);
        const entry = try std.mem.concat(f.gpa, u8, &.{ head, body });
        f.gpa.free(head);
        head = &.{};
        f.mutex.lockUncancelable(f.io);
        const route: ?Route = for (f.routes, 0..) |rt, i| {
            if (f.used[i] or !std.mem.eql(u8, rt.method, method) or !std.mem.startsWith(u8, target, rt.path)) continue;
            if (rt.once) f.used[i] = true;
            break rt;
        } else null;
        f.log.append(f.gpa, entry) catch f.gpa.free(entry);
        f.mutex.unlock(f.io);
        const rt = route orelse Route{ .path = "", .status = 404, .body = "{\"message\":\"not found\"}" };
        try w.interface.print("HTTP/1.1 {d} X\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ rt.status, rt.body.len, rt.body });
        try w.interface.flush();
    }
};
