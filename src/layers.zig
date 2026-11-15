//! Checks a project's layers from its source (uim/docs/architecture.md,
//! section 1): which files each layer may import, which modules, and how much
//! IO its files may do. A test lists every file with its layer and source,
//! which `@embedFile` reads, and gets back what breaks a rule.
//!
//!     const Layer = enum { core, executors };
//!     const check = uim.layers.Layering(Layer);
//!     const files = [_]check.File{
//!         .of("app.zig", .core, @embedFile("src/app.zig")),
//!         .of("exec.zig", .executors, @embedFile("src/exec.zig")),
//!     };
//!     try check.expectNone(&files, .{
//!         .core = .{ .imports = &.{.core}, .modules = &.{"uim"}, .io = .none },
//!         .executors = .{ .imports = &.{.executors}, .io = .any },
//!     });
//!
//! What a file uses is read from its tokens, so comments and strings don't
//! count. A path is a chain of names that begins at a module, such as
//! `std.Io.Dir`, or at a constant that names one (`const Io = std.Io;` makes
//! `Io.Dir` the same path). A rule names a path and everything under it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Token = std.zig.Token;

/// How much IO the files of a layer may do.
pub const Io = enum {
    /// None: no `std.Io` but its `Writer` and `Reader`, no threads, files,
    /// network, processes, clock or randomness of the system, no `@cImport`
    /// and no `extern` function or variable. The runtime and an app core.
    none,
    /// Threads and timers on an `Io`, but no files, network or processes. A
    /// host and the C ABI around it.
    threads,
    /// Any. Executors.
    any,
};

/// What `Io.none` refuses, and what it allows inside it.
const pure_refused = [_][]const u8{
    "std.Io",         "std.Thread", "std.atomic",        "std.fs",
    "std.process",    "std.os",     "std.posix",         "std.c",
    "std.time",       "std.net",    "std.crypto.random", "std.debug.print",
    "std.testing.io", "std.http",
};
const pure_allowed = [_][]const u8{ "std.Io.Writer", "std.Io.Reader", "std.fs.path" };

/// What `Io.threads` refuses, and what it allows inside it.
const threads_refused = [_][]const u8{
    "std.fs",      "std.Io.Dir", "std.Io.File", "std.Io.net", "std.net",
    "std.process", "std.os",     "std.posix",   "std.c",      "std.http",
};
const threads_allowed = [_][]const u8{"std.fs.path"};

/// What reads the process a core runs in: its arguments, its environment, its
/// working directory and its user (ADR 0056).
const process_refused = [_][]const u8{
    "std.process.Init",                   "std.process.Args",                "std.process.currentPath",
    "std.process.currentPathAlloc",       "std.process.getUserInfo",         "std.process.posixGetUserInfo",
    "std.process.executablePath",         "std.process.executablePathAlloc", "std.process.executableDirPath",
    "std.process.executableDirPathAlloc", "std.process.openExecutable",      "std.os.environ",
    "std.os.argv",                        "std.c.environ",                   "std.c.getenv",
    "std.posix.getenv",
};

/// A rule that `path` breaks, or null.
fn refusedBy(path: []const u8, refused: []const []const u8, allowed: []const []const u8) ?[]const u8 {
    for (allowed) |a| if (under(path, a)) return null;
    for (refused) |r| if (under(path, r)) return r;
    return null;
}

/// Whether `path` is `prefix` or a name under it.
fn under(path: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, path, prefix) and
        (path.len == prefix.len or path[prefix.len] == '.');
}

