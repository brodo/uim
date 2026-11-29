//! The core of the shelf as a library with a C ABI (uim/docs/getting-started.md, section 6): the
//! project `uim.abi.exportAll` exports under the prefix `shelf`, which the header `uim-gen`
//! writes describes. A shell in C, Swift or anything else that calls C links it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Core = @import("core.zig").Core;
const Store = @import("store.zig").Store;
const Host = uim.Host(M);

// doc:begin project
/// What the C ABI makes of the settings a shell creates the core with: the app core and the
/// executor of its effects, on the folder the settings name.
const Project = struct {
    gpa: Allocator,
    io: std.Io,
    folder: std.Io.Dir,
    core: Core,
    store: Store,
    table: [2]Host.Route,

    pub const machine = M;

    pub fn create(gpa: Allocator, io: std.Io, settings: M.Settings) !*Project {
        const p = try gpa.create(Project);
        errdefer gpa.destroy(p);
        const folder = try std.Io.Dir.cwd().openDir(io, settings.folder, .{});
        p.* = .{
            .gpa = gpa,
            .io = io,
            .folder = folder,
            .core = .init(gpa),
            .store = .{ .dir = folder },
            .table = undefined,
        };
        p.table = Host.routesOf(&.{ .@"Shelf.Read", .@"Shelf.Write" }, &p.store);
        return p;
    }

    pub fn destroy(p: *Project) void {
        p.core.deinit();
        p.folder.close(p.io);
        p.gpa.destroy(p);
    }

    pub fn app(p: *Project) uim.Runtime(M).App {
        return .of(&p.core);
    }

    pub fn routes(p: *Project) []const Host.Route {
        return &p.table;
    }
};

comptime {
    uim.abi.exportAll(Project, "shelf");
}
// doc:end
