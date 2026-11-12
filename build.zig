const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The library: machine tables, loader, generator and runtime.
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

    const test_step = b.step("test", "Run tests");
    const lib_tests = b.addTest(.{ .root_module = uim });
    test_step.dependOn(&b.addRunArtifact(lib_tests).step);
    for ([_][]const u8{
        "test/load_test.zig", "test/check_test.zig", "test/runtime_test.zig",
        "test/oom_test.zig",  "test/sim_test.zig",   "test/host_test.zig",
    }) |path| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(path),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "uim", .module = uim }},
            }),
        });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}

/// A machine file compiled to Zig.
pub const Machine = struct {
    /// The generated source file.
    source: std.Build.LazyPath,
    /// A module of that file, which imports `uim`.
    module: *std.Build.Module,
};

/// For the build script of a project that depends on this package: runs
/// `uim-gen` on `machine_file` whenever it changes. `name` names the generated
/// file, `<name>.zig`.
///
///     const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
///     const machine = @import("uim").addMachine(b, uim_dep, "app_machine", b.path("ui.json"));
///     exe.root_module.addImport("app_machine", machine.module);
pub fn addMachine(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    name: []const u8,
    machine_file: std.Build.LazyPath,
) Machine {
    const run = b.addRunArtifact(uim_dep.artifact("uim-gen"));
    run.addFileArg(machine_file);
    const source = run.addOutputFileArg(b.fmt("{s}.zig", .{name}));
    return .{
        .source = source,
        .module = b.createModule(.{
            .root_source_file = source,
            .imports = &.{.{ .name = "uim", .module = uim_dep.module("uim") }},
        }),
    };
}
