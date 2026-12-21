//! myobs's icons: Lucide's (shipped with myzig, ISC), by their Lucide
//! names, the same on every platform. midulive's icons are Lucide too.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;

const names = .{
    "monitor",   "app-window", "camera",   "image",     "film",     "palette",         "type",
    "timer",     "messages-square", "globe", "radio",   "circle-dot", "settings",      "info",
    "eye",       "eye-off",    "lock",     "lock-open", "volume-2", "volume-x",        "chevron-up",
    "chevron-down", "copy",    "trash-2",  "pencil",    "plus",
};

const map = blk: {
    var pairs: [names.len]struct { []const u8, []const u8 } = undefined;
    for (names, 0..) |n, i| pairs[i] = .{ n, ui.lucide.svg(n) };
    break :blk std.StaticStringMap([]const u8).initComptime(pairs);
};

fn find(name: []const u8) ?[]const u8 {
    return map.get(name);
}

/// Hands the icons to myzig; call before the first frame.
pub fn install() void {
    ui.app_icons.* = find;
}

test "every icon is there" {
    inline for (names) |n| try std.testing.expect(find(n) != null);
}
