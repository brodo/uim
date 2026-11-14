const std = @import("std");
const runtime_machines = @import("test/runtime_machines.zig");
const sim_machines = @import("test/sim_machines.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Machine files are written in Ziggy and their types in Ziggy schema, both
    // laid out by `ziggy fmt`.
    const ziggy_dep = b.dependency("ziggy", .{});
    const ziggy = ziggy_dep.module("ziggy");
    const machine_files: []const std.Build.LazyPath = &.{
        b.path("test/typed.ziggy"), b.path("test/generated.ziggy"), b.path("test/host.ziggy"),
        b.path("test/oom.ziggy"),
    };
    b.step("fmt", "Lay out the machine files with ziggy fmt")
        .dependOn(fmtOf(b, ziggy_dep.artifact("ziggy"), machine_files, false));

    // The library an app links: the machine tables, the runtime, the host,
    // the C ABI and the simulator. It doesn't read Ziggy.
    const uim = b.addModule("uim", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // uim-gen runs at build time, so it and the compiler in it are built for
    // the host. Only the compiler reads Ziggy.
    const gen_exe = b.addExecutable(.{
        .name = "uim-gen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/compiler/main.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "compiler", .module = compilerModule(b, ziggy, b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = b.graph.host,
                .optimize = optimize,
            })) }},
        }),
    });
    b.installArtifact(gen_exe);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(fmtOf(b, ziggy_dep.artifact("ziggy"), machine_files, true));
    const lib_tests = b.addTest(.{ .root_module = uim });
    test_step.dependOn(&b.addRunArtifact(lib_tests).step);

    // The compiler's own tests, and those of what it reports and writes.
    const compiler = compilerModule(b, ziggy, uim);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = compiler })).step);
    for ([_][]const u8{
        "test/load_test.zig",  "test/check_test.zig",
        "test/gen_c_test.zig", "test/compiler_oom_test.zig",
    }) |path| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(path),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "compiler", .module = compiler },
                    .{ .name = "uim", .module = uim },
                },
            }),
        });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    // A machine whose types become C structs, and the header of its ABI as
    // a C compiler reads it. The test calls the core through that header.
    const typed_file = b.path("test/typed.ziggy");
    const typed = machineOf(b, gen_exe, uim, "typed_machine", typed_file);
    const typed_header = b.addTranslateC(.{
        .root_source_file = headerOf(b, gen_exe, "typed.h", typed_file, "t"),
        .target = target,
        .optimize = optimize,
    });
    const typed_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/typed_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "typed_machine", .module = typed.module },
                .{ .name = "typed_h", .module = typed_header.createModule() },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(typed_tests).step);

    // The Zig types of the same machine's executors, run through a host.
    const executor_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/typed_executor_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "typed_machine", .module = typed.module },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(executor_tests).step);

    // The generated code of a machine: conditions in every place, Context,
    // Payload and the unions of the hooks.
    const generated = machineOf(b, gen_exe, uim, "generated_machine", b.path("test/generated.ziggy"));
    const generated_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/generated_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "generated_machine", .module = generated.module },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(generated_tests).step);

    // The typed runtime on small machines, each generated from the text in
    // test/runtime_machines.zig.
    const runtime_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/runtime_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    addMachines(b, gen_exe, uim, runtime_tests, "rt", &runtime_machines.machines, runtime_machines.types);
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);

    // The host and the C ABI on a machine with operations in every mode.
    const host_machine = machineOf(b, gen_exe, uim, "host_machine", b.path("test/host.ziggy"));
    const host_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/host_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "host_machine", .module = host_machine.module },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(host_tests).step);

    // Random sessions on small machines, each generated from the text in
    // test/sim_machines.zig.
    const sim_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/sim_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    addMachines(b, gen_exe, uim, sim_tests, "sim", &sim_machines.machines, sim_machines.types);
    test_step.dependOn(&b.addRunArtifact(sim_tests).step);

    // A session of the runtime in which each allocation fails once.
    const oom_machine = machineOf(b, gen_exe, uim, "oom_machine", b.path("test/oom.ziggy"));
    const oom_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/oom_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "oom_machine", .module = oom_machine.module },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(oom_tests).step);
}

/// The compiler as a module, for the target of `uim`: it imports Ziggy and
/// the tables of `uim`.
fn compilerModule(b: *std.Build, ziggy: *std.Build.Module, uim: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/compiler/root.zig"),
        .target = uim.resolved_target,
        .optimize = uim.optimize,
        .imports = &.{
            .{ .name = "ziggy", .module = ziggy },
            .{ .name = "uim", .module = uim },
        },
    });
}

/// Generates each of `machines`, which have a `name` and a `text`, with the
/// types file `types`, and lets `tests` import it as `<prefix>_<name>`.
fn addMachines(
    b: *std.Build,
    gen_exe: *std.Build.Step.Compile,
    uim: *std.Build.Module,
    tests: *std.Build.Step.Compile,
    prefix: []const u8,
    machines: anytype,
    types: []const u8,
) void {
    const texts = b.addWriteFiles();
    for (machines) |machine| {
        const file = texts.add(b.fmt("{s}_{s}.ziggy", .{ prefix, machine.name }), machine.text);
        const types_file = texts.add(b.fmt("{s}_{s}.ziggy-schema", .{ prefix, machine.name }), types);
        const run = b.addRunArtifact(gen_exe);
        run.addFileInput(types_file);
        run.addFileArg(file);
        const name = b.fmt("{s}_{s}", .{ prefix, machine.name });
        tests.root_module.addImport(name, b.createModule(.{
            .root_source_file = run.addOutputFileArg(b.fmt("{s}.zig", .{name})),
            .imports = &.{.{ .name = "uim", .module = uim }},
        }));
    }
}