pub fn Layering(comptime Layer: type) type {
    return struct {
        /// The rules of one layer.
        pub const Rules = struct {
            /// The layers whose files a file of this one may import, by path.
            /// A layer that isn't listed, its own too, may not be imported.
            imports: []const Layer,
            /// The modules it may import by name, besides `std` and `builtin`.
            modules: []const []const u8 = &.{},
            io: Io,
            /// Whether it may read the process it runs in (ADR 0056).
            reads_process: bool = false,
            /// More paths it may not use, such as a module's namespace.
            refused: []const []const u8 = &.{},
        };

        pub const File = struct {
            /// The path of the file, relative to the others, as an import names it.
            path: []const u8,
            layer: Layer,
            source: [:0]const u8,

            pub fn of(path: []const u8, layer: Layer, source: [:0]const u8) File {
                return .{ .path = path, .layer = layer, .source = source };
            }
        };

        pub const Violation = struct {
            path: []const u8,
            line: usize,
            what: []const u8,

            pub fn format(v: Violation, w: *std.Io.Writer) std.Io.Writer.Error!void {
                try w.print("{s}:{d}: {s}", .{ v.path, v.line, v.what });
            }
        };

        /// What the files break of the rules, in the memory of `arena`.
        pub fn violations(
            arena: Allocator,
            files: []const File,
            rules: std.enums.EnumFieldStruct(Layer, Rules, null),
        ) Allocator.Error![]Violation {
            var out: std.ArrayList(Violation) = .empty;
            for (files) |file| {
                const rule = ruleOf(rules, file.layer);
                const uses = try scan(arena, file.source);
                for (uses.imports) |use| {
                    try checkImport(arena, &out, files, file, rule, use);
                }
                for (uses.paths) |use| {
                    const refused = switch (rule.io) {
                        .none => refusedBy(use.text, &pure_refused, &pure_allowed),
                        .threads => refusedBy(use.text, &threads_refused, &threads_allowed),
                        .any => null,
                    } orelse (if (rule.reads_process) null else refusedBy(use.text, &process_refused, &.{})) orelse
                        refusedBy(use.text, rule.refused, &.{});
                    if (refused != null) try out.append(arena, .{
                        .path = file.path,
                        .line = use.line,
                        .what = try std.fmt.allocPrint(arena, "{s} uses {s}, which its layer {t} may not", .{
                            file.path, use.text, file.layer,
                        }),
                    });
                }
                if (rule.io == .none) for (uses.foreign) |line| {
                    try out.append(arena, .{
                        .path = file.path,
                        .line = line,
                        .what = try std.fmt.allocPrint(arena, "{s} calls foreign code, which its layer {t} may not", .{
                            file.path, file.layer,
                        }),
                    });
                };
            }
            return out.items;
        }

        /// Fails the test with every violation of the rules.
        pub fn expectNone(files: []const File, rules: std.enums.EnumFieldStruct(Layer, Rules, null)) !void {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            const found = try violations(arena.allocator(), files, rules);
            for (found) |v| std.debug.print("{f}\n", .{v});
            if (found.len != 0) return error.LayerViolated;
        }

        fn ruleOf(rules: std.enums.EnumFieldStruct(Layer, Rules, null), layer: Layer) Rules {
            switch (layer) {
                inline else => |l| return @field(rules, @tagName(l)),
            }
        }

        fn checkImport(
            arena: Allocator,
            out: *std.ArrayList(Violation),
            files: []const File,
            file: File,
            rule: Rules,
            use: Use,
        ) Allocator.Error!void {
            if (!std.mem.endsWith(u8, use.text, ".zig")) {
                if (std.mem.eql(u8, use.text, "std") or std.mem.eql(u8, use.text, "builtin")) return;
                for (rule.modules) |module| if (std.mem.eql(u8, use.text, module)) return;
                return out.append(arena, .{
                    .path = file.path,
                    .line = use.line,
                    .what = try std.fmt.allocPrint(arena, "{s} imports the module {s}, which its layer {t} may not", .{
                        file.path, use.text, file.layer,
                    }),
                });
            }
            const target = try resolve(arena, file.path, use.text);
            const imported = for (files) |f| {
                if (std.mem.eql(u8, f.path, target)) break f;
            } else return out.append(arena, .{
                .path = file.path,
                .line = use.line,
                .what = try std.fmt.allocPrint(arena, "{s} imports {s}, which has no layer", .{ file.path, target }),
            });
            if (std.mem.indexOfScalar(Layer, rule.imports, imported.layer) == null) try out.append(arena, .{
                .path = file.path,
                .line = use.line,
                .what = try std.fmt.allocPrint(arena, "{s} of the layer {t} imports {s} of the layer {t}", .{
                    file.path, file.layer, target, imported.layer,
                }),
            });
        }
    };
}

/// The path of `import`, relative to the directory of `from`.
fn resolve(arena: Allocator, from: []const u8, import: []const u8) Allocator.Error![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var dirs = std.mem.splitScalar(u8, from, '/');
    while (dirs.next()) |part| try parts.append(arena, part);
    _ = parts.pop();
    var names = std.mem.splitScalar(u8, import, '/');
    while (names.next()) |part| {
        if (std.mem.eql(u8, part, "..")) {
            _ = parts.pop();
        } else if (!std.mem.eql(u8, part, ".")) {
            try parts.append(arena, part);
        }
    }
    return std.mem.join(arena, "/", parts.items);
}

