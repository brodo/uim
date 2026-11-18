//! A machine that imports a module of the build's options beside `uim`, for
//! options_test.zig: its text of the version is the option's.

const uim = @import("uim");
const options = @import("machine_options");

/// What the app says, on every platform.
pub const texts = struct {
    pub const version = "Version " ++ options.version;
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .texts = texts,
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{} },
    },
};

pub const M = uim.Compiled(machine);
