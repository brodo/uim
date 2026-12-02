//! What the check of the layers sees where IO hides, planted one thing to a file (docs/architecture.md,
//! section 5): behind a pointer, in a generic function, in a private declaration, in a constant
//! whose value is an expression, under a name `@field` computes, in a nested container, behind a
//! module the check isn't given, and in an instance of a generic type of a module it knows. Each
//! is refused, by the source or by type; what stays unseen is planted too, and passes.

const std = @import("std");
const uim = @import("uim");

const Layer = enum { core, io };
const check = uim.layers.Layering(Layer);
const rules: std.enums.EnumFieldStruct(Layer, check.Rules, null) = .{
    .core = .{ .imports = &.{ .core, .io }, .modules = &.{"lib"}, .io = .none },
    .io = .{ .imports = &.{.io}, .io = .any, .reads_process = true },
};

fn expectFound(files: []const check.File, expected: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try check.violations(arena.allocator(), files, rules);
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |e, f| {
        try std.testing.expectEqualStrings(e, try std.fmt.allocPrint(arena.allocator(), "{f}", .{f}));
    }
}

test "IO behind an *anyopaque is refused where the file casts it back, and a call through a pointer is not" {
    try expectFound(&.{
        .of("core.zig", .core,
            \\const std = @import("std");
            \\pub const Job = struct { context: *anyopaque, run: *const fn (*anyopaque) void };
            \\fn start(job: Job) void { job.run(job.context); }
            \\fn cast(context: *anyopaque) void { const io: *std.Io = @ptrCast(@alignCast(context)); _ = io; }
        ),
    }, &.{
        "core.zig:4: core.zig uses std.Io, which its layer core may not",
    });
}

test "IO in a generic function, an anytype's body and a type made in a function is refused by its name" {
    try expectFound(&.{
        .of("core.zig", .core,
            \\const std = @import("std");
            \\fn each(items: anytype) void { for (items) |_| std.Thread.yield() catch {}; }
            \\fn Kept(comptime T: type) type { return struct { value: T, dir: std.Io.Dir }; }
            \\fn made() void { const Local = struct { file: std.Io.File }; _ = Local; }
        ),
    }, &.{
        "core.zig:2: core.zig uses std.Thread.yield, which its layer core may not",
        "core.zig:3: core.zig uses std.Io.Dir, which its layer core may not",
        "core.zig:4: core.zig uses std.Io.File, which its layer core may not",
    });
}

test "IO in a private declaration is refused by its name" {
    try expectFound(&.{
        .of("core.zig", .core,
            \\const Files = @import("std").Io.File;
            \\const Hidden = struct { file: Files };
        ),
    }, &.{
        "core.zig:1: core.zig uses std.Io.File, which its layer core may not",
        "core.zig:2: core.zig uses std.Io.File, which its layer core may not",
    });
}

test "IO a constant names in an expression, in a nested container or under a computed name is refused" {
    try expectFound(&.{
        .of("core.zig", .core,
            \\const io = @import("io.zig");
            \\const std = @import("std");
            \\const name = "Thr" ++ "ead";
            \\fn f() void { _ = io.Picked.Dir; _ = io.Nested.Io.File; _ = @field(std, name); }
        ),
        .of("io.zig", .io,
            \\const std = @import("std");
            \\pub const Picked = if (@import("builtin").is_test) std.Io else void;
            \\pub const Nested = struct {
            \\    pub const Io = std.Io;
            \\};
        ),
    }, &.{
        "core.zig:4: core.zig uses std.Io.Dir, which its layer core may not",
        "core.zig:4: core.zig uses std.Io.File, which its layer core may not",
        "core.zig:4: core.zig uses a name of std that it computes, which may be std.Io, which its layer core may not",
    });
}

test "a module whose root file the check isn't given is refused, and one it is given is followed" {
    const uses = "const lib = @import(\"lib\"); fn f() void { _ = lib.Io.Dir; }";
    try expectFound(&.{.of("core.zig", .core, uses)}, &.{
        "core.zig:1: core.zig imports the module lib, whose root file the check isn't given, so what it " ++
            "re-exports isn't followed",
    });
    try expectFound(&.{
        .of("core.zig", .core, uses),
        .ofModule("lib", "lib/root.zig", .io, "pub const Io = @import(\"std\").Io;"),
    }, &.{
        "core.zig:1: core.zig uses std.Io.Dir, which its layer core may not",
    });
}

/// A machine for an instance of the library's host.
const M = uim.Compiled(.{
    .start = .to(.Home),
    .texts = struct {
        pub const title = "Home";
    },
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{} }},
});

/// A namespace of a project that holds an instance of a generic type of the library, and takes
/// IO through an `anytype` and a pointer to a function, which no type names.
const HoldsInstance = struct {
    pub const Kept = struct { host: ?*uim.Host(M) };
    pub fn generic(io: anytype) void {
        _ = io;
    }
    pub const Job = struct { context: *anyopaque, run: *const fn (*anyopaque) void };
};

test "an instance of a generic type of a module the check knows is known by the path of its function" {
    const refuses_host: check.Rules = .{
        .imports = &.{},
        .io = .any,
        .reads_process = true,
        .refused = &.{"uim.host"},
    };
    const found = comptime check.typeViolationsKnowing(refuses_host, &.{.{ .name = "uim", .root = uim }}, &.{
        HoldsInstance,
    });
    try std.testing.expectEqual(1, found.len);
    try std.testing.expectEqualStrings(@typeName(HoldsInstance) ++ ".Kept.host holds uim.host.Host", found[0]);
    // Not known, the instance is looked into, as a type of the project is.
    try std.testing.expectEqual(0, comptime check.typeViolations(refuses_host, &.{HoldsInstance}).len);
}
