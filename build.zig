const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.addModule("koko_idl", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "koko-idl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "koko_idl", .module = module }},
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    const run_step = b.step("run", "Run koko-idl");
    run_step.dependOn(&run.step);

    const use_llvm = b.option(bool, "llvm", "Use LLVM for coverage-guided fuzzing");
    const tests = b.addTest(.{ .root_module = module });
    // Unit-test builds run the deterministic corpus as an ordinary test
    // executable. Coverage-guided fuzzing remains an explicit opt-in through
    // -Dllvm; leaving the build runner's fuzz protocol enabled by default
    // makes Zig 0.17 report a non-zero status after deterministic tests pass.
    // With -Dllvm the module stays unset so `--fuzz` decides: forcing it to
    // true makes Zig 0.17.1's fuzzer segfault in ensureCorpusLoaded.
    if (!(use_llvm orelse false)) tests.root_module.fuzz = false;
    tests.use_llvm = use_llvm;
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run compiler unit tests");
    test_step.dependOn(&run_tests.step);

    const runtime_module = b.createModule(.{
        .root_source_file = b.path("src/runtime.zig"),
        .target = target,
        .optimize = optimize,
    });
    const async_scheduler_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/async_scheduler_contract.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "koko_runtime", .module = runtime_module }},
        }),
    });
    async_scheduler_tests.root_module.fuzz = false;
    const run_async_scheduler_tests = b.addRunArtifact(async_scheduler_tests);
    const async_scheduler_step = b.step("test-async-scheduler-contract", "Run the runtime-neutral async scheduler contract");
    async_scheduler_step.dependOn(&run_async_scheduler_tests.step);

    const fmt_step = b.step("fmt", "Check formatting");
    const fmt = b.addFmt(.{ .paths = b.pathList(&.{ "src", "tests", "build.zig", "build.zig.zon" }), .check = true });
    fmt_step.dependOn(&fmt.step);

    const benchmark = b.addExecutable(.{
        .name = "koko-idl-benchmark",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/benchmark.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "koko_idl", .module = module }},
        }),
    });
    const benchmark_run = b.addRunArtifact(benchmark);
    const benchmark_step = b.step("bench", "Benchmark parsing and semantic analysis");
    benchmark_step.dependOn(&benchmark_run.step);
}
