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
//! `Io.Dir` the same path, and so do `const Io: type = std.Io;` and
//! `@field(std, "Io")`). A chain that begins at a listed file, or at a module
//! whose root file is listed (`File.ofModule`), goes on through the constants
//! of that file: `b.Dir` is `std.Io.Dir` when `b.zig` has
//! `pub const Dir = std.Io.Dir;`. A rule names a path and everything under it.
//!
//! `readFolder` lists every file of a folder under one layer, read when the
//! test runs, so that a module of another package or a folder of a project's
//! own needs no line per file:
//!
//!     const lib = try check.readFolder(arena, std.testing.io, .cwd(), .{
//!         .dir = sources ++ "/lib",
//!         .path = "lib",
//!         .layer = .library,
//!         .root = .{ .module = "lib", .path = "root.zig" },
//!     });
//!
//! `expectTypes` checks a layer by type besides: what the public declarations
//! of its namespaces hold, take and return, whatever name the source gives it.
//! `expectTypesKnowing` knows the types of other modules than `std` by their
//! path too. A project names all the namespaces of a layer in one call, and
//! the check raises the compiler's limit of branches its own work needs.
//!
//! Zig shows a namespace's public declarations alone, so a module checks the
//! files its root imports privately from a test inside it: a file of the
//! module, which the root imports from a `test` declaration, imports the
//! module's files by path and gets the instances the module compiles. Its layer
//! is one the module's layer names in `test_imports`, which a `test`
//! declaration may import and no other code:
//!
//!     // app.zig, the root of the module
//!     test {
//!         _ = @import("app_types_test.zig");
//!     }
//!
//!     // app_types_test.zig, in a layer of its own
//!     const layers = @import("project_layers");
//!     test "the types of the app core hold no IO" {
//!         try layers.check.expectTypesKnowing(layers.rules.app, &layers.library, &.{
//!             @import("app.zig"),
//!             @import("app/steps.zig"),
//!         });
//!     }

const std = @import("std");
const Allocator = std.mem.Allocator;
const Token = std.zig.Token;

/// How much IO the files of a layer may do.
pub const Io = enum {
    /// None: no `std.Io` but its `Writer` and `Reader`, no threads, files,
    /// network, processes, clock or randomness of the system, no `@cImport`,
    /// no `extern` function or variable, no `@extern`, no inline assembly,
    /// and nothing that writes to the standard error by itself, as `std.log`
    /// and `std.debug.print` do. The runtime and an app core.
    none,
    /// Threads and timers on an `Io`, but no files, network or processes. A
    /// host and the C ABI around it.
    threads,
    /// Any. Executors.
    any,
};

/// What `Io.none` refuses, and what it allows inside it. The clock is `std.Io.Clock`, and
/// `std.time` holds only units and the calendar of `std.time.epoch`. What writes to the
/// standard error by itself is refused: `std.log` but its types, and what of `std.debug` prints,
/// dumps or locks the standard error; a panic and an assertion are not, which end the process.
const pure_refused = [_][]const u8{
    "std.Io",                         "std.Thread",                      "std.atomic",
    "std.fs",                         "std.process",                     "std.os",
    "std.posix",                      "std.c",                           "std.net",
    "std.crypto.random",              "std.testing.io",                  "std.http",
    "std.log",                        "std.debug.print",                 "std.debug.lockStderr",
    "std.debug.unlockStderr",         "std.debug.dumpHex",               "std.debug.dumpHexFallible",
    "std.debug.dumpStackTrace",       "std.debug.dumpCurrentStackTrace", "std.debug.dumpErrorReturnTrace",
    "std.debug.dumpStackPointerAddr", "std.debug.defaultHandleSegfault",
};
const pure_allowed = [_][]const u8{
    "std.Io.Writer", "std.Io.Reader", "std.fs.path", "std.log.Level", "std.log.ScopeLevel",
};

/// What `Io.threads` refuses, and what it allows inside it.
const threads_refused = [_][]const u8{
    "std.fs",      "std.Io.Dir", "std.Io.File", "std.Io.net", "std.net",
    "std.process", "std.os",     "std.posix",   "std.c",      "std.http",
};
const threads_allowed = [_][]const u8{"std.fs.path"};