/// A machine file compiled to Zig.
pub const Machine = struct {
    /// The generated source file.
    source: std.Build.LazyPath,
    /// A module of that file. The machine's imports `uim`.
    module: *std.Build.Module,
};

/// The types file of a machine file: the same path with `-schema` after it,
/// such as `ui.ziggy-schema` for `ui.ziggy`. `machine_file` is a file of the
/// project's source tree.
pub fn typesFile(b: *std.Build, machine_file: std.Build.LazyPath) std.Build.LazyPath {
    return switch (machine_file) {
        .src_path => |p| .{ .src_path = .{ .owner = p.owner, .sub_path = b.fmt("{s}-schema", .{p.sub_path}) } },
        else => @panic("a machine file must be a file of the source tree"),
    };
}

/// A run of uim-gen on `machine_file`, which reads its types file too.
fn genRun(b: *std.Build, gen_exe: *std.Build.Step.Compile, machine_file: std.Build.LazyPath) *std.Build.Step.Run {
    const run = b.addRunArtifact(gen_exe);
    run.addFileInput(typesFile(b, machine_file));
    return run;
}

/// For the build script of a project that depends on this package: runs
/// `uim-gen` on `machine_file` and its types file whenever they change.
/// `name` names the generated file, `<name>.zig`.
///
///     const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
///     const machine = @import("uim").addMachine(b, uim_dep, "app_machine", b.path("ui.ziggy"));
///     exe.root_module.addImport("app_machine", machine.module);
pub fn addMachine(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    name: []const u8,
    machine_file: std.Build.LazyPath,
) Machine {
    return machineOf(b, uim_dep.artifact("uim-gen"), uim_dep.module("uim"), name, machine_file);
}

fn machineOf(
    b: *std.Build,
    gen_exe: *std.Build.Step.Compile,
    uim: *std.Build.Module,
    name: []const u8,
    machine_file: std.Build.LazyPath,
) Machine {
    const run = genRun(b, gen_exe, machine_file);
    run.addFileArg(machine_file);
    const source = run.addOutputFileArg(b.fmt("{s}.zig", .{name}));
    return .{
        .source = source,
        .module = b.createModule(.{
            .root_source_file = source,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    };
}

/// For the build script of a project that depends on this package: runs
/// `uim-gen --header` on `machine_file` and its types file whenever they
/// change and returns the C header, called `name`, of the ABI that
/// `uim.abi.exportAll` exports under `prefix`.
///
///     const header = @import("uim").addMachineHeader(b, uim_dep, "app.h", b.path("ui.ziggy"), "app");
///     b.getInstallStep().dependOn(&b.addInstallHeaderFile(header, "app.h").step);
pub fn addMachineHeader(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    name: []const u8,
    machine_file: std.Build.LazyPath,
    prefix: []const u8,
) std.Build.LazyPath {
    return headerOf(b, uim_dep.artifact("uim-gen"), name, machine_file, prefix);
}

fn headerOf(
    b: *std.Build,
    gen_exe: *std.Build.Step.Compile,
    name: []const u8,
    machine_file: std.Build.LazyPath,
    prefix: []const u8,
) std.Build.LazyPath {
    const run = genRun(b, gen_exe, machine_file);
    run.addArg("--header");
    run.addArg(b.fmt("--prefix={s}", .{prefix}));
    run.addFileArg(machine_file);
    return run.addOutputFileArg(name);
}

/// For the build script of a project that depends on this package: lays out
/// `machine_files` and their types files with `ziggy fmt`, in place. With
/// `check` it changes nothing and fails if a file is not laid out.
///
///     const files: []const std.Build.LazyPath = &.{b.path("ui.ziggy")};
///     b.step("fmt", "Lay out the machine file").dependOn(@import("uim").addMachineFmt(b, uim_dep, files, false));
///     test_step.dependOn(@import("uim").addMachineFmt(b, uim_dep, files, true));
pub fn addMachineFmt(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    machine_files: []const std.Build.LazyPath,
    check: bool,
) *std.Build.Step {
    return fmtOf(b, uim_dep.builder.dependency("ziggy", .{}).artifact("ziggy"), machine_files, check);
}

fn fmtOf(
    b: *std.Build,
    ziggy_exe: *std.Build.Step.Compile,
    machine_files: []const std.Build.LazyPath,
    check: bool,
) *std.Build.Step {
    const run = b.addRunArtifact(ziggy_exe);
    run.addArg("fmt");
    if (check) run.addArg("--check");
    for (machine_files) |file| {
        run.addFileArg(file);
        run.addFileArg(typesFile(b, file));
    }
    // Writing the files is what the step is for.
    run.has_side_effects = !check;
    return &run.step;
}

/// For the build script of a project that depends on this package: runs
/// `uim-gen --json` on `machine_file` and its types file whenever they change
/// and returns the machine's JSON form, called `name`. `schema`, if given,
/// becomes its root `$schema`.
pub fn addMachineJson(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    name: []const u8,
    machine_file: std.Build.LazyPath,
    schema: ?[]const u8,
) std.Build.LazyPath {
    const run = genRun(b, uim_dep.artifact("uim-gen"), machine_file);
    run.addArg("--json");
    if (schema) |ref| run.addArg(b.fmt("--schema={s}", .{ref}));
    run.addFileArg(machine_file);
    return run.addOutputFileArg(name);
}
