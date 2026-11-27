//! The doc comments of the source of a machine, by the name Zig gives what
//! each documents, for the header. Zig can't read a doc comment at compile
//! time, so `uim-gen` reads the files of the machine's module and adds each
//! here, and the header writes the doc comment of each type, field, case and
//! word it declares.
//!
//! `@typeName` of a type declared in a file is the file's path below the
//! folder of its module's root, its folders and its name without `.zig`
//! joined by dots, then the declarations it is in: `types.Area` for `Area`
//! of `types.zig`, `app.texts.Words` for `Words` of `app/texts.zig`, and
//! `machine.State` for `State` of the root file `machine.zig`.
//! `test/type_names_spike_test.zig` holds that. A field, a case and a
//! function have the name of their type, a dot and their own name:
//! `types.Area.changes`, `types.Area.help`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;

/// Doc comments by name; the text of each without its `///`, its lines
/// joined by a newline.
pub const Docs = struct {
    arena: std.heap.ArenaAllocator,
    texts: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// Docs that hold none yet.
    pub fn init(gpa: Allocator) Docs {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(docs: *Docs) void {
        docs.arena.deinit();
        docs.* = undefined;
    }

    /// The doc comment of what Zig names `name`, or null for none.
    pub fn of(docs: *const Docs, name: []const u8) ?[]const u8 {
        return docs.texts.get(name);
    }

    /// Adds the doc comments of the source of a file whose declarations Zig
    /// names `prefix` and a dot, `types` for `types.zig`. A source that
    /// doesn't parse adds what it can.
    pub fn add(docs: *Docs, prefix: []const u8, source: [:0]const u8) Allocator.Error!void {
        const gpa = docs.arena.child_allocator;
        var tree = try Ast.parse(gpa, source, .{});
        defer tree.deinit(gpa);
        const adding: Adding = .{ .docs = docs, .a = docs.arena.allocator(), .tree = &tree };
        try adding.members(prefix, tree.rootDecls());
    }
};

/// The files that may declare what Zig names `name`, each with the prefix
/// of its names, the longest path first: `a/b.zig` with `a.b` and `a.zig`
/// with `a` for `a.b.C`. A name of a type made by a function, which has a
/// parenthesis, is in no file.
pub fn filesOf(a: Allocator, name: []const u8) Allocator.Error![]const File {
    if (std.mem.indexOfAny(u8, name, "()") != null) return &.{};
    var out: std.ArrayList(File) = .empty;
    var end = name.len;
    while (std.mem.lastIndexOfScalar(u8, name[0..end], '.')) |dot| : (end = dot) {
        const prefix = name[0..dot];
        const path = try std.mem.concat(a, u8, &.{ prefix, ".zig" });
        std.mem.replaceScalar(u8, path, '.', '/');
        path[path.len - ".zig".len] = '.';
        try out.append(a, .{ .path = path, .prefix = prefix });
    }
    return out.items;
}

pub const File = struct { path: []const u8, prefix: []const u8 };

const Adding = struct {
    docs: *Docs,
    a: Allocator,
    tree: *const Ast,

    /// Adds the doc comment of each member of a container named `prefix`.
    fn members(adding: Adding, prefix: []const u8, nodes: []const Ast.Node.Index) Allocator.Error!void {
        const tree = adding.tree;
        for (nodes) |node| {
            if (tree.fullVarDecl(node)) |decl| {
                const name = try adding.named(prefix, decl.ast.mut_token + 1);
                try adding.put(name, decl.firstToken());
                const init = decl.ast.init_node.unwrap() orelse continue;
                var buffer: [2]Ast.Node.Index = undefined;
                if (tree.fullContainerDecl(&buffer, init)) |container| try adding.members(name, container.ast.members);
            } else if (tree.fullContainerField(node)) |field| {
                try adding.put(try adding.named(prefix, field.ast.main_token), field.firstToken());
            } else {
                var buffer: [1]Ast.Node.Index = undefined;
                const proto = tree.fullFnProto(&buffer, node) orelse continue;
                const name_token = proto.name_token orelse continue;
                try adding.put(try adding.named(prefix, name_token), proto.firstToken());
            }
        }
    }

    /// `prefix`, a dot and the identifier `token`, `@"x"` as `x`.
    fn named(adding: Adding, prefix: []const u8, token: Ast.TokenIndex) Allocator.Error![]const u8 {
        var name = adding.tree.tokenSlice(token);
        if (std.mem.startsWith(u8, name, "@\"")) name = name[2 .. name.len - 1];
        return std.mem.concat(adding.a, u8, &.{ prefix, ".", name });
    }

    /// Puts the doc comment before the token `first` under `name`, if it has one.
    fn put(adding: Adding, name: []const u8, first: Ast.TokenIndex) Allocator.Error!void {
        const tree = adding.tree;
        var start = first;
        while (start > 0 and tree.tokenTag(start - 1) == .doc_comment) start -= 1;
        if (start == first) return;
        var text: std.ArrayList(u8) = .empty;
        for (start..first) |token| {
            var line = tree.tokenSlice(@intCast(token))["///".len..];
            if (std.mem.startsWith(u8, line, " ")) line = line[1..];
            if (token != start) try text.append(adding.a, '\n');
            try text.appendSlice(adding.a, std.mem.trimEnd(u8, line, " \t\r"));
        }
        try adding.docs.texts.put(adding.a, name, text.items);
    }
};

test "the doc comments of a file, by the names Zig gives what they document" {
    var docs: Docs = .init(std.testing.allocator);
    defer docs.deinit();
    try docs.add("types",
        \\/// An area.
        \\/// Of two lines.
        \\pub const Area = enum {
        \\    /// The changes.
        \\    changes,
        \\    history,
        \\
        \\    /// Its help.
        \\    pub fn help(area: Area) []const u8 {
        \\        return @tagName(area);
        \\    }
        \\};
        \\
        \\const Outer = struct {
        \\    /// Inner.
        \\    const Inner = struct {
        \\        /// A field.
        \\        @"x y": u32,
        \\    };
        \\};
    );
    try std.testing.expectEqualStrings("An area.\nOf two lines.", docs.of("types.Area").?);
    try std.testing.expectEqualStrings("The changes.", docs.of("types.Area.changes").?);
    try std.testing.expectEqual(null, docs.of("types.Area.history"));
    try std.testing.expectEqualStrings("Its help.", docs.of("types.Area.help").?);
    try std.testing.expectEqualStrings("Inner.", docs.of("types.Outer.Inner").?);
    try std.testing.expectEqualStrings("A field.", docs.of("types.Outer.Inner.x y").?);
    try std.testing.expectEqual(null, docs.of("types.Outer"));
}

test "the files that may declare a name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const files = try filesOf(arena.allocator(), "app.texts.Words");
    try std.testing.expectEqual(2, files.len);
    try std.testing.expectEqualStrings("app/texts.zig", files[0].path);
    try std.testing.expectEqualStrings("app.texts", files[0].prefix);
    try std.testing.expectEqualStrings("app.zig", files[1].path);
    try std.testing.expectEqualStrings("app", files[1].prefix);
    try std.testing.expectEqual(0, (try filesOf(arena.allocator(), "types.List(u8)")).len);
}