/// What reads the process a core runs in: its arguments, its environment, its
/// working directory and its user.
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
            /// The layers whose files a `test` declaration of this one may import besides,
            /// anywhere in its body, such as the file of a module that checks the module's own
            /// files by type. An import anywhere else may not.
            test_imports: []const Layer = &.{},
            /// The modules it may import by name, besides `std` and `builtin`.
            modules: []const []const u8 = &.{},
            io: Io,
            /// Whether it may read the process it runs in.
            reads_process: bool = false,
            /// More paths it may not use, such as a module's namespace.
            refused: []const []const u8 = &.{},

            /// The rule that `path` breaks, or null.
            fn refusal(rule: Rules, path: []const u8) ?[]const u8 {
                const by_io: ?[]const u8 = switch (rule.io) {
                    .none => refusedBy(path, &pure_refused, &pure_allowed),
                    .threads => refusedBy(path, &threads_refused, &threads_allowed),
                    .any => null,
                };
                if (by_io) |r| return r;
                if (!rule.reads_process) {
                    if (refusedBy(path, &process_refused, &.{})) |r| return r;
                }
                return refusedBy(path, rule.refused, &.{});
            }
        };

        pub const File = struct {
            /// The path of the file, relative to the others, as an import names it.
            path: []const u8,
            layer: Layer,
            source: [:0]const u8,
            /// The module the file is the root of, if any: a chain that begins
            /// at the module goes on through the constants of the file.
            module: ?[]const u8 = null,

            pub fn of(path: []const u8, layer: Layer, source: [:0]const u8) File {
                return .{ .path = path, .layer = layer, .source = source };
            }

            /// The root file of `module`.
            pub fn ofModule(module: []const u8, path: []const u8, layer: Layer, source: [:0]const u8) File {
                return .{ .path = path, .layer = layer, .source = source, .module = module };
            }
        };

        /// A folder whose files, in it and in the folders under it, are all of one layer.
        pub const Folder = struct {
            /// Where the folder is, for `readFolder`: absolute, or relative to the directory
            /// it is given.
            dir: []const u8,
            /// The folder's path, as the paths of the other files name it: its files are
            /// `path/name.zig`.
            path: []const u8,
            layer: Layer,
            /// The path in the folder of the root file of `module`, if the folder holds one.
            root: ?struct { module: []const u8, path: []const u8 } = null,
        };

        /// The `.zig` files of `folder` with their source, read with `io` into `arena`, in the
        /// order of their paths: a project lists a module or a folder of its own under one
        /// layer without naming each file, and still has every source to follow.
        /// `folder.dir` is relative to `base`, such as `std.Io.Dir.cwd()`.
        /// `error.NoRootFile` if the folder has no file at the path of `folder.root`.
        pub fn readFolder(arena: Allocator, io: std.Io, base: std.Io.Dir, folder: Folder) ![]File {
            var dir = try base.openDir(io, folder.dir, .{ .iterate = true });
            defer dir.close(io);
            var walker = try dir.walk(arena);
            defer walker.deinit();
            var out: std.ArrayList(File) = .empty;
            while (try walker.next(io)) |entry| {
                if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
                const inside = try arena.dupe(u8, entry.path);
                std.mem.replaceScalar(u8, inside, std.fs.path.sep, '/');
                const source = try dir.readFileAllocOptions(io, entry.path, arena, .unlimited, .of(u8), 0);
                const module: ?[]const u8 = if (folder.root) |r|
                    (if (std.mem.eql(u8, r.path, inside)) r.module else null)
                else
                    null;
                try out.append(arena, .{
                    .path = try std.mem.concat(arena, u8, &.{ folder.path, "/", inside }),
                    .layer = folder.layer,
                    .source = source,
                    .module = module,
                });
            }
            if (folder.root != null) for (out.items) |f| {
                if (f.module != null) break;
            } else return error.NoRootFile;
            std.mem.sort(File, out.items, {}, struct {
                fn less(_: void, a: File, b: File) bool {
                    return std.mem.lessThan(u8, a.path, b.path);
                }
            }.less);
            return out.items;
        }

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
            const scans = try arena.alloc(Uses, files.len);
            for (files, scans) |file, *uses| uses.* = try scan(arena, file.path, file.source);
            var out: std.ArrayList(Violation) = .empty;
            for (files, scans) |file, uses| {
                const rule = ruleOf(rules, file.layer);
                for (uses.imports) |use| {
                    try checkImport(arena, &out, files, file, rule, use);
                }
                for (uses.paths) |use| {
                    const named = for (try follow(arena, files, scans, use.text)) |path| {
                        if (rule.refusal(path) != null) break path;
                    } else continue;
                    try out.append(arena, .{
                        .path = file.path,
                        .line = use.line,
                        .what = try std.fmt.allocPrint(arena, "{s} uses {s}, which its layer {t} may not", .{
                            file.path, named, file.layer,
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

        /// What the public declarations of `namespaces` hold, take or return
        /// of what `rule` refuses, by type: a field, a parameter, a return
        /// type, a constant, through pointers, optionals, arrays, error unions
        /// and the fields of other types. A type of `std` is known by the path
        /// its name gives, and is not looked into; a type nested in a
        /// namespace is checked as a namespace too. A generic function, a
        /// body and an `anytype` say nothing, and nor does the function a
        /// pointer points at. A private declaration says nothing either: Zig
        /// shows a type's public declarations alone, even to its own file.
        ///
        /// A project names every namespace of a layer in one call. The work grows with the
        /// types and the places the walk reaches, and the walk raises the compiler's limit of
        /// backwards branches by that work itself, so the caller raises none for it.
        pub fn typeViolations(comptime rule: Rules, comptime namespaces: []const type) []const []const u8 {
            return typeViolationsKnowing(rule, &.{}, namespaces);
        }

        /// `typeViolations`, where a type of one of `modules` is known by its path too, as
        /// one of `std` is: a rule that refuses `lib.host` finds a type of `lib.host` by
        /// type. Unlike one of `std`, a type of a module that the rule doesn't refuse is
        /// looked into. Its work and its limit are those of `typeViolations`.
        pub fn typeViolationsKnowing(
            comptime rule: Rules,
            comptime modules: []const Module,
            comptime namespaces: []const type,
        ) []const []const u8 {
            return TypeCheck(rule, modules, namespaces).found;
        }

        /// The walk over `namespaces`, in a declaration of its own. Zig counts the backwards
        /// branches of all the compile-time work of one function together, such as a test
        /// that checks two layers; a declaration's value is evaluated apart, with a count of
        /// its own, so the limit the walk raises is its own.
        fn TypeCheck(
            comptime rule: Rules,
            comptime modules: []const Module,
            comptime namespaces: []const type,
        ) type {
            return struct {
                const found = walked: {
                    var walk: TypeWalk(rule, modules) = .{};
                    walk.walk(namespaces);
                    const walked = walk.found;
                    break :walked walked;
                };
            };
        }

        /// Fails the test with what `typeViolations` finds.
        pub fn expectTypes(comptime rule: Rules, comptime namespaces: []const type) !void {
            return expectTypesKnowing(rule, &.{}, namespaces);
        }

        /// Fails the test with what `typeViolationsKnowing` finds.
        pub fn expectTypesKnowing(
            comptime rule: Rules,
            comptime modules: []const Module,
            comptime namespaces: []const type,
        ) !void {
            const found = comptime typeViolationsKnowing(rule, modules, namespaces);
            inline for (found) |v| std.debug.print("{s}\n", .{v});
            if (found.len != 0) return error.LayerViolated;
        }

        /// The walk of the check by type. It keeps what is left to look at on a stack
        /// of its own, and pushes what a type holds last first, so it looks at the types depth
        /// first, each in the order of its declarations, fields and parameters, and reports a
        /// type where it first reaches it. It remembers the types it has seen in a `TypeSet`. A
        /// place is its parent and a step, made into words only for a type that breaks the rule.
        fn TypeWalk(comptime rule: Rules, comptime modules: []const Module) type {
            return struct {
                seen: TypeSet = .{},
                places: Grown(Place) = .{},
                todo: Grown(Item) = .{},
                found: []const []const u8 = &.{},
                /// The limit of backwards branches, raised by the walk's own work.
                limit: u32 = 1000,

                const Walk = @This();

                /// Where a type was reached: the place it was reached from, by its index in
                /// `places`, and how.
                const Place = struct { parent: u32, step: Step };
                const Step = union(enum) {
                    /// A namespace the project names, by its type name.
                    root: []const u8,
                    declaration: []const u8,
                    field: []const u8,
                    /// A parameter of a function, by its number from 1.
                    parameter: usize,
                    returns,
                };
                /// A type left to look at, and the place it was reached at.
                const Item = struct { T: type, place: u32, as: enum { namespace, value } };

                fn walk(comptime w: *Walk, comptime namespaces: []const type) void {
                    var i = namespaces.len;
                    while (i > 0) {
                        i -= 1;
                        const root = w.place(0, .{ .root = @typeName(namespaces[i]) });
                        w.push(.{ .T = namespaces[i], .place = root, .as = .namespace });
                    }
                    while (w.todo.pop()) |item| switch (item.as) {
                        .namespace => w.namespace(item.T, item.place),
                        .value => w.value(item.T, item.place),
                    };
                }

                /// Pushes the declarations of `T`, then `T` itself, so that `T` is looked at
                /// first and its declarations in their order.
                fn namespace(comptime w: *Walk, comptime T: type, comptime at: u32) void {
                    const decls = switch (@typeInfo(T)) {
                        inline .@"struct", .@"union", .@"enum", .@"opaque" => |info| info.decl_names,
                        else => &.{},
                    };
                    const prefix = @typeName(T) ++ ".";
                    var i = decls.len;
                    while (i > 0) {
                        i -= 1;
                        const name = decls[i];
                        const here = w.place(at, .{ .declaration = name });
                        // A variable has no value at compile time, only a type.
                        if (@TypeOf(@field(T, name)) != type) {
                            w.push(.{ .T = @TypeOf(@field(T, name)), .place = here, .as = .value });
                            continue;
                        }
                        const decl = @field(T, name);
                        const nested = std.mem.startsWith(u8, @typeName(decl), prefix);
                        w.push(.{ .T = decl, .place = here, .as = if (nested) .namespace else .value });
                    }
                    w.push(.{ .T = T, .place = at, .as = .value });
                }

                fn value(comptime w: *Walk, comptime T: type, comptime at: u32) void {
                    if (!w.seen.add(T)) return;
                    if (pathIn(T, "std", std)) |path| {
                        if (rule.refusal(path) != null) w.found = w.found ++ .{w.words(at) ++ " holds " ++ path};
                        return;
                    }
                    for (modules) |m| if (pathIn(T, m.name, m.root)) |path| {
                        if (rule.refusal(path) != null) {
                            w.found = w.found ++ .{w.words(at) ++ " holds " ++ path};
                            return;
                        }
                        break;
                    };
                    switch (@typeInfo(T)) {
                        .pointer => |p| w.push(.{ .T = p.child, .place = at, .as = .value }),
                        .optional => |o| w.push(.{ .T = o.child, .place = at, .as = .value }),
                        .array => |a| w.push(.{ .T = a.child, .place = at, .as = .value }),
                        .vector => |v| w.push(.{ .T = v.child, .place = at, .as = .value }),
                        .error_union => |e| w.push(.{ .T = e.payload, .place = at, .as = .value }),
                        .@"fn" => |f| {
                            if (f.return_type) |R| w.push(.{ .T = R, .place = w.place(at, .returns), .as = .value });
                            var n = f.param_types.len;
                            while (n > 0) : (n -= 1) if (f.param_types[n - 1]) |P| {
                                w.push(.{ .T = P, .place = w.place(at, .{ .parameter = n }), .as = .value });
                            };
                        },
                        inline .@"struct", .@"union" => |info| {
                            var n = info.field_names.len;
                            while (n > 0) {
                                n -= 1;
                                const here = w.place(at, .{ .field = info.field_names[n] });
                                w.push(.{ .T = info.field_types[n], .place = here, .as = .value });
                            }
                        },
                        else => {},
                    }
                }

                fn place(comptime w: *Walk, comptime parent: u32, comptime step: Step) u32 {
                    w.places.push(.{ .parent = parent, .step = step });
                    return @intCast(w.places.len - 1);
                }

                /// Pushes `item`, and raises the limit by the work of looking at it: an
                /// allowance, and one for each character of the type's name, which the
                /// table's hash reads, and `pathIn` once for `std` and once for each module.
                fn push(comptime w: *Walk, comptime item: Item) void {
                    w.raise(per_place + per_character * (1 + modules.len) * @typeName(item.T).len);
                    w.todo.push(item);
                }

                fn raise(comptime w: *Walk, comptime by: usize) void {
                    w.limit += by;
                    @setEvalBranchQuota(w.limit);
                }

                /// The words of the place at `at`, such as `Context.files.items` or
                /// `open, parameter 1,`: its chain of steps from the root.
                fn words(comptime w: *Walk, comptime at: u32) []const u8 {
                    var depth: usize = 1;
                    var p = at;
                    while (w.places.items[p].step != .root) : (depth += 1) {
                        w.raise(per_step);
                        p = w.places.items[p].parent;
                    }
                    var pieces: [depth][]const u8 = undefined;
                    var len: usize = 0;
                    p = at;
                    var i = depth;
                    while (i > 0) {
                        i -= 1;
                        w.raise(per_step);
                        const of = w.places.items[p];
                        pieces[i] = switch (of.step) {
                            .root => |name| name,
                            .declaration, .field => |name| "." ++ name,
                            .parameter => |n| std.fmt.comptimePrint(", parameter {d},", .{n}),
                            .returns => ", what it returns,",
                        };
                        len += pieces[i].len;
                        p = of.parent;
                    }
                    var text: [len]u8 = undefined;
                    var end: usize = 0;
                    for (pieces) |piece| {
                        w.raise(per_step);
                        @memcpy(text[end..][0..piece.len], piece);
                        end += piece.len;
                    }
                    const done = text;
                    return &done;
                }
            };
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
            const allowed = std.mem.indexOfScalar(Layer, rule.imports, imported.layer) != null or
                (use.in_test and std.mem.indexOfScalar(Layer, rule.test_imports, imported.layer) != null);
            if (!allowed) try out.append(arena, .{
                .path = file.path,
                .line = use.line,
                .what = try std.fmt.allocPrint(arena, "{s} of the layer {t} imports {s} of the layer {t}", .{
                    file.path, file.layer, target, imported.layer,
                }),
            });
        }

        /// The paths from a module that `text` names, as the constants of the
        /// files it goes through are followed: each one it passes, and the one
        /// it ends at. A path that ends at a declaration of a file names none
        /// past the last module it passed.
        fn follow(
            arena: Allocator,
            files: []const File,
            scans: []const Uses,
            text: []const u8,
        ) Allocator.Error![]const []const u8 {
            var named: std.ArrayList([]const u8) = .empty;
            var path = text;
            // A chain of constants longer than this goes round in a cycle.
            for (0..64) |_| {
                if (inFile(path)) |at| {
                    const index = for (files, 0..) |f, k| {
                        if (std.mem.eql(u8, f.path, at.file)) break k;
                    } else break;
                    if (at.rest.len == 0) break;
                    const end = std.mem.indexOfScalar(u8, at.rest, '.') orelse at.rest.len;
                    const target = for (scans[index].aliases) |a| {
                        if (std.mem.eql(u8, a.name, at.rest[0..end])) break a.path;
                    } else break;
                    path = try std.mem.concat(arena, u8, &.{ target, at.rest[end..] });
                } else {
                    try named.append(arena, path);
                    const end = std.mem.indexOfScalar(u8, path, '.') orelse path.len;
                    const root = for (files) |f| {
                        if (f.module) |m| if (std.mem.eql(u8, m, path[0..end])) break f;
                    } else break;
                    path = try std.mem.concat(arena, u8, &.{ try fileRoot(arena, root.path), path[end..] });
                }
            }
            return named.items;
        }
    };
}

/// The backwards branches the check by type allows itself for each place it reaches, besides
/// `per_character` for each character of the type's name there, once for `std` and once for
/// each module the walk knows types by, and `per_step` for each step of a place it makes into
/// words. About twice what a chain of 2000 types and a project's app core of 900 types need, so
/// that a walk that goes wrong still stops.
const per_place = 100;
const per_character = 12;
const per_step = 20;

/// A set of types at compile time: open addressing over `?type`, indexed by the hash of the
/// type's name and compared by `==`, so two types of one name are two entries. It doubles
/// when half full, into a new array that the rest of the evaluation points at.
const TypeSet = struct {
    slots: []?type = &.{},
    count: usize = 0,

    /// Adds `T`, and says whether it was new.
    fn add(comptime s: *TypeSet, comptime T: type) bool {
        if (2 * (s.count + 1) > s.slots.len) {
            var bigger: [@max(16, 2 * s.slots.len)]?type = @splat(null);
            for (s.slots) |slot| if (slot) |U| {
                _ = insert(&bigger, U);
            };
            s.slots = &bigger;
        }
        if (!insert(s.slots, T)) return false;
        s.count += 1;
        return true;
    }

    fn insert(comptime slots: []?type, comptime T: type) bool {
        const mask = slots.len - 1;
        var i: usize = @truncate(std.hash.Wyhash.hash(0, @typeName(T)) & mask);
        while (slots[i]) |slot| : (i = (i + 1) & mask) {
            if (slot == T) return false;
        }
        slots[i] = T;
        return true;
    }
};

/// A list at compile time that doubles into a new array when full.
fn Grown(comptime E: type) type {
    return struct {
        items: []E = &.{},
        len: usize = 0,

        fn push(comptime g: *@This(), comptime e: E) void {
            if (g.len == g.items.len) {
                var bigger: [@max(16, 2 * g.items.len)]E = undefined;
                @memcpy(bigger[0..g.len], g.items);
                g.items = &bigger;
            }
            g.items[g.len] = e;
            g.len += 1;
        }

        fn pop(comptime g: *@This()) ?E {
            if (g.len == 0) return null;
            g.len -= 1;
            return g.items[g.len];
        }
    };
}

/// A module whose types the check by type knows by their path: the name a path gives it,
/// as a project imports it, and its root namespace.
pub const Module = struct { name: []const u8, root: type };

/// The path of `T` in the module `name`, whose root namespace is `Root`, if `T` is
/// one of its types: the chain of names its type name gives, from `Root`, when that
/// chain leads to `T`. A type name is relative to its module, and may begin with
/// the name of the module's root. Null for an instance of a generic type, which is
/// looked into instead.
fn pathIn(comptime T: type, comptime name: []const u8, comptime Root: type) ?[]const u8 {
    if (T == Root) return name;
    const full = @typeName(T);
    if (std.mem.indexOfAny(u8, full, "()[]*?!") != null) return null;
    const root_name = @typeName(Root);
    const rest = if (std.mem.startsWith(u8, full, root_name ++ ".")) full[root_name.len + 1 ..] else full;
    var at: type = Root;
    var parts = std.mem.splitScalar(u8, rest, '.');
    while (parts.next()) |part| {
        switch (@typeInfo(at)) {
            .@"struct", .@"union", .@"enum", .@"opaque" => {},
            else => return null,
        }
        if (!@hasDecl(at, part)) return null;
        const decl = @field(at, part);
        if (@TypeOf(decl) != type) return null;
        at = decl;
    }
    return if (at == T) name ++ "." ++ rest else null;
}

/// How a path names the file at `path`: as the import of it.
fn fileRoot(arena: Allocator, path: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "@import(\"{s}\")", .{path});
}

/// The file a path begins at, and the names after it, or null if it begins
/// at a module.
fn inFile(path: []const u8) ?struct { file: []const u8, rest: []const u8 } {
    const prefix = "@import(\"";
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    const end = std.mem.indexOfPos(u8, path, prefix.len, "\")") orelse return null;
    const rest = path[end + 2 ..];
    return .{ .file = path[prefix.len..end], .rest = if (rest.len == 0) rest else rest[1..] };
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

const Use = struct {
    text: []const u8,
    line: usize,
    /// Whether it is inside the body of a `test` declaration.
    in_test: bool = false,
};

const Uses = struct {
    /// What each `@import` names, and whether a test imports it.
    imports: []const Use,
    /// The paths that begin at a module or a file.
    paths: []const Use,
    /// The lines of each `@cImport`, `@extern`, `asm` and `extern` function or variable.
    foreign: []const usize,
    /// The constants that name a module, a file, or a path from one.
    aliases: []const Alias,
};

const Alias = struct { name: []const u8, path: []const u8 };

/// What the file at `from` uses of its source.
fn scan(arena: Allocator, from: []const u8, source: [:0]const u8) Allocator.Error!Uses {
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
    var aliases: std.ArrayList(Alias) = .empty;
    var paths: std.ArrayList(Use) = .empty;
    // The index of the `}` that closes the body of the last `test` declaration the scan met: a
    // token after its keyword and before this one is inside a test.
    var test_end: usize = 0;

    var i: usize = 0;
    while (i < ts.len) : (i += 1) {
        const t = ts[i];
        switch (t.tag) {
            .keyword_test => if (i >= test_end) {
                test_end = testBodyEnd(ts, i) orelse test_end;
            },
            .builtin => {
                const name = text(source, t);
                if (std.mem.eql(u8, name, "@cImport") or std.mem.eql(u8, name, "@extern")) {
                    try foreign.append(arena, line_of.at(t.loc.start));
                } else if (std.mem.eql(u8, name, "@import") and i + 3 < ts.len and
                    ts[i + 1].tag == .l_paren and ts[i + 2].tag == .string_literal and ts[i + 3].tag == .r_paren)
                {
                    const literal = text(source, ts[i + 2]);
                    const imported = literal[1 .. literal.len - 1];
                    try imports.append(arena, .{
                        .text = imported,
                        .line = line_of.at(t.loc.start),
                        .in_test = i < test_end,
                    });
                    const base = if (std.mem.endsWith(u8, imported, ".zig"))
                        try fileRoot(arena, try resolve(arena, from, imported))
                    else
                        imported;
                    // `@import("std").Io.Dir`, and `const std = @import("std");`.
                    const chain = try chainAt(arena, source, ts, i + 4, base);
                    if (chain.end > i + 4) {
                        try paths.append(arena, .{ .text = chain.path, .line = line_of.at(t.loc.start) });
                    }
                    if (aliasName(source, ts, i)) |alias| {
                        try aliases.append(arena, .{ .name = alias, .path = chain.path });
                    }
                } else if (std.mem.eql(u8, name, "@field")) {
                    // `@field(std, "Io")` is `std.Io`.
                    const field = try fieldAt(arena, source, ts, i, aliases.items) orelse continue;
                    try paths.append(arena, .{ .text = field.path, .line = line_of.at(t.loc.start) });
                    if (aliasName(source, ts, i)) |alias| {
                        if (field.end < ts.len and ts[field.end].tag == .semicolon) {
                            try aliases.append(arena, .{ .name = alias, .path = field.path });
                        }
                    }
                    i = field.end - 1;
                }
            },
            .keyword_asm => try foreign.append(arena, line_of.at(t.loc.start)),
            .keyword_extern => {
                const next = if (i + 1 < ts.len) ts[i + 1].tag else .eof;
                switch (next) {
                    .keyword_struct, .keyword_union, .keyword_enum, .keyword_opaque => {},
                    else => try foreign.append(arena, line_of.at(t.loc.start)),
                }
            },
            .identifier => {
                if (i > 0 and ts[i - 1].tag == .period) continue;
                const base = aliasOf(aliases.items, text(source, t)) orelse continue;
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
    return .{
        .imports = imports.items,
        .paths = paths.items,
        .foreign = foreign.items,
        .aliases = aliases.items,
    };
}

/// The index of the `}` that closes the body of the `test` declaration whose keyword is at `i`,
/// or null if no body follows the keyword and its name. A brace in a string or a comment is no
/// token, so the count holds the braces of code alone.
fn testBodyEnd(ts: []const Token, i: usize) ?usize {
    var j = i + 1;
    if (j < ts.len and (ts[j].tag == .string_literal or ts[j].tag == .identifier)) j += 1;
    if (j >= ts.len or ts[j].tag != .l_brace) return null;
    var depth: usize = 0;
    while (j < ts.len) : (j += 1) switch (ts[j].tag) {
        .l_brace => depth += 1,
        .r_brace => {
            depth -= 1;
            if (depth == 0) return j;
        },
        else => {},
    };
    return null;
}

/// The path of the constant `name`, or null.
fn aliasOf(aliases: []const Alias, name: []const u8) ?[]const u8 {
    for (aliases) |a| if (std.mem.eql(u8, a.name, name)) return a.path;
    return null;
}

/// `@field(chain, "name")` and the names after it, at the builtin `i`, when
/// the chain begins at a constant and the name is a string; or null.
fn fieldAt(
    arena: Allocator,
    source: [:0]const u8,
    ts: []const Token,
    i: usize,
    aliases: []const Alias,
) Allocator.Error!?struct { path: []const u8, end: usize } {
    if (i + 2 >= ts.len or ts[i + 1].tag != .l_paren or ts[i + 2].tag != .identifier) return null;
    const base = aliasOf(aliases, source[ts[i + 2].loc.start..ts[i + 2].loc.end]) orelse return null;
    const chain = try chainAt(arena, source, ts, i + 3, base);
    const j = chain.end;
    if (j + 2 >= ts.len or ts[j].tag != .comma or ts[j + 1].tag != .string_literal or ts[j + 2].tag != .r_paren) {
        return null;
    }
    const literal = source[ts[j + 1].loc.start..ts[j + 1].loc.end];
    const field = try std.mem.concat(arena, u8, &.{ chain.path, ".", literal[1 .. literal.len - 1] });
    const after = try chainAt(arena, source, ts, j + 3, field);
    return .{ .path = after.path, .end = after.end };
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

/// `name` if the tokens before `i` are `const name =` or `const name: type =`.
fn aliasName(source: [:0]const u8, ts: []const Token, i: usize) ?[]const u8 {
    if (i < 3 or ts[i - 1].tag != .equal) return null;
    const typed = i >= 5 and ts[i - 2].tag == .identifier and
        std.mem.eql(u8, source[ts[i - 2].loc.start..ts[i - 2].loc.end], "type") and
        ts[i - 3].tag == .colon and ts[i - 4].tag == .identifier and ts[i - 5].tag == .keyword_const;
    const name = if (ts[i - 2].tag == .identifier and ts[i - 3].tag == .keyword_const)
        ts[i - 2]
    else if (typed)
        ts[i - 4]
    else
        return null;
    return source[name.loc.start..name.loc.end];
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
const Check = Layering(Test);
const test_rules: std.enums.EnumFieldStruct(Test, Check.Rules, null) = .{
    .pure = .{ .imports = &.{.pure}, .modules = &.{"lib"}, .io = .none, .refused = &.{"lib.host"} },
    .threads = .{ .imports = &.{ .pure, .threads, .io }, .io = .threads },
    .io = .{ .imports = &.{ .pure, .io }, .io = .any, .reads_process = true },
};

fn expectViolations(files: []const Check.File, expected: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try Check.violations(arena.allocator(), files, test_rules);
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
            \\fn f() void { _ = std.Thread.spawn; _ = Dir; _ = @import("std").Io.Clock.now; }
            \\extern fn getpid() c_int;
        ),
    }, &.{
        "a.zig:2: a.zig uses std.Io, which its layer pure may not",
        "a.zig:3: a.zig uses std.Io.Dir, which its layer pure may not",
        "a.zig:4: a.zig uses std.Thread.spawn, which its layer pure may not",
        "a.zig:4: a.zig uses std.Io.Dir, which its layer pure may not",
        "a.zig:4: a.zig uses std.Io.Clock.now, which its layer pure may not",
        "a.zig:5: a.zig calls foreign code, which its layer pure may not",
    });
}

test "a pure file that reaches foreign code by @extern or inline assembly breaks its layer" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const getpid = @extern(*const fn () callconv(.c) c_int, .{ .name = "getpid" });
            \\fn f() void {
            \\    asm volatile ("nop");
            \\}
        ),
    }, &.{
        "a.zig:1: a.zig calls foreign code, which its layer pure may not",
        "a.zig:3: a.zig calls foreign code, which its layer pure may not",
    });
}

test "a pure file that logs or writes to the standard error breaks its layer" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const std = @import("std");
            \\const log = std.log.scoped(.a);
            \\fn f(level: std.log.Level) void { _ = level; std.log.err("x", .{}); log.info("y", .{}); }
            \\fn g() void { std.debug.dumpCurrentStackTrace(.{}); _ = std.debug.lockStderr; std.debug.print("z", .{}); }
            \\fn h() void { std.debug.assert(true); std.debug.panic("w", .{}); }
        ),
    }, &.{
        "a.zig:2: a.zig uses std.log.scoped, which its layer pure may not",
        "a.zig:3: a.zig uses std.log.err, which its layer pure may not",
        "a.zig:4: a.zig uses std.debug.dumpCurrentStackTrace, which its layer pure may not",
        "a.zig:4: a.zig uses std.debug.lockStderr, which its layer pure may not",
        "a.zig:4: a.zig uses std.debug.print, which its layer pure may not",
    });
}