const Use = struct { text: []const u8, line: usize };

const Uses = struct {
    /// What each `@import` names.
    imports: []const Use,
    /// The paths that begin at a module.
    paths: []const Use,
    /// The lines of each `@cImport` and each `extern` function or variable.
    foreign: []const usize,
};

const Alias = struct { name: []const u8, path: []const u8 };

fn scan(arena: Allocator, source: [:0]const u8) Allocator.Error!Uses {
    var tokens: std.ArrayList(Token) = .empty;
    var tokenizer: std.zig.Tokenizer = .init(source);
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        try tokens.append(arena, token);
    }
    const ts = tokens.items;
    const text = struct {
        fn of(src: [:0]const u8, t: Token) []const u8 {
            return src[t.loc.start..t.loc.end];
        }
    }.of;

    var line_of: LineOf = .{ .source = source };
    var imports: std.ArrayList(Use) = .empty;
    var foreign: std.ArrayList(usize) = .empty;
    // The constants that name a module, or a path that begins at one.
    var aliases: std.ArrayList(Alias) = .empty;
    var paths: std.ArrayList(Use) = .empty;

    var i: usize = 0;
    while (i < ts.len) : (i += 1) {
        const t = ts[i];
        switch (t.tag) {
            .builtin => {
                const name = text(source, t);
                if (std.mem.eql(u8, name, "@cImport")) {
                    try foreign.append(arena, line_of.at(t.loc.start));
                } else if (std.mem.eql(u8, name, "@import") and i + 3 < ts.len and
                    ts[i + 1].tag == .l_paren and ts[i + 2].tag == .string_literal and ts[i + 3].tag == .r_paren)
                {
                    const literal = text(source, ts[i + 2]);
                    const imported = literal[1 .. literal.len - 1];
                    try imports.append(arena, .{ .text = imported, .line = line_of.at(t.loc.start) });
                    if (std.mem.endsWith(u8, imported, ".zig")) continue;
                    // `@import("std").Io.Dir`, and `const std = @import("std");`.
                    const chain = try chainAt(arena, source, ts, i + 4, imported);
                    if (chain.end > i + 4) {
                        try paths.append(arena, .{ .text = chain.path, .line = line_of.at(t.loc.start) });
                    }
                    if (aliasName(source, ts, i)) |alias| {
                        try aliases.append(arena, .{ .name = alias, .path = chain.path });
                    }
                }
            },
            .keyword_extern => {
                const next = if (i + 1 < ts.len) ts[i + 1].tag else .eof;
                switch (next) {
                    .keyword_struct, .keyword_union, .keyword_enum, .keyword_opaque => {},
                    else => try foreign.append(arena, line_of.at(t.loc.start)),
                }
            },
            .identifier => {
                if (i > 0 and ts[i - 1].tag == .period) continue;
                const root = text(source, t);
                const base = for (aliases.items) |a| {
                    if (std.mem.eql(u8, a.name, root)) break a.path;
                } else continue;
                const chain = try chainAt(arena, source, ts, i + 1, base);
                try paths.append(arena, .{ .text = chain.path, .line = line_of.at(t.loc.start) });
                if (aliasName(source, ts, i)) |alias| {
                    if (chain.end < ts.len and ts[chain.end].tag == .semicolon) {
                        try aliases.append(arena, .{ .name = alias, .path = chain.path });
                    }
                }
                i = chain.end - 1;
            },
            else => {},
        }
    }
    return .{ .imports = imports.items, .paths = paths.items, .foreign = foreign.items };
}

/// `base` followed by the names of `.name` tokens from `start` on, and the
/// index of the first token after them.
fn chainAt(
    arena: Allocator,
    source: [:0]const u8,
    ts: []const Token,
    start: usize,
    base: []const u8,
) Allocator.Error!struct { path: []const u8, end: usize } {
    var path = base;
    var j = start;
    while (j + 1 < ts.len and ts[j].tag == .period and ts[j + 1].tag == .identifier) : (j += 2) {
        path = try std.mem.concat(arena, u8, &.{ path, ".", source[ts[j + 1].loc.start..ts[j + 1].loc.end] });
    }
    return .{ .path = path, .end = j };
}

