//! What `uim-gen` relies on to find the doc comment of a type of the header
//! (docs/adr/0262-the-header-carries-the-doc-comments-of-the-source.md): Zig
//! names a type by the path of its file below the folder of its module's
//! root, its folders and its name without `.zig` joined by dots, then by the
//! declarations it is in. The root file of the module is named by its own
//! name, not the module's. A Zig that names otherwise fails here.

const std = @import("std");
const uim = @import("uim");
const deep = @import("type_names/deep.zig");

/// A type of the root file, in a namespace.
const Outer = struct {
    /// The type the test reads the doc comment of.
    const Inner = struct {
        /// A field of it.
        size: u32,
    };
};

fn Made(comptime T: type) type {
    return struct { value: T };
}

test "Zig names a type by its file's path below the module's folder and the declarations it is in" {
    try std.testing.expectEqualStrings("type_names_spike_test.Outer.Inner", @typeName(Outer.Inner));
    try std.testing.expectEqualStrings("type_names.deep.Deep", @typeName(deep.Deep));
    try std.testing.expectEqualStrings("type_names.deep.Deep.Nested", @typeName(deep.Deep.Nested));
    // An alias names the type where it is declared.
    try std.testing.expectEqualStrings("type_names.deep.Deep", @typeName(deep.Alias));
    // A type a function makes has a parenthesis, and is in no file.
    try std.testing.expect(std.mem.indexOfScalar(u8, @typeName(Made(u8)), '(') != null);
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqual(0, (try uim.docs.filesOf(arena.allocator(), @typeName(Made(u8)))).len);
}

test "the docs read from a file find the doc comment of a type by its name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var docs: uim.docs.Docs = .init(std.testing.allocator);
    defer docs.deinit();
    // The files `uim-gen` reads for the name, in the folder of the module's root.
    const sources = .{
        .{ "type_names_spike_test.zig", @embedFile("type_names_spike_test.zig") },
        .{ "type_names/deep.zig", @embedFile("type_names/deep.zig") },
    };
    inline for (.{ Outer.Inner, deep.Deep.Nested }) |T| {
        for (try uim.docs.filesOf(arena.allocator(), @typeName(T))) |file| inline for (sources) |source| {
            if (std.mem.eql(u8, source[0], file.path)) try docs.add(file.prefix, source[1]);
        };
    }
    const inner = @typeName(Outer.Inner);
    const nested = @typeName(deep.Deep.Nested);
    try std.testing.expectEqualStrings("The type the test reads the doc comment of.", docs.of(inner).?);
    try std.testing.expectEqualStrings("A field of it.", docs.of(inner ++ ".size").?);
    try std.testing.expectEqualStrings("A type in a namespace of a file in a folder.", docs.of(nested).?);
    try std.testing.expectEqualStrings("A case.", docs.of(nested ++ ".one").?);
}