test "the units of std.time and the calendar of std.time.epoch are pure" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const std = @import("std");
            \\const epoch = std.time.epoch;
            \\fn f(secs: u64) epoch.YearAndDay {
            \\    _ = std.time.s_per_day;
            \\    return (epoch.EpochSeconds{ .secs = secs }).getEpochDay().calculateYearDay();
            \\}
        ),
    }, &.{});
}

test "an alias with a type, an alias of an import's member and @field are followed" {
    try expectViolations(&.{
        .of("a.zig", .pure,
            \\const io_mod = @import("std").Io;
            \\const Files: type = io_mod.File;
            \\const s = @import("std");
            \\const Threads = @field(s, "Thread");
            \\fn f() void { _ = Files.Reader; _ = Threads.Mutex; _ = @field(s.process, "Child"); }
        ),
    }, &.{
        "a.zig:1: a.zig uses std.Io, which its layer pure may not",
        "a.zig:2: a.zig uses std.Io.File, which its layer pure may not",
        "a.zig:4: a.zig uses std.Thread, which its layer pure may not",
        "a.zig:5: a.zig uses std.Io.File.Reader, which its layer pure may not",
        "a.zig:5: a.zig uses std.Thread.Mutex, which its layer pure may not",
        "a.zig:5: a.zig uses std.process.Child, which its layer pure may not",
    });
}

