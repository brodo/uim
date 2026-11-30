//! A machine whose header holds what typed_machine.zig's doesn't, for the shells of
//! test/header/shapes.c and shapes.cpp: a struct that holds by value a struct that holds a list
//! of it, lists of strings and of numbers, and strings and numbers as the values of an effect,
//! a subject, a notification, an error and a source.

const uim = @import("uim");

/// A folder, with the files in it: reached first, it holds `File` through a list alone, so the
/// header defines it before `File`, which holds a folder by value.
pub const Folder = struct {
    name: []const u8,
    files: []const File = &.{},
};

pub const File = struct {
    name: []const u8,
    in: Folder,
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .errors = &.{.{ .name = .any, .do = .stay }},
    .other_errors = &.{.@"Fs.Busy"},
    .error_data = &.{.{ .name = .@"Fs.Gone", .type = []const u8 }},
    .notifications = &.{
        .{ .name = .counted, .type = u32 },
        .{ .name = .flagged, .type = bool },
        .{ .name = .named, .type = []const u8 },
    },
    .sources = &.{.{ .name = .Watch, .posts = &.{.named}, .request = []const u8 }},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .lists = &.{
            .{ .name = .names, .type = []const u8 },
            .{ .name = .sizes, .type = u64 },
            .{ .name = .ratios, .type = f64 },
        },
        .actions = &.{
            .{ .name = .open, .do = .stay, .payload = Folder },
            .{ .name = .read, .do = .to(.@"Op.Read") },
        },
    }},
    .subject = []const u8,
    .operations = &.{.{
        .name = .@"Op.Read",
        .then = .stay,
        .subject = true,
        .request = []const u8,
        .effects = &.{.@"Fs.Read"},
    }},
    .effects = &.{.{ .name = .@"Fs.Read", .request = []const u8, .result = []const u8, .progress = u32 }},
};

pub const M = uim.Compiled(machine);
