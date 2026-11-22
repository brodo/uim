//! `ends_in_session.zig` as a program whose root installs the simulator's panic handler: the
//! session is named before Zig's panic line, and once.

const uim = @import("uim");
const program = @import("ends_in_session.zig");

pub const panic = uim.sim.panic;
pub const main = program.main;