test "a name another file re-exports is followed into that file" {
    try expectViolations(&.{
        .of("t.zig", .threads,
            \\const e = @import("sub/e.zig");
            \\const D = e.Dir;
            \\fn f() void { _ = e.run; _ = e.Io.Mutex; _ = @import("sub/e.zig").Io.File; _ = e.Files.Reader; }
        ),
        .of("sub/e.zig", .io,
            \\const std = @import("std");
            \\pub const Dir = std.Io.Dir;
            \\pub const Io = std.Io;
            \\const again = @import("e.zig");
            \\pub const Files = again.Io.File;
            \\pub fn run() void {}
        ),
    }, &.{
        "t.zig:2: t.zig uses std.Io.Dir, which its layer threads may not",
        "t.zig:3: t.zig uses std.Io.File, which its layer threads may not",
        "t.zig:3: t.zig uses std.Io.File.Reader, which its layer threads may not",
    });
}

test "a module whose root file is listed is followed, and its own paths still count" {
    try expectViolations(&.{
        .of("p.zig", .pure,
            \\const lib = @import("lib");
            \\fn f() void { _ = lib.Io; _ = lib.host.Host; _ = lib.Machine; }
        ),
        .ofModule("lib", "lib/root.zig", .io,
            \\pub const Io = @import("std").Io;
            \\pub const host = @import("host.zig");
            \\pub const Machine = struct {};
        ),
        .of("lib/host.zig", .io, "pub const Host = struct {};"),
    }, &.{
        "p.zig:2: p.zig uses std.Io, which its layer pure may not",
        "p.zig:2: p.zig uses lib.host.Host, which its layer pure may not",
    });
}

