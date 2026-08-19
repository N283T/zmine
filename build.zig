const std = @import("std");

const version = "0.1.0";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency_options = .{ .target = target, .optimize = optimize };
    const pg_mod = b.dependency("pg", dependency_options).module("pg");
    const large_cif_mod = b.createModule(.{
        .root_source_file = b.path("tools/generate_large_cif.zig"),
        .target = target,
        .optimize = optimize,
    });

    const mod = b.addModule("zmine", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pg", .module = pg_mod },
        },
    });

    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    const exe = b.addExecutable(.{
        .name = "zmine",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zmine", .module = mod },
                .{ .name = "pg", .module = pg_mod },
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the CLI");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    run_step.dependOn(&run_cmd.step);

    const mod_tests = b.addTest(.{ .root_module = mod });
    const exe_tests = b.addTest(.{ .root_module = exe.root_module });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);

    const integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/postgres_integration_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zmine", .module = mod },
                .{ .name = "pg", .module = pg_mod },
            },
        }),
    });
    const test_integration_step = b.step(
        "test-integration",
        "Run tests that require PostgreSQL",
    );
    test_integration_step.dependOn(&b.addRunArtifact(integration_tests).step);

    const memory_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/large_loop_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zmine", .module = mod },
                .{ .name = "large_cif", .module = large_cif_mod },
            },
        }),
    });
    const test_memory_step = b.step(
        "test-memory",
        "Verify generated large-loop memory bounds",
    );
    test_memory_step.dependOn(&b.addRunArtifact(memory_tests).step);

    const ingest_bench = b.addExecutable(.{
        .name = "ingest-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("benchmarks/ingest_bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zmine", .module = mod },
                .{ .name = "large_cif", .module = large_cif_mod },
            },
        }),
    });
    const run_ingest_bench = b.addRunArtifact(ingest_bench);
    if (b.args) |args| run_ingest_bench.addArgs(args);
    const bench_ingest_step = b.step(
        "bench-ingest",
        "Run provisional ingestion measurements (use ReleaseFast)",
    );
    bench_ingest_step.dependOn(&run_ingest_bench.step);

    const check_step = b.step("check", "Compile all targets without installing");
    check_step.dependOn(&mod_tests.step);
    check_step.dependOn(&exe_tests.step);
    check_step.dependOn(&integration_tests.step);
    check_step.dependOn(&memory_tests.step);
    check_step.dependOn(&ingest_bench.step);
}
