//! AMF0, the value encoding of RTMP commands and FLV metadata.
//! Ported from midulive's `src/engine/flv.rs` (the AMF0 part).
const std = @import("std");

pub const Prop = struct { key: []const u8, value: Value };

pub const Value = union(enum) {
    number: f64,
    boolean: bool,
    string: []const u8,
    object: []const Prop,
    ecma_array: []const Prop,
    strict_array: []const Value,
    null,
    undefined,

    pub fn str(s: []const u8) Value {
        return .{ .string = s };
    }

    pub fn num(n: anytype) Value {
        return .{ .number = switch (@typeInfo(@TypeOf(n))) {
            .float, .comptime_float => n,
            else => @floatFromInt(n),
        } };
    }

    pub fn asStr(v: Value) ?[]const u8 {
        return if (v == .string) v.string else null;
    }

    pub fn asF64(v: Value) ?f64 {
        return if (v == .number) v.number else null;
    }

    /// The value of `key` in an object or ECMA array.
    pub fn get(v: Value, key: []const u8) ?Value {
        const props = switch (v) {
            .object, .ecma_array => |p| p,
            else => return null,
        };
        for (props) |p| if (std.mem.eql(u8, p.key, key)) return p.value;
        return null;
    }

    pub fn encode(v: Value, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) error{OutOfMemory}!void {
        switch (v) {
            .number => |n| {
                try out.append(gpa, 0x00);
                try appendInt(gpa, out, u64, @bitCast(n));
            },
            .boolean => |b| try out.appendSlice(gpa, &.{ 0x01, @intFromBool(b) }),
            .string => |s| {
                if (s.len > 0xFFFF) {
                    try out.append(gpa, 0x0C);
                    try appendInt(gpa, out, u32, @intCast(s.len));
                } else {
                    try out.append(gpa, 0x02);
                    try appendInt(gpa, out, u16, @intCast(s.len));
                }
                try out.appendSlice(gpa, s);
            },
            .object => |props| {
                try out.append(gpa, 0x03);
                try encodeProps(props, gpa, out);
            },
            .ecma_array => |props| {
                try out.append(gpa, 0x08);
                try appendInt(gpa, out, u32, @intCast(props.len));
                try encodeProps(props, gpa, out);
            },
            .strict_array => |items| {
                try out.append(gpa, 0x0A);
                try appendInt(gpa, out, u32, @intCast(items.len));
                for (items) |item| try item.encode(gpa, out);
            },
            .null => try out.append(gpa, 0x05),
            .undefined => try out.append(gpa, 0x06),
        }
    }

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .number => |n| n == b.number,
            .boolean => |x| x == b.boolean,
            .string => |s| std.mem.eql(u8, s, b.string),
            .object => |p| propsEql(p, b.object),
            .ecma_array => |p| propsEql(p, b.ecma_array),
            .strict_array => |items| blk: {
                if (items.len != b.strict_array.len) break :blk false;
                for (items, b.strict_array) |x, y| if (!x.eql(y)) break :blk false;
                break :blk true;
            },
            .null, .undefined => true,
        };
    }
};

fn propsEql(a: []const Prop, b: []const Prop) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x.key, y.key) or !x.value.eql(y.value)) return false;
    return true;
}

pub fn appendInt(gpa: std.mem.Allocator, out: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var buf: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buf, v, .big);
    try out.appendSlice(gpa, &buf);
}

fn encodeProps(props: []const Prop, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
    for (props) |p| {
        try appendInt(gpa, out, u16, @intCast(p.key.len));
        try out.appendSlice(gpa, p.key);
        try p.value.encode(gpa, out);
    }
    try out.appendSlice(gpa, &.{ 0, 0, 9 });
}

/// Encodes a sequence of values, as an RTMP command is.
pub fn encodeAll(gpa: std.mem.Allocator, values: []const Value) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (values) |v| try v.encode(gpa, &out);
    return out.toOwnedSlice(gpa);
}

