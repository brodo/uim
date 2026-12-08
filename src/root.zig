//! UI machine library: a machine as its author writes it, what it is compiled
//! into, and what runs that: the runtime, the host, the C ABI and the
//! simulator (uim/docs/ui-machine-format.md), and the log that records the
//! messages of a session and replays them. `header` writes the C header of
//! a machine's ABI, which `uim-gen` is built around.

pub const def = @import("def.zig");
pub const machine = @import("machine.zig");
pub const compile = @import("compile.zig");
pub const check = @import("check.zig");
/// Lists the stacks of views a window can hold, against the machine's `max_depth`.
pub const stacks = @import("stacks_expect.zig");
pub const cabi = @import("cabi.zig");
pub const typed = @import("typed.zig");
pub const runtime = @import("runtime.zig");
pub const sim = @import("sim.zig");
/// The messages of a session, recorded and replayed.
pub const message_log = @import("message_log.zig");
pub const host = @import("host.zig");
pub const abi = @import("abi.zig");
pub const header = @import("header.zig");
/// The doc comments of a machine's source, which the header carries.
pub const docs = @import("docs.zig");
pub const form_store = @import("form_store.zig");
/// Checks a project's layers from its source.
pub const layers = @import("layers.zig");
/// A machine as its author writes it.
pub const Machine = def.Machine;
/// An interval: the request of a source that `host.every` runs.
pub const Every = def.Every;
/// A wait: the request of an effect that `host.wait` runs.
pub const Wait = def.Wait;
/// A time, in milliseconds since the Unix epoch, UTC: what an interval
/// posts whose kind carries one.
pub const Instant = def.Instant;
/// What the function of a condition that names its reasons returns: `.yes`,
/// or `.no` with the reason.
pub const Holds = def.Holds;
/// A text that is secret, such as a password: a log holds only whether it is
/// empty, and a field of a form of this type is drawn as one that hides it.
pub const Secret = def.Secret;
pub const Compiled = compile.Compiled;
pub const Runtime = runtime.Runtime;
pub const Host = host.Host;
pub const MessageLog = message_log.MessageLog;
/// The values of the forms of a machine, as an app core holds them.
pub const FormStore = form_store.FormStore;
/// `result`, or the end of the process if memory ran out: how a hook of an
/// app core allocates.
pub const must = @import("must.zig").must;
pub const assertions = @import("assertions.zig");
/// What must always hold, by its name: `uim.Always.at(.name, condition)` ends the process
/// where the condition fails, with a panic that names the assertion.
pub const Always = assertions.Always;
/// What the app core of a compiled machine states is sometimes so:
/// `uim.Sometimes(M).at(.name, condition)`, by a name of the machine's `sometimes`.
pub const Sometimes = assertions.Sometimes;
/// What a program's root file declares of the library, as `pub const uim_options: uim.Options`.
pub const Options = @import("options.zig").Options;

test {
    _ = def;
    _ = machine;
    _ = compile;
    _ = check;
    _ = stacks;
    _ = cabi;
    _ = typed;
    _ = runtime;
    _ = sim;
    // Reached through a declaration of `sim` that its tests don't analyse.
    _ = sim.sessions;
    _ = message_log;
    _ = host;
    _ = abi;
    _ = header;
    _ = docs;
    _ = form_store;
    _ = layers;
    _ = assertions;
}
