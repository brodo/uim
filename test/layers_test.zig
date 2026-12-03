//! The library's own layers (docs/architecture.md, section 1): what a
//! machine is written in and compiled into, and the runtime on it, do no
//! IO; the simulator runs the seeds of an exploration on threads, and a session through a host, on
//! threads or on its scheduler, an `Io` of fibers for threading and the time, and what names its
//! sessions as the process ends handles a signal and writes to the standard error, and the file a
//! session keeps its history in writes to a directory, and the page that guards a task's stack is
//! protected; the host
//! runs threads and timers and no IO of an app's own; the C ABI sits on the host, and records a session in a
//! message log when a shell asks it to. The build copies `src/` beside
//! this file, so `@embedFile` reads it, and gives the copy's path as
//! `sources`, so that a test reads its folder and finds a file with no layer.

const std = @import("std");
const uim = @import("uim");

const Layer = enum {
    /// What a program's root file declares of the library. The check is given the root file of
    /// no program, so the layer refuses nothing: it holds one file, which reads a constant.
    program,
    /// What an app core states is sometimes so, and the record a runtime installs on the thread.
    assertions,
    /// What a machine is written in, what it is compiled into and checked by,
    /// and the store of its forms.
    machine,
    /// The C structs of Zig values.
    c_layout,
    runtime,
    simulator,
    /// What names the sessions that run as the process ends: it handles the signal of an abort
    /// and writes to the standard error; the file a session keeps its history in, which
    /// the process leaves as it ends; and the page that guards a task's stack on the scheduler,
    /// which ends the process where the stack overflows.
    crash,
    /// The log that records the messages of a session and replays them.
    message_log,
    host,
    /// The functions a shell calls, around the host.
    c_abi,
    /// What writes the C header of a machine.
    header,
    /// What a project imports: everything.
    library,
    /// `uim-gen`, a program run at build time.
    tool,
    /// What a test of a project checks its layers and its machine's stacks with; it prints what
    /// it finds.
    testing,
};

const check = uim.layers.Layering(Layer);

fn file(comptime path: []const u8, layer: Layer) check.File {
    return .of(path, layer, @embedFile("src/" ++ path));
}

const files = [_]check.File{
    file("options.zig", .program),
    file("assertions.zig", .assertions),
    file("def.zig", .machine),
    file("machine.zig", .machine),
    file("check.zig", .machine),
    file("stacks.zig", .machine),
    file("compile.zig", .machine),
    file("digest.zig", .machine),
    file("typed.zig", .machine),
    file("must.zig", .machine),
    file("form_store.zig", .machine),
    file("cabi.zig", .c_layout),
    file("runtime.zig", .runtime),
    file("sim.zig", .simulator),
    file("scheduled.zig", .simulator),
    file("sanitizer.zig", .simulator),
    file("sessions.zig", .crash),
    file("kept.zig", .crash),
    file("guard.zig", .crash),
    file("message_log.zig", .message_log),
    file("host.zig", .host),
    file("abi.zig", .c_abi),
    file("header.zig", .header),
    file("docs.zig", .header),
    file("layers.zig", .testing),
    file("stacks_expect.zig", .testing),
    .ofModule("uim", "root.zig", .library, @embedFile("src/root.zig")),
    file("gen_main.zig", .tool),
};

const rules: std.enums.EnumFieldStruct(Layer, check.Rules, null) = .{
    .program = .{ .imports = &.{}, .modules = &.{"root"}, .io = .any, .reads_process = true },
    .assertions = .{ .imports = &.{.program}, .io = .none },
    .machine = .{ .imports = &.{ .assertions, .machine }, .io = .none },
    .c_layout = .{ .imports = &.{}, .io = .none },
    .runtime = .{ .imports = &.{ .assertions, .machine }, .io = .none },
    .simulator = .{
        .imports = &.{ .assertions, .machine, .runtime, .message_log, .host, .simulator, .crash },
        .io = .threads,
    },
    .crash = .{ .imports = &.{.assertions}, .io = .any },
    .message_log = .{ .imports = &.{ .machine, .runtime }, .io = .none },
    .host = .{ .imports = &.{ .assertions, .machine, .runtime }, .io = .threads },
    .c_abi = .{ .imports = &.{ .machine, .c_layout, .runtime, .message_log, .host }, .io = .threads },
    .header = .{ .imports = &.{ .assertions, .machine, .c_layout, .runtime, .c_abi, .header }, .io = .none },
    .library = .{
        .imports = &.{
            .program, .assertions, .machine, .c_layout, .runtime, .simulator, .crash, .message_log,
            .host,    .c_abi,      .header,  .testing,
        },
        .io = .none,
    },
    .tool = .{ .imports = &.{}, .modules = &.{ "uim", "machine" }, .io = .any, .reads_process = true },
    .testing = .{ .imports = &.{.machine}, .io = .any },
};

