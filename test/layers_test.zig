//! The library's own layers (docs/architecture.md, section 1): what a
//! machine is written in and compiled into, and the runtime and the
//! simulator on it, do no IO; the host runs threads and timers and no IO of
//! an app's own; the C ABI sits on the host, and records a session in a
//! message log when a shell asks it to. The build copies `src/` beside
//! this file, so `@embedFile` reads it.

const std = @import("std");
const uim = @import("uim");

const Layer = enum {
    /// What a machine is written in, what it is compiled into and checked by,
    /// and the store of its forms.
    machine,
    /// The C structs of Zig values.
    c_layout,
    runtime,
    simulator,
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
    /// What a test checks layers with; it prints what it finds.
    testing,
};

const check = uim.layers.Layering(Layer);

fn file(comptime path: []const u8, layer: Layer) check.File {
    return .of(path, layer, @embedFile("src/" ++ path));
}

const files = [_]check.File{
    file("def.zig", .machine),
    file("machine.zig", .machine),
    file("check.zig", .machine),
    file("compile.zig", .machine),
    file("typed.zig", .machine),
    file("must.zig", .machine),
    file("form_store.zig", .machine),
    file("cabi.zig", .c_layout),
    file("runtime.zig", .runtime),
    file("sim.zig", .simulator),
    file("message_log.zig", .message_log),
    file("host.zig", .host),
    file("abi.zig", .c_abi),
    file("header.zig", .header),
    file("layers.zig", .testing),
    .ofModule("uim", "root.zig", .library, @embedFile("src/root.zig")),
    file("gen_main.zig", .tool),
};

const rules: std.enums.EnumFieldStruct(Layer, check.Rules, null) = .{
    .machine = .{ .imports = &.{.machine}, .io = .none },
    .c_layout = .{ .imports = &.{}, .io = .none },
    .runtime = .{ .imports = &.{.machine}, .io = .none },
    .simulator = .{ .imports = &.{ .machine, .runtime }, .io = .none },
    .message_log = .{ .imports = &.{ .machine, .runtime }, .io = .none },
    .host = .{ .imports = &.{ .machine, .runtime }, .io = .threads },
    .c_abi = .{ .imports = &.{ .machine, .c_layout, .runtime, .message_log, .host }, .io = .threads },
    .header = .{ .imports = &.{ .machine, .c_layout, .runtime, .c_abi }, .io = .none },
    .library = .{
        .imports = &.{
            .machine, .c_layout, .runtime, .simulator, .message_log, .host, .c_abi, .header, .testing,
        },
        .io = .none,
    },
    .tool = .{ .imports = &.{}, .modules = &.{ "uim", "machine" }, .io = .any, .reads_process = true },
    .testing = .{ .imports = &.{}, .io = .any },
};

test "each layer of the library keeps to its imports and its IO" {
    try check.expectNone(&files, rules);
}

test "the types of each layer hold no IO it may not do" {
    try check.expectTypes(rules.machine, &.{ uim.def, uim.machine, uim.check, uim.compile, uim.typed, uim.form_store });
    try check.expectTypes(rules.c_layout, &.{uim.cabi});
    try check.expectTypes(rules.runtime, &.{uim.runtime});
    try check.expectTypes(rules.simulator, &.{uim.sim});
    try check.expectTypes(rules.message_log, &.{uim.message_log});
    try check.expectTypes(rules.host, &.{uim.host});
    try check.expectTypes(rules.c_abi, &.{uim.abi});
    try check.expectTypes(rules.header, &.{uim.header});
}
