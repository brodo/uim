//! UI machine library: the tables a machine file compiles into, the loader and
//! generator that produce them, and the runtime that runs them
//! (uim/docs/ui-machine-format.md).

pub const machine = @import("machine.zig");
pub const load = @import("load.zig");
pub const types = @import("types.zig");
pub const check = @import("check.zig");
pub const gen = @import("gen.zig");
pub const json = @import("json.zig");
pub const cstruct = @import("cstruct.zig");
pub const typed = @import("typed.zig");
pub const condition = @import("condition.zig");
pub const runtime = @import("runtime.zig");
pub const sim = @import("sim.zig");
pub const host = @import("host.zig");
pub const abi = @import("abi.zig");
pub const Runtime = runtime.Runtime;
pub const App = runtime.App;
pub const Host = host.Host;

test {
    _ = machine;
    _ = load;
    _ = types;
    _ = check;
    _ = gen;
    _ = json;
    _ = cstruct;
    _ = typed;
    _ = condition;
    _ = runtime;
    _ = sim;
    _ = host;
    _ = abi;
}
