const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.graph.host;
    const optimize: std.builtin.OptimizeMode = .Debug;
    const module = b.addModule("koko_idl", .{
        .root = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "koko-idl",
        .root_module = b.createModule(.{
            .root = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "koko_idl", .module = module }},
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    const run_step = b.step("run", "Run koko-idl");
    run_step.dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = module });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run compiler unit tests");
    test_step.dependOn(&run_tests.step);
}
