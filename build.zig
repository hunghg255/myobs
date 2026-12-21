const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Strip debug information");

    const myzig = b.dependency("myzig", .{ .target = target, .optimize = optimize }).module("myzig");
    const updater = b.dependency("updater", .{ .target = target, .optimize = optimize }).module("updater");
    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{ .{ .name = "myzig", .module = myzig }, .{ .name = "updater", .module = updater } },
    });

    const exe = b.addExecutable(.{ .name = "myobs", .root_module = root });
    if (b.option(bool, "windows-gui", "A Windows app without a console") orelse false) exe.subsystem = .windows;
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run myobs").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run the unit and view tests").dependOn(&b.addRunArtifact(tests).step);

    // Signs a release's executables and writes their update manifests.
    const release = b.addExecutable(.{ .name = "myobs-release", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/release.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{.{ .name = "manifest", .module = b.createModule(.{ .root_source_file = b.path("src/update_manifest.zig"), .target = b.graph.host }) }},
    }) });
    const run_release = b.addRunArtifact(release);
    run_release.addPassthruArgs();
    b.step("release", "Sign executables for the updater: zig build release -- help").dependOn(&run_release.step);

    const lines = b.addSystemCommand(&.{ "sh", "tools/lines.sh" });
    b.step("lines", "Check that no file is over 600 lines").dependOn(&lines.step);

    // The compositor's speed against its reference, always optimized.
    const bench = b.addExecutable(.{ .name = "bench-compositor", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/bench/compositor.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "e", .module = b.createModule(.{ .root_source_file = b.path("src/bench_exports.zig"), .target = target, .optimize = .ReleaseFast }) }},
    }) });
    b.step("bench", "Time the compositor at 1080p").dependOn(&b.addRunArtifact(bench).step);
}