test "each layer of the library keeps to its imports and its IO" {
    try check.expectNone(&files, rules);
}

test "every file of the library has its layer" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sources = @import("layers_paths").sources;
    const folder = try std.fs.path.join(arena.allocator(), &.{ sources, "src" });
    const read = try check.readFolder(arena.allocator(), std.testing.io, .cwd(), .{
        .dir = folder,
        .path = "src",
        .layer = .library,
    });
    for (read) |found| {
        for (files) |f| {
            if (std.mem.eql(u8, found.path["src/".len..], f.path)) break;
        } else {
            std.debug.print("{s} has no layer\n", .{found.path});
            return error.LayerViolated;
        }
    }
    try std.testing.expectEqual(files.len, read.len);
}

/// A namespace of a project that holds a type of the library's simulator.
const HoldsSimulator = struct {
    pub const Settings = struct { sim: uim.sim.Options };
};

test "a type of the library is known by its path when a project names the module" {
    const refuses_sim: check.Rules = .{ .imports = &.{}, .io = .none, .refused = &.{"uim.sim"} };
    const found = comptime check.typeViolationsKnowing(refuses_sim, &.{.{ .name = "uim", .root = uim }}, &.{
        HoldsSimulator,
    });
    try std.testing.expectEqual(1, found.len);
    try std.testing.expectEqualStrings(@typeName(HoldsSimulator) ++ ".Settings.sim holds uim.sim.Options", found[0]);
    try std.testing.expectEqual(0, comptime check.typeViolations(refuses_sim, &.{HoldsSimulator}).len);
}

/// A chain of types made in a loop at compile time, each holding a pointer to the one before
/// and taking it in a public function that returns an array. The first holds IO.
const chain_length = 2000;
const chain = chain: {
    @setEvalBranchQuota(20 * chain_length);
    var links: [chain_length]type = undefined;
    links[0] = struct { io: std.Io };
    for (1..chain_length) |i| {
        const Before = links[i - 1];
        links[i] = struct {
            before: ?*const Before,
            pub fn take(link: Before) [i % 7 + 1]u8 {
                _ = link;
                return @splat(0);
            }
        };
    }
    break :chain links;
};

test "the check by type walks a chain of types as long as a project makes, and raises its own limit" {
    const Last = chain[chain_length - 1];
    const found = comptime check.typeViolations(rules.machine, &.{Last});
    try std.testing.expectEqual(1, found.len);
    const gpa = std.testing.allocator;
    var words: std.ArrayList(u8) = .empty;
    defer words.deinit(gpa);
    try words.appendSlice(gpa, @typeName(Last));
    for (1..chain_length) |_| try words.appendSlice(gpa, ".before");
    try words.appendSlice(gpa, ".io holds std.Io");
    try std.testing.expectEqualStrings(words.items, found[0]);
}

test "the types of each layer hold no IO it may not do" {
    try check.expectTypes(rules.machine, &.{
        uim.def,     uim.machine, uim.check,      uim.stacks,
        uim.compile, uim.typed,   uim.form_store,
    });
    try check.expectTypes(rules.c_layout, &.{uim.cabi});
    try check.expectTypes(rules.runtime, &.{uim.runtime});
    try check.expectTypes(rules.simulator, &.{uim.sim});
    try check.expectTypes(rules.message_log, &.{uim.message_log});
    try check.expectTypes(rules.host, &.{uim.host});
    try check.expectTypes(rules.c_abi, &.{uim.abi});
    try check.expectTypes(rules.header, &.{ uim.header, uim.docs });
}
