//! HTTPS requests for the account APIs: a form or JSON body, a bearer
//! token, the reply read whole into an arena. Each worker thread makes
//! its own `Client`; tests point the base URLs at a loopback server.
const std = @import("std");
const Io = std.Io;

pub const Response = struct {
    status: u16,
    body: []const u8,

    pub fn ok(r: Response) bool {
        return r.status >= 200 and r.status < 300;
    }

    /// The body as JSON, or null when it is not JSON.
    pub fn json(r: Response, arena: std.mem.Allocator) ?std.json.Value {
        if (r.body.len == 0) return null;
        return std.json.parseFromSliceLeaky(std.json.Value, arena, r.body, .{}) catch null;
    }
};

pub const Body = union(enum) {
    none,
    form: []const u8,
    json: []const u8,
};

pub const Options = struct {
    method: std.http.Method = .GET,
    body: Body = .none,
    /// Sent as `Authorization: Bearer …`.
    bearer: ?[]const u8 = null,
    /// Twitch's Helix wants the app's client id with every call.
    client_id: ?[]const u8 = null,
};

pub const Client = struct {
    http: std.http.Client,

    pub fn init(gpa: std.mem.Allocator, io: Io) Client {
        return .{ .http = .{ .allocator = gpa, .io = io } };
    }

    pub fn deinit(c: *Client) void {
        c.http.deinit();
    }

    pub fn send(c: *Client, arena: std.mem.Allocator, url: []const u8, o: Options) !Response {
        var out: Io.Writer.Allocating = .init(arena);
        var auth_buf: ?[]u8 = null;
        if (o.bearer) |b| auth_buf = try std.fmt.allocPrint(arena, "Bearer {s}", .{b});
        var extra: [1]std.http.Header = undefined;
        var n_extra: usize = 0;
        if (o.client_id) |id| {
            extra[0] = .{ .name = "Client-Id", .value = id };
            n_extra = 1;
        }
        const payload: ?[]const u8 = switch (o.body) {
            // POST and PUT must carry a body, if an empty one (Helix's raids).
            .none => if (o.method.requestHasBody()) "" else null,
            .form, .json => |b| b,
        };
        const res = try c.http.fetch(.{
            .location = .{ .url = url },
            .method = o.method,
            .payload = payload,
            .keep_alive = false,
            .response_writer = &out.writer,
            .headers = .{
                .authorization = if (auth_buf) |v| .{ .override = v } else .default,
                .content_type = switch (o.body) {
                    .none => .default,
                    .form => .{ .override = "application/x-www-form-urlencoded" },
                    .json => .{ .override = "application/json" },
                },
                .user_agent = .{ .override = "myobs" },
            },
            .extra_headers = extra[0..n_extra],
        });
        return .{ .status = @intFromEnum(res.status), .body = out.written() };
    }
};

/// Percent-encodes `s` as a form or query value (RFC 3986 unreserved kept).
pub fn encode(w: *Io.Writer, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~' => try w.writeByte(ch),
        else => try w.print("%{X:0>2}", .{ch}),
    };
}

/// `k=v&k=v`, each part percent-encoded.
pub fn form(arena: std.mem.Allocator, pairs: []const [2][]const u8) ![]u8 {
    var out: Io.Writer.Allocating = .init(arena);
    for (pairs, 0..) |p, i| {
        if (i > 0) try out.writer.writeByte('&');
        try encode(&out.writer, p[0]);
        try out.writer.writeByte('=');
        try encode(&out.writer, p[1]);
    }
    return out.written();
}

/// Decodes `%XX` and `+` in place; returns the decoded slice.
pub fn decode(buf: []u8) []u8 {
    var o: usize = 0;
    var i: usize = 0;
    while (i < buf.len) : (o += 1) {
        if (buf[i] == '%' and i + 2 < buf.len) {
            if (std.fmt.parseInt(u8, buf[i + 1 .. i + 3], 16)) |v| {
                buf[o] = v;
                i += 3;
                continue;
            } else |_| {}
        }
        buf[o] = if (buf[i] == '+') ' ' else buf[i];
        i += 1;
    }
    return buf[0..o];
}

/// The value of `name` in a query string (`a=1&b=2`), decoded into `arena`.
pub fn queryParam(arena: std.mem.Allocator, query: []const u8, name: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (!std.mem.eql(u8, part[0..eq], name)) continue;
        return decode(try arena.dupe(u8, part[eq + 1 ..]));
    }
    return null;
}

// ---------- JSON paths ----------

/// The value at `path` (object keys; a number picks an array item).
pub fn get(v: ?std.json.Value, path: []const []const u8) ?std.json.Value {
    var cur = v orelse return null;
    for (path) |key| {
        switch (cur) {
            .object => |o| cur = o.get(key) orelse return null,
            .array => |arr| {
                const i = std.fmt.parseInt(usize, key, 10) catch return null;
                if (i >= arr.items.len) return null;
                cur = arr.items[i];
            },
            else => return null,
        }
    }
    return cur;
}

pub fn str(v: ?std.json.Value, path: []const []const u8) ?[]const u8 {
    return switch (get(v, path) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

pub fn int(v: ?std.json.Value, path: []const []const u8) ?i64 {
    return switch (get(v, path) orelse return null) {
        .integer => |n| n,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

pub fn items(v: ?std.json.Value, path: []const []const u8) []const std.json.Value {
    return switch (get(v, path) orelse return &.{}) {
        .array => |a| a.items,
        else => &.{},
    };
}

/// Writes `s` as a JSON string.
pub fn jsonString(w: *Io.Writer, s: []const u8) !void {
    try std.json.Stringify.encodeJsonString(s, .{}, w);
}

test "form and query encoding" {
    const a = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const f = try form(arena.allocator(), &.{ .{ "scopes", "chat:read chat:edit" }, .{ "x", "a&b=c" } });
    try std.testing.expectEqualStrings("scopes=chat%3Aread%20chat%3Aedit&x=a%26b%3Dc", f);
    const q = (try queryParam(arena.allocator(), "state=s1&code=4%2Fabc+d&scope=x", "code")).?;
    try std.testing.expectEqualStrings("4/abc d", q);
    try std.testing.expect((try queryParam(arena.allocator(), "a=1", "b")) == null);
}

test "json paths" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r: Response = .{ .status = 200, .body =
        \\{"data":[{"id":"7","n":3}],"s":"12"}
    };
    const v = r.json(arena.allocator());
    try std.testing.expectEqualStrings("7", str(v, &.{ "data", "0", "id" }).?);
    try std.testing.expectEqual(@as(i64, 3), int(v, &.{ "data", "0", "n" }).?);
    try std.testing.expectEqual(@as(i64, 12), int(v, &.{"s"}).?);
    try std.testing.expect(str(v, &.{ "data", "1", "id" }) == null);
}
