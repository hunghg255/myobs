//! The app's messages in English, Spanish (midulive's two languages) and
//! Vietnamese, as myzig catalogs checked at compile time.
const std = @import("std");
const myzig = @import("myzig");
const i18n = myzig.i18n;
const types = @import("config/types.zig");

pub const L = i18n.Catalog(.{
    .source = "en",
    .files = .{
        .en = @embedFile("locales/en.json"),
        .es = @embedFile("locales/es.json"),
        .vi = @embedFile("locales/vi.json"),
    },
});

/// Shows `lang`, or the user's best match when null.
pub fn apply(gpa: std.mem.Allocator, lang: ?types.Language) void {
    if (lang) |l| return i18n.setLocale(@tagName(l));
    const langs = myzig.system.languages(gpa) catch return i18n.setLocale("en");
    defer myzig.system.freeList(gpa, langs);
    i18n.setLocale(i18n.matchedLanguage(langs, L.languages));
}

test "every translation is whole" {
    inline for (L.missing) |m| try std.testing.expectEqual(@as(usize, 0), m.len);
}