/// `name` if the tokens before `i` are `const name =`.
fn aliasName(source: [:0]const u8, ts: []const Token, i: usize) ?[]const u8 {
    if (i < 3) return null;
    if (ts[i - 1].tag != .equal or ts[i - 2].tag != .identifier or ts[i - 3].tag != .keyword_const) return null;
    return source[ts[i - 2].loc.start..ts[i - 2].loc.end];
}

/// Line numbers of offsets that only grow.
const LineOf = struct {
    source: []const u8,
    offset: usize = 0,
    line: usize = 1,

    fn at(l: *LineOf, offset: usize) usize {
        while (l.offset < offset) : (l.offset += 1) {
            if (l.source[l.offset] == '\n') l.line += 1;
        }
        return l.line;
    }
};

const Test = enum { pure, threads, io };
const T = Layering(Test);
const test_rules: std.enums.EnumFieldStruct(Test, T.Rules, null) = .{
    .pure = .{ .imports = &.{.pure}, .modules = &.{"lib"}, .io = .none, .refused = &.{"lib.host"} },
    .threads = .{ .imports = &.{ .pure, .threads }, .io = .threads },
    .io = .{ .imports = &.{ .pure, .io }, .io = .any, .reads_process = true },
};

fn expectViolations(files: []const T.File, expected: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try T.violations(arena.allocator(), files, test_rules);
    var got: std.ArrayList([]const u8) = .empty;
    for (found) |v| try got.append(arena.allocator(), try std.fmt.allocPrint(arena.allocator(), "{f}", .{v}));
    try std.testing.expectEqual(expected.len, got.items.len);
    for (expected, got.items) |e, g| try std.testing.expectEqualStrings(e, g);
}

test "a file that keeps to its layer breaks nothing" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const std = @import("std");
            \\const lib = @import("lib");
            \\const b = @import("sub/b.zig");
            \\// std.Io.Dir in a comment, and "std.process.Init" in a string.
            \\fn f(w: *std.Io.Writer) void { _ = w; _ = std.fs.path.basename("x"); _ = lib.Machine; }
            \\const S = extern struct { x: u8 };
        ),
        .of("sub/b.zig", .pure, "const a = @import(\"../a.zig\");"),
        .of("c.zig", .threads, "const Io = @import(\"std\").Io; fn f(io: Io) void { _ = io; }"),
    }, &.{});
}

test "a pure file that does IO, through a name or an alias, breaks its layer" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const std = @import("std");
            \\const Io = std.Io;
            \\const Dir = Io.Dir;
            \\fn f() void { _ = std.Thread.spawn; _ = Dir; _ = @import("std").time.Instant; }
            \\extern fn getpid() c_int;
        ),
    }, &.{
        "a.zig:2: a.zig uses std.Io, which its layer pure may not",
        "a.zig:3: a.zig uses std.Io.Dir, which its layer pure may not",
        "a.zig:4: a.zig uses std.Thread.spawn, which its layer pure may not",
        "a.zig:4: a.zig uses std.Io.Dir, which its layer pure may not",
        "a.zig:4: a.zig uses std.time.Instant, which its layer pure may not",
        "a.zig:5: a.zig calls foreign code, which its layer pure may not",
    });
}

test "an import of a layer, a module or a file it may not breaks its layer" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const c = @import("c.zig"); const o = @import("other"); const n = @import("n.zig");
        ),
        .of("c.zig", .threads, "const a = @import(\"a.zig\");"),
    }, &.{
        "a.zig:1: a.zig of the layer pure imports c.zig of the layer threads",
        "a.zig:1: a.zig imports the module other, which its layer pure may not",
        "a.zig:1: a.zig imports n.zig, which has no layer",
    });
}

test "threads do no file IO, only a layer that may reads the process, and a refused path is refused" {
    try expectViolations(&.{
        .of("t.zig", .threads,
            \\const std = @import("std");
            \\fn f() void { _ = std.Io.File; _ = std.process.Init; _ = std.Io.Mutex; }
        ),
        .of("i.zig", .io, "const std = @import(\"std\"); fn f() void { _ = std.process.Init; _ = std.Io.Dir; }"),
        .of("p.zig", .pure, "const lib = @import(\"lib\"); const H = lib.host.Host;"),
    }, &.{
        "t.zig:2: t.zig uses std.Io.File, which its layer threads may not",
        "t.zig:2: t.zig uses std.process.Init, which its layer threads may not",
        "p.zig:1: p.zig uses lib.host.Host, which its layer pure may not",
    });
}