test "constants that name each other in a cycle name nothing" {
    try expectViolations(&.{
        .of("a.zig", .pure, "const b = @import(\"b.zig\"); pub const X = b.Y; const z = X.Z;"),
        .of("b.zig", .pure, "const a = @import(\"a.zig\"); pub const Y = a.X;"),
    }, &.{});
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

test "a test may import a layer of test_imports at any depth of its body, and no other code may" {
    const Tested = enum { app, checks };
    const Tests = Layering(Tested);
    const rules: std.enums.EnumFieldStruct(Tested, Tests.Rules, null) = .{
        .app = .{ .imports = &.{.app}, .test_imports = &.{.checks}, .io = .none },
        .checks = .{ .imports = &.{.app}, .io = .none },
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try Tests.violations(arena.allocator(), &.{
        .of("app.zig", .app,
            \\test {
            \\    _ = @import("checks.zig");
            \\}
            \\test "named" { if (true) { const s = struct { const c = @import("checks.zig"); }; _ = s; } }
            \\test named { _ = "}"; // }
            \\    _ = @import("checks.zig");
            \\}
            \\const outside = @import("checks.zig");
            \\comptime { _ = @import("checks.zig"); }
            \\fn @"test"() void { _ = @import("checks.zig"); }
            \\const named = struct {};
        ),
        .of("checks.zig", .checks, "const app = @import(\"app.zig\");"),
    }, rules);
    const expected = [_][]const u8{
        "app.zig:8: app.zig of the layer app imports checks.zig of the layer checks",
        "app.zig:9: app.zig of the layer app imports checks.zig of the layer checks",
        "app.zig:10: app.zig of the layer app imports checks.zig of the layer checks",
    };
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |e, f| {
        try std.testing.expectEqualStrings(e, try std.fmt.allocPrint(arena.allocator(), "{f}", .{f}));
    }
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

/// Types that hold IO under names of their own.
const TypesWithIo = struct {
    const Elsewhere = struct {
        pub const Handle = std.Io;
    };
    pub const Context = struct {
        io: Elsewhere.Handle,
        out: *std.Io.Writer,
        gpa: Allocator,
        files: std.ArrayList(std.Io.File),
    };
    pub fn spawn(thread: ?*const std.Thread) void {
        _ = thread;
    }
    pub fn open() error{Failed}!std.Io.Dir {
        return error.Failed;
    }
    pub fn generic(x: anytype) void {
        _ = x;
    }
    pub const Node = struct {
        next: ?*Node,
        mutex: [2]std.Io.Mutex,
    };
    pub var child: ?std.process.Child = null;
};

/// Types that hold only what a pure layer may.
const PureTypes = struct {
    pub const Model = struct {
        out: *std.Io.Writer,
        reader: ?*std.Io.Reader,
        gpa: Allocator,
        items: std.ArrayList(u8),
        next: ?*Model,
    };
    pub fn step(model: *Model, gpa: Allocator) error{OutOfMemory}!void {
        _ = model;
        _ = gpa;
    }
};

test "a type that holds, takes or returns IO breaks its layer, whatever its name" {
    const name = @typeName(TypesWithIo);
    const found = comptime Check.typeViolations(test_rules.pure, &.{TypesWithIo});
    const expected = [_][]const u8{
        name ++ ".Context.io holds std.Io",
        name ++ ".Context.files.items holds std.Io.File",
        name ++ ".spawn, parameter 1, holds std.Thread",
        name ++ ".open, what it returns, holds std.Io.Dir",
        name ++ ".Node.mutex holds std.Io.Mutex",
        name ++ ".child holds std.process.Child",
    };
    try std.testing.expectEqual(expected.len, found.len);
    inline for (expected, found) |e, f| try std.testing.expectEqualStrings(e, f);
    try Check.expectTypes(test_rules.pure, &.{PureTypes});
}

test "a type is checked against the rules of its layer" {
    const name = @typeName(TypesWithIo);
    const found = comptime Check.typeViolations(test_rules.threads, &.{TypesWithIo});
    const expected = [_][]const u8{
        name ++ ".Context.files.items holds std.Io.File",
        name ++ ".open, what it returns, holds std.Io.Dir",
        name ++ ".child holds std.process.Child",
    };
    try std.testing.expectEqual(expected.len, found.len);
    inline for (expected, found) |e, f| try std.testing.expectEqualStrings(e, f);
    try Check.expectTypes(test_rules.io, &.{TypesWithIo});
}

/// A module, as a project imports it: its root namespace.
const Lib = struct {
    pub const host = struct {
        pub const Host = struct { jobs: u32 };
        pub const Job = struct { dir: std.Io.Dir };
    };
    pub const Machine = struct { name: []const u8, host: ?*host.Host };
};

/// Types that hold what a rule refuses of `Lib`, and a type of its own of the same name.
const UsesLib = struct {
    pub const Model = struct {
        machine: Lib.Machine,
        hosts: []const Lib.host.Host,
    };
    pub const host = struct {
        pub const Host = struct { id: u8 };
    };
    pub const mine: host.Host = .{ .id = 1 };
};

test "a type of a module the check knows is known by its path, and looked into" {
    const name = @typeName(UsesLib);
    const lib: []const Module = &.{.{ .name = "lib", .root = Lib }};
    const found = comptime Check.typeViolationsKnowing(test_rules.pure, lib, &.{UsesLib});
    const expected = [_][]const u8{
        name ++ ".Model.machine.host holds lib.host.Host",
    };
    try std.testing.expectEqual(expected.len, found.len);
    inline for (expected, found) |e, f| try std.testing.expectEqualStrings(e, f);
    // Not known, a type of the module is looked into, as one of the project.
    try std.testing.expectEqual(0, comptime Check.typeViolations(test_rules.pure, &.{UsesLib}).len);
    // The rules of threads refuse nothing of `lib`, so the walk looks into `lib.host.Job`.
    const job = comptime Check.typeViolationsKnowing(test_rules.threads, lib, &.{Lib.host});
    try std.testing.expectEqual(1, job.len);
    try std.testing.expectEqualStrings(@typeName(Lib.host) ++ ".Job.dir holds std.Io.Dir", job[0]);
}

test "a folder's files are of its layer, and its module's names are followed" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "lib/sub");
    try tmp.dir.writeFile(io, .{
        .sub_path = "lib/root.zig",
        .data = "pub const sub = @import(\"sub/deep.zig\"); pub const Io = @import(\"std\").Io;",
    });
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/sub/deep.zig", .data = "pub const Dir = @import(\"std\").Io.Dir;" });
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/notes.txt", .data = "not a source" });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const lib = try Check.readFolder(arena.allocator(), io, tmp.dir, .{
        .dir = "lib",
        .path = "vendor/lib",
        .layer = .io,
        .root = .{ .module = "lib", .path = "root.zig" },
    });
    try std.testing.expectEqual(2, lib.len);
    try std.testing.expectEqualStrings("vendor/lib/root.zig", lib[0].path);
    try std.testing.expectEqualStrings("lib", lib[0].module.?);
    try std.testing.expectEqualStrings("vendor/lib/sub/deep.zig", lib[1].path);
    try std.testing.expectEqual(null, lib[1].module);
    try expectViolations(&.{
        .of("p.zig", .pure, "const lib = @import(\"lib\"); const D = lib.sub.Dir;"),
        lib[0],
        lib[1],
    }, &.{
        "p.zig:1: p.zig uses std.Io.Dir, which its layer pure may not",
    });
    try std.testing.expectError(error.NoRootFile, Check.readFolder(arena.allocator(), io, tmp.dir, .{
        .dir = "lib",
        .path = "lib",
        .layer = .io,
        .root = .{ .module = "lib", .path = "main.zig" },
    }));
}
