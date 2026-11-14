//! The compiler of UI machines, which `uim-gen` runs: it reads a machine file
//! and its types file into a form of its own (machine.zig), checks it
//! (uim/docs/ui-machine-format.md), and writes the Zig file an app compiles,
//! the C header of its ABI, or the machine's JSON form. Only the compiler
//! reads Ziggy; what it writes needs the module `uim` and nothing else.

pub const machine = @import("machine.zig");
pub const load = @import("load.zig");
pub const types = @import("types.zig");
pub const check = @import("check.zig");
pub const gen = @import("gen.zig");
pub const gen_c = @import("gen_c.zig");
pub const gen_zig = @import("gen_zig.zig");

test {
    _ = machine;
    _ = load;
    _ = types;
    _ = check;
    _ = gen;
    _ = gen_c;
    _ = gen_zig;
}
