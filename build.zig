const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const machine_path = b.option(
        std.Build.LazyPath,
        "machine",
        "Machine file to compile (default: ../docs/ux/gitdesk-ui.json)",
    ) orelse b.path("../docs/ux/gitdesk-ui.json");

    // The library: machine tables, generator and (later) the runtime.
    const uim = b.addModule("uim", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // uim-gen runs at build time, so it is built for the host.
    const gen_exe = b.addExecutable(.{
        .name = "uim-gen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gen_main.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "uim", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = b.graph.host,
                .optimize = optimize,
            }) }},
        }),
    });
    b.installArtifact(gen_exe);

    // The GitDesk machine, generated from the machine file on every build.
    const gen_run = b.addRunArtifact(gen_exe);
    gen_run.addFileArg(machine_path);
    const machine_zig = gen_run.addOutputFileArg("gitdesk_machine.zig");
    const machine_mod = b.addModule("gitdesk_machine", .{
        .root_source_file = machine_zig,
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "uim", .module = uim }},
    });

    const gen_step = b.step("gen", "Generate the machine and install it to zig-out/src");
    gen_step.dependOn(&b.addInstallFile(machine_zig, "src/gitdesk_machine.zig").step);

    const test_step = b.step("test", "Run tests");
    const lib_tests = b.addTest(.{ .root_module = uim });
    test_step.dependOn(&b.addRunArtifact(lib_tests).step);
    const machine_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/gitdesk_machine_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "gitdesk_machine", .module = machine_mod },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(machine_tests).step);
    const runtime_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/runtime_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "gitdesk_machine", .module = machine_mod },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);
}
