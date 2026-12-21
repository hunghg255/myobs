//! The updates' files, shared by the app (`update.zig`) and the release
//! tool (`tools/release.zig`): where each build looks for its manifest, and
//! how a release signs one. The format is myzig's (`myzig build`, the
//! `updater` plugin): the Ed25519 signature of the executable's SHA-256.
//! After midulive's `src/update.rs`, which takes its versions from the
//! GitHub releases of its repository too.
const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Sha256 = std.crypto.hash.sha2.Sha256;
const b64 = std.base64.standard;

/// The repository whose releases hold the updates, tagged "v" ++ version.
pub const repo = "hunghg255/myobs";

/// "linux-x86_64", "windows-x86": the build a manifest is for.
pub fn target(os: std.Target.Os.Tag, arch: std.Target.Cpu.Arch) []const u8 {
    return switch (os) {
        .windows => switch (arch) {
            .x86 => "windows-x86",
            .aarch64 => "windows-aarch64",
            else => "windows-x86_64",
        },
        .macos => "macos-aarch64",
        else => switch (arch) {
            .aarch64 => "linux-aarch64",
            else => "linux-x86_64",
        },
    };
}

/// "update-linux-x86_64.json", as `myzig build` names them.
pub fn manifestName(buf: []u8, t: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "update-{s}.json", .{t});
}

/// The manifest of the latest release, which a build of `t` checks.
pub fn manifestUrl(buf: []u8, t: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://github.com/{s}/releases/latest/download/update-{s}.json", .{ repo, t });
}

/// A release's page, for "what's new" and builds without a signing key.
pub fn releasePage(buf: []u8, version: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://github.com/{s}/releases/tag/v{s}", .{ repo, std.mem.trimStart(u8, version, "v") });
}

/// What the app reads: the `updater` plugin's `Manifest`, signed.
pub const Manifest = struct {
    version: []const u8,
    url: []const u8,
    sha256: []const u8,
    signature: []const u8,
    notes: []const u8,
    date: []const u8,
    size: u64,
};

/// The executable's name in the release: "myobs-0.2.0-windows-x86_64.exe".
pub fn payloadName(gpa: std.mem.Allocator, version: []const u8, t: []const u8) ![]u8 {
    const ext: []const u8 = if (std.mem.startsWith(u8, t, "windows-")) ".exe" else "";
    return std.fmt.allocPrint(gpa, "myobs-{s}-{s}{s}", .{ version, t, ext });
}

/// The signed manifest of `exe` (its bytes) as JSON. Its URL is the
/// release's own (not "latest"), so an app never downloads a newer file
/// than the manifest it checked; with `base_url`, a server of one's own.
/// Without a key the signature is empty: only builds without a public key
/// take it.
pub fn make(gpa: std.mem.Allocator, kp: ?Ed25519.KeyPair, exe: []const u8, version: []const u8, t: []const u8, notes: []const u8, date: []const u8, base_url: ?[]const u8) ![]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(exe, &digest, .{});
    var sig_b64: [b64.Encoder.calcSize(Ed25519.Signature.encoded_length)]u8 = undefined;
    var sig_text: []const u8 = "";
    if (kp) |k| {
        const sig = k.sign(&digest, null) catch return error.SigningFailed;
        sig_text = b64.Encoder.encode(&sig_b64, &sig.toBytes());
    }
    const name = try payloadName(gpa, version, t);
    defer gpa.free(name);
    const url = if (base_url) |b|
        try std.fmt.allocPrint(gpa, "{s}/{s}", .{ std.mem.trimEnd(u8, b, "/"), name })
    else
        try std.fmt.allocPrint(gpa, "https://github.com/{s}/releases/download/v{s}/{s}", .{ repo, version, name });
    defer gpa.free(url);
    const m: Manifest = .{
        .version = version,
        .url = url,
        .sha256 = &std.fmt.bytesToHex(digest, .lower),
        .signature = sig_text,
        .notes = notes,
        .date = date,
        .size = exe.len,
    };
    return std.json.Stringify.valueAlloc(gpa, m, .{ .whitespace = .indent_2 });
}

/// The key pair of a secret key in base64 (`myzig keygen`'s format).
pub fn parseSecret(text: []const u8) ?Ed25519.KeyPair {
    const s = std.mem.trim(u8, text, " \t\r\n");
    var raw: [Ed25519.SecretKey.encoded_length]u8 = undefined;
    const n = b64.Decoder.calcSizeForSlice(s) catch return null;
    if (n != raw.len) return null;
    b64.Decoder.decode(&raw, s) catch return null;
    const sk = Ed25519.SecretKey.fromBytes(raw) catch return null;
    return Ed25519.KeyPair.fromSecretKey(sk) catch null;
}

