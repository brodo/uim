//! UI machine library: the tables a machine file compiles into, and what
//! runs them: the runtime, the host, the C ABI and the simulator
//! (uim/docs/ui-machine-format.md). `uim-gen`, the compiler that writes the
//! tables, is in `compiler/`.

pub const machine = @import("machine.zig");
pub const cabi = @import("cabi.zig");
pub const typed = @import("typed.zig");
pub const derive = @import("derive.zig");
pub const condition = @import("condition.zig");
pub const runtime = @import("runtime.zig");
pub const sim = @import("sim.zig");
pub const host = @import("host.zig");
pub const abi = @import("abi.zig");
pub const Runtime = runtime.Runtime;
pub const Host = host.Host;

test {
    _ = machine;
    _ = cabi;
    _ = typed;
    _ = derive;
    _ = condition;
    _ = runtime;
    _ = sim;
    _ = host;
    _ = abi;
}