/// Decodes a sequence of values into `arena`. Tolerant: it stops at invalid
/// or truncated data and returns what came before.
pub fn decodeAll(arena: std.mem.Allocator, data: []const u8) error{OutOfMemory}![]Value {
    var values: std.ArrayList(Value) = .empty;
    var d = Decoder{ .data = data, .arena = arena };
    while (d.data.len > 0) {
        const v = d.value(0) catch |e| switch (e) {
            error.Invalid => break,
            error.OutOfMemory => return error.OutOfMemory,
        };
        try values.append(arena, v);
    }
    return values.toOwnedSlice(arena);
}

const Decoder = struct {
    data: []const u8,
    arena: std.mem.Allocator,

    const Error = error{ Invalid, OutOfMemory };

    fn take(d: *Decoder, n: usize) Error![]const u8 {
        if (d.data.len < n) return error.Invalid;
        defer d.data = d.data[n..];
        return d.data[0..n];
    }

    fn int(d: *Decoder, comptime T: type) Error!T {
        return std.mem.readInt(T, (try d.take(@sizeOf(T)))[0..@sizeOf(T)], .big);
    }

    fn value(d: *Decoder, depth: u32) Error!Value {
        if (depth > 16) return error.Invalid;
        const marker = (try d.take(1))[0];
        return switch (marker) {
            0x00 => .{ .number = @bitCast(try d.int(u64)) },
            0x01 => .{ .boolean = (try d.take(1))[0] != 0 },
            0x02 => .{ .string = try d.take(try d.int(u16)) },
            0x0C, 0x0F => .{ .string = try d.take(try d.int(u32)) },
            0x03 => .{ .object = try d.props(depth) },
            0x07 => blk: {
                _ = try d.take(2);
                break :blk .null;
            },
            0x08 => blk: {
                _ = try d.take(4);
                break :blk .{ .ecma_array = try d.props(depth) };
            },
            0x0A => blk: {
                const count: usize = @min(try d.int(u32), 4096);
                const items = try d.arena.alloc(Value, count);
                for (items) |*it| it.* = try d.value(depth + 1);
                break :blk .{ .strict_array = items };
            },
            0x05 => .null,
            0x06, 0x0D => .undefined,
            0x0B => blk: {
                _ = try d.take(10);
                break :blk .null;
            },
            0x10 => blk: {
                _ = try d.take(try d.int(u16));
                break :blk .{ .object = try d.props(depth) };
            },
            else => error.Invalid,
        };
    }

    fn props(d: *Decoder, depth: u32) Error![]const Prop {
        var list: std.ArrayList(Prop) = .empty;
        for (0..4096) |_| {
            const len = try d.int(u16);
            if (len == 0 and d.data.len > 0 and d.data[0] == 0x09) {
                _ = try d.take(1);
                return list.toOwnedSlice(d.arena);
            }
            const key = try d.take(len);
            try list.append(d.arena, .{ .key = key, .value = try d.value(depth + 1) });
        }
        return error.Invalid;
    }
};

const testing = std.testing;

test "AMF0 round trip" {
    const values = [_]Value{
        .str("connect"),
        .num(1),
        .{ .object = &.{
            .{ .key = "app", .value = .str("live2") },
            .{ .key = "ok", .value = .{ .boolean = true } },
            .{ .key = "list", .value = .{ .strict_array = &.{ .str("hvc1"), .null } } },
        } },
        .null,
        .{ .ecma_array = &.{.{ .key = "width", .value = .num(1920) }} },
    };
    const bytes = try encodeAll(testing.allocator, &values);
    defer testing.allocator.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const got = try decodeAll(arena.allocator(), bytes);
    try testing.expectEqual(values.len, got.len);
    for (values, got) |a, b| try testing.expect(a.eql(b));
}

test "AMF0 decoding of truncated data is safe" {
    const v: Value = .{ .object = &.{.{ .key = "code", .value = .str("NetStream.Publish.Start") }} };
    const bytes = try encodeAll(testing.allocator, &.{v});
    defer testing.allocator.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..bytes.len) |cut| _ = try decodeAll(arena.allocator(), bytes[0..cut]);
}
