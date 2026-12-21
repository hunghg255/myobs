//! `zig build release -- …`: the files of a release that the updater
//! installs. Each executable is copied as "myobs-<version>-<target>" and
//! signed in "update-<target>.json"; upload both to the GitHub release
//! "v<version>", the manifests last.
//!
//!     zig build release -- keygen DIR
//!     zig build release -- sign --version 0.2.0 --out dist linux-x86_64=zig-out/bin/myobs …
//!
//! The secret key comes from MYOBS_UPDATE_KEY (its base64, as in a CI
//! secret), else from the file of --key. The notes are the "## <version>"
//! section of CHANGELOG.md.
const std = @import("std");
const m = @import("manifest");
const Io = std.Io;

const usage =
    \\usage:
    \\  zig build release -- keygen DIR
    \\      writes DIR/update.key (the secret: keep it out of the repository)
    \\      and prints the public key for src/update.pub
    \\  zig build release -- sign --version V --out DIR [--key FILE] [--base-url URL] TARGET=EXE...
    \\      TARGET: linux-x86_64, windows-x86_64, windows-x86, ...
    \\      --base-url: the executables are served there, not from the GitHub release
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out_buf: [1024]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buf);
    const w = &out.interface;
    defer w.flush() catch {};
    if (args.len >= 3 and std.mem.eql(u8, args[1], "keygen")) return keygen(gpa, io, args[2], w);
    if (args.len >= 2 and std.mem.eql(u8, args[1], "sign")) return sign(init, args[2..], w);
    try w.writeAll(usage);
}

fn keygen(gpa: std.mem.Allocator, io: Io, dir_path: []const u8, w: *Io.Writer) !void {
    var dir = try Io.Dir.cwd().createDirPathOpen(io, dir_path, .{});
    defer dir.close(io);
    const kp = std.crypto.sign.Ed25519.KeyPair.generate(io);
    const secret = try m.encode(gpa, &kp.secret_key.toBytes());
    defer gpa.free(secret);
    const public = try m.encode(gpa, &kp.public_key.toBytes());
    defer gpa.free(public);
    // Refuses to replace a key: releases signed with it would be orphaned.
    var f = dir.createFile(io, "update.key", .{ .exclusive = true, .permissions = .fromMode(0o600) }) catch |e| switch (e) {
        error.PathAlreadyExists => return fail(w, "{s}/update.key exists; remove it first", .{dir_path}),
        else => return e,
    };
    defer f.close(io);
    try f.writeStreamingAll(io, secret);
    try f.writeStreamingAll(io, "\n");
    try w.print("Wrote {s}/update.key (secret).\nPut this public key in src/update.pub:\n{s}\n", .{ dir_path, public });
}

fn sign(init: std.process.Init, args: []const []const u8, w: *Io.Writer) !void {
    const gpa = init.gpa;
    const io = init.io;
    var version: []const u8 = "";
    var out_dir: []const u8 = "dist";
    var key_file: []const u8 = "";
    var base_url: ?[]const u8 = null;
    var targets: std.ArrayList([]const u8) = .empty;
    defer targets.deinit(gpa);
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const value = if (i + 1 < args.len) args[i + 1] else "";
        if (std.mem.eql(u8, a, "--version")) {
            version = std.mem.trimStart(u8, value, "v");
            i += 1;
        } else if (std.mem.eql(u8, a, "--out")) {
            out_dir = value;
            i += 1;
        } else if (std.mem.eql(u8, a, "--base-url")) {
            base_url = value;
            i += 1;
        } else if (std.mem.eql(u8, a, "--key")) {
            key_file = value;
            i += 1;
        } else try targets.append(gpa, a);
    }
    if (version.len == 0 or targets.items.len == 0) return w.writeAll(usage);
    _ = std.SemanticVersion.parse(version) catch return fail(w, "--version {s} is not a semantic version", .{version});

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const ar = arena.allocator();
    const cwd = Io.Dir.cwd();
    // The tag and the app must agree, or the app would offer itself again.
    const app_src = cwd.readFileAlloc(io, "src/app.zig", ar, .limited(1 << 20)) catch "";
    if (!std.mem.containsAtLeast(u8, app_src, 1, try std.fmt.allocPrint(ar, "pub const version = \"{s}\";", .{version})))
        return fail(w, "src/app.zig's version is not {s}", .{version});
    var key_text: []const u8 = std.mem.trim(u8, init.environ_map.get("MYOBS_UPDATE_KEY") orelse "", " \t\r\n");
    if (key_text.len == 0 and key_file.len > 0) key_text = try cwd.readFileAlloc(io, key_file, ar, .limited(4096));
    // The key must be the one the app checks; without one in the app,
    // manifests go unsigned (those builds only point to the release page).
    const pub_text = std.mem.trim(u8, cwd.readFileAlloc(io, "src/update.pub", ar, .limited(256)) catch "", " \t\r\n");
    var kp: ?std.crypto.sign.Ed25519.KeyPair = null;
    if (key_text.len > 0) {
        const k = m.parseSecret(key_text) orelse return fail(w, "the update key is not valid", .{});
        const pub_b64 = try m.encode(ar, &k.public_key.toBytes());
        if (!std.mem.eql(u8, pub_text, pub_b64)) return fail(w, "src/update.pub does not hold this key's public key ({s})", .{pub_b64});
        kp = k;
    } else if (pub_text.len > 0) {
        return fail(w, "no key: set MYOBS_UPDATE_KEY or pass --key FILE (src/update.pub expects signed updates)", .{});
    } else try w.writeAll("warning: no signing key; the manifests are unsigned\n");

    const changelog = cwd.readFileAlloc(io, "CHANGELOG.md", ar, .limited(1 << 20)) catch "";
    const notes = m.releaseNotes(changelog, version);
    if (notes.len == 0) return fail(w, "CHANGELOG.md has no \"## {s}\" section", .{version});
    var date_buf: [32]u8 = undefined;
    const now: u64 = @intCast(Io.Clock.real.now(io).toSeconds());
    const date = try m.rfc3339(&date_buf, now);

    var dir = try cwd.createDirPathOpen(io, out_dir, .{});
    defer dir.close(io);
    for (targets.items) |spec| {
        const eq = std.mem.indexOfScalar(u8, spec, '=') orelse return fail(w, "{s}: expected TARGET=EXE", .{spec});
        const t = spec[0..eq];
        const exe = try cwd.readFileAlloc(io, spec[eq + 1 ..], ar, .limited(1 << 30));
        const name = try m.payloadName(ar, version, t);
        try dir.writeFile(io, .{ .sub_path = name, .data = exe, .flags = .{ .permissions = .executable_file } });
        const json = try m.make(ar, kp, exe, version, t, notes, date, base_url);
        var nb: [64]u8 = undefined;
        const mname = try m.manifestName(&nb, t);
        try dir.writeFile(io, .{ .sub_path = mname, .data = json });
        try w.print("{s}/{s}, {s}/{s}\n", .{ out_dir, name, out_dir, mname });
    }
    try w.print("Upload them to the release v{s}, the manifests last.\n", .{version});
}

fn fail(w: *Io.Writer, comptime fmt: []const u8, args: anytype) error{Failed} {
    w.print("error: " ++ fmt ++ "\n", args) catch {};
    w.flush() catch {};
    return error.Failed;
}
