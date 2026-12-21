//! myobs's icons: Lucide's (shipped with myzig, ISC), by their Lucide
//! names, the same on every platform, in three weights. A view names one
//! with `n("radio")`: the name carries the weight, so switching redraws
//! every icon rather than reusing those already drawn.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;

pub const Style = @import("../config/types.zig").IconStyle;
pub const styles = std.enums.values(Style);

/// The weight views draw with; set from the settings.
pub var style: Style = .regular;

const names = [_][]const u8{
    "monitor",      "app-window", "camera",   "image",     "film",     "palette",    "type",
    "timer",        "messages-square", "globe", "radio",   "circle-dot", "settings", "info",
    "eye",          "eye-off",    "lock",     "lock-open", "volume-2", "volume-x",   "chevron-up",
    "chevron-down", "copy",       "trash-2",  "pencil",    "plus",     "sun",        "moon",
    "paintbrush",   "sparkles",   "layers",   "mic",       "wifi",     "check",      "square-stack",
    "clapperboard", "gauge",      "cast",     "smartphone", "folder-open",
    "twitch",       "youtube",    "log-in",   "log-out",   "key-round", "external-link", "download",
    "send",         "plug",       "unplug",   "video",     "sword",    "gem",        "star",
    "badge-check",  "wrench",     "clock",    "ban",       "terminal",
    "undo-2",       "redo-2",     "crop",     "gift",      "users",    "bell",
};

const strokes = [_][]const u8{ "1.5", "2", "2.5" };
const prefixes = [_][]const u8{ "l:", "r:", "b:" };

/// `svg` with Lucide's stroke of 2 replaced.
fn weighted(comptime svg: []const u8, comptime stroke: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    const key = "stroke-width=\"2\"";
    const at = std.mem.indexOf(u8, svg, key) orelse @compileError("no stroke in an icon");
    return svg[0..at] ++ "stroke-width=\"" ++ stroke ++ "\"" ++ svg[at + key.len ..];
}

const map = blk: {
    @setEvalBranchQuota(1_000_000);
    var pairs: [names.len * 3]struct { []const u8, []const u8 } = undefined;
    for (names, 0..) |name, i| for (0..3) |s| {
        pairs[i * 3 + s] = .{ prefixes[s] ++ name, weighted(ui.lucide.svg(name), strokes[s]) };
    };
    break :blk std.StaticStringMap([]const u8).initComptime(pairs);
};

/// The weighted names, by style then by index in `names`.
const table = blk: {
    var out: [3][names.len][]const u8 = undefined;
    for (0..3) |s| for (names, 0..) |name, i| {
        out[s][i] = prefixes[s] ++ name;
    };
    break :blk out;
};

/// The icon `name` at the current weight, for `ui.icon` and `.icon`.
pub fn n(comptime name: []const u8) []const u8 {
    const i = comptime for (names, 0..) |x, k| {
        if (std.mem.eql(u8, x, name)) break k;
    } else @compileError("not one of myobs's icons: " ++ name);
    return table[@intFromEnum(style)][i];
}

fn find(name: []const u8) ?[]const u8 {
    // A plain Lucide name (myzig's own widgets): the regular weight.
    return map.get(name) orelse lookupPlain(name);
}

fn lookupPlain(name: []const u8) ?[]const u8 {
    var buf: [64]u8 = undefined;
    if (name.len + 2 > buf.len) return null;
    @memcpy(buf[0..2], "r:");
    @memcpy(buf[2..][0..name.len], name);
    return map.get(buf[0 .. name.len + 2]);
}

/// Hands the icons to myzig; call before the first frame.
pub fn install() void {
    ui.app_icons.* = find;
}

test "every icon is there in every weight" {
    inline for (names) |name| for (styles) |s| {
        style = s;
        const svg = find(n(name)).?;
        try std.testing.expect(std.mem.indexOf(u8, svg, strokes[@intFromEnum(s)]) != null);
    };
    style = .regular;
    try std.testing.expect(find("radio") != null);
    try std.testing.expect(find("nope") == null);
}
