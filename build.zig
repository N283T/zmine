const std = @import("std");

const version = "0.1.0";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency_options = .{ .target = target, .optimize = optimize };
    // PostgreSQL client vendored from pg.zig and trimmed for zmine; see
    // src/pg/README.md.
    const pg_mod = b.createModule(.{
        .root_source_file = b.path("src/pg/pg.zig"),
        .target = target,
        .optimize = optimize,
    });
    const zchem_mod = b.dependency("zchem", dependency_options).module("zchem");
    // Pictures of entries for `zmine serve`.
    const zdepict_mod = b.dependency("zdepict", dependency_options).module("zdepict");
    addZchemPgExtension(b, target);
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
            .{ .name = "zchem", .module = zchem_mod },
        },
    });

    // The front end of `zmine serve`, embedded in the executable.
    const web_mod = b.createModule(.{
        .root_source_file = b.path("web/assets.zig"),
        .target = target,
        .optimize = optimize,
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
                .{ .name = "web", .module = web_mod },
                .{ .name = "zchem", .module = zchem_mod },
                .{ .name = "zdepict", .module = zdepict_mod },
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the CLI");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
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

    // pg's own tests need a PostgreSQL prepared by src/pg/t.zig, so they are
    // compiled by `check` but not run by `test`.
    const pg_tests = b.addTest(.{ .root_module = pg_mod });
    const test_pg_step = b.step("test-pg", "Run the vendored pg client tests; use scripts/test-pg.sh");
    const run_pg_tests = b.addRunArtifact(pg_tests);
    run_pg_tests.has_side_effects = true;
    test_pg_step.dependOn(&run_pg_tests.step);

    const check_step = b.step("check", "Compile all targets without installing");
    check_step.dependOn(&pg_tests.step);
    check_step.dependOn(&mod_tests.step);
    check_step.dependOn(&exe_tests.step);
    check_step.dependOn(&integration_tests.step);
    check_step.dependOn(&memory_tests.step);
}

/// `zig build zchem-pg -Dpg-config=/path/to/pg_config`: the zchem PostgreSQL
/// extension from the fetched zchem package, built against the server that
/// `pg_config` belongs to. Always `ReleaseSafe`, so a failed safety check
/// ends one session rather than corrupting the server. The files end up in
/// `zig-out/pg`: `lib/zchem.{so,dylib}` and `share/extension/`.
fn addZchemPgExtension(b: *std.Build, target: std.Build.ResolvedTarget) void {
    const step = b.step("zchem-pg", "Build the zchem PostgreSQL extension (needs -Dpg-config)");
    const pg_config = b.option([]const u8, "pg-config", "pg_config of the PostgreSQL to build the zchem extension for") orelse {
        step.dependOn(&b.addFail("the zchem-pg step needs -Dpg-config=/path/to/pg_config").step);
        return;
    };
    const zchem = b.dependency("zchem", .{
        .target = target,
        .optimize = .ReleaseSafe,
        .@"pg-config" = pg_config,
    });
    step.dependOn(&zchem.builder.top_level_steps.get("pg").?.step);
}