/// A key's bytes in base64; the caller frees them.
pub fn encode(gpa: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const out = try gpa.alloc(u8, b64.Encoder.calcSize(bytes.len));
    _ = b64.Encoder.encode(out, bytes);
    return out;
}

/// The section "## 0.2.0" (or "## [0.2.0] - date", "## v0.2.0") of a
/// changelog, trimmed; "" when it has none.
pub fn releaseNotes(changelog: []const u8, version: []const u8) []const u8 {
    const want = std.mem.trimStart(u8, version, "v");
    var start: ?usize = null;
    var pos: usize = 0;
    var lines = std.mem.splitScalar(u8, changelog, '\n');
    while (lines.next()) |line| : (pos = lines.index orelse changelog.len) {
        if (!std.mem.startsWith(u8, line, "## ")) continue;
        if (start) |s| return std.mem.trim(u8, changelog[s..pos], " \t\r\n");
        var words = std.mem.tokenizeAny(u8, line[3..], " \t\r[]");
        const first = std.mem.trimStart(u8, words.next() orelse "", "v");
        if (std.mem.eql(u8, first, want)) start = lines.index orelse changelog.len;
    }
    const s = start orelse return "";
    return std.mem.trim(u8, changelog[s..], " \t\r\n");
}

/// "2026-12-21T08:30:00Z".
pub fn rfc3339(buf: []u8, secs: u64) ![]const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() });
}

test "each build checks its own manifest" {
    var buf: [160]u8 = undefined;
    try std.testing.expectEqualStrings("windows-x86", target(.windows, .x86));
    try std.testing.expectEqualStrings("linux-x86_64", target(.linux, .x86_64));
    try std.testing.expectEqualStrings(
        "https://github.com/hunghg255/myobs/releases/latest/download/update-windows-x86_64.json",
        try manifestUrl(&buf, target(.windows, .x86_64)),
    );
    try std.testing.expectEqualStrings("https://github.com/hunghg255/myobs/releases/tag/v0.2.0", try releasePage(&buf, "v0.2.0"));
}

test "release notes come from the changelog" {
    const log =
        \\# Changelog
        \\
        \\## [0.3.0] - 2027-01-02
        \\- Later
        \\
        \\## 0.2.0
        \\- Recording quality
        \\- HEVC
        \\
        \\## 0.1.0
        \\- First
    ;
    try std.testing.expectEqualStrings("- Recording quality\n- HEVC", releaseNotes(log, "v0.2.0"));
    try std.testing.expectEqualStrings("- Later", releaseNotes(log, "0.3.0"));
    try std.testing.expectEqualStrings("- First", releaseNotes(log, "0.1.0"));
    try std.testing.expectEqualStrings("", releaseNotes(log, "0.4.0"));
}

test "a signed manifest is what the updater accepts" {
    const updater = @import("updater");
    const gpa = std.testing.allocator;
    const kp = Ed25519.KeyPair.generate(std.testing.io);
    const secret = try encode(gpa, &kp.secret_key.toBytes());
    defer gpa.free(secret);
    const again = parseSecret(secret).?;
    try std.testing.expectEqualSlices(u8, &kp.public_key.toBytes(), &again.public_key.toBytes());
    const json = try make(gpa, again, "new executable", "0.2.0", "linux-x86_64", "- Notes", "2026-12-21T00:00:00Z", null);
    defer gpa.free(json);
    const parsed = try std.json.parseFromSlice(updater.Manifest, gpa, json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try std.testing.expectEqualStrings("https://github.com/hunghg255/myobs/releases/download/v0.2.0/myobs-0.2.0-linux-x86_64", parsed.value.url);
    var digest: [32]u8 = undefined;
    Sha256.hash("new executable", &digest, .{});
    var sig: [Ed25519.Signature.encoded_length]u8 = undefined;
    try b64.Decoder.decode(&sig, parsed.value.signature.?);
    const pub_b64 = try encode(gpa, &kp.public_key.toBytes());
    defer gpa.free(pub_b64);
    try updater.verify(pub_b64, digest, sig);
    // Another executable, or another key, does not pass.
    Sha256.hash("tampered", &digest, .{});
    try std.testing.expectError(error.BadSignature, updater.verify(pub_b64, digest, sig));
}
