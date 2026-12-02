//! What an app core states is sometimes so, and the record a runtime keeps of it.
//!
//! A machine names, in its `sometimes`, what its app core states is sometimes so, and the app
//! core writes one line where it holds, in whatever function it holds, however far from a hook:
//!
//!     const Sometimes = uim.Sometimes(M);
//!
//!     fn pagesOf(rows: u32, per: u32) u32 {
//!         const pages = std.math.divCeil(u32, rows, per) catch unreachable;
//!         Sometimes.at(.many_pages, pages > 1);
//!         return pages;
//!     }
//!
//! A name the machine doesn't list doesn't compile. While a runtime handles a message, it
//! installs its record in a variable of the thread, and puts back what was there after (`enter`,
//! `leave`); the call writes through it, where there is one. The app core reads nothing of it:
//! what it decides is the same with a record or without. The runtime tells its probe each name
//! stated in the message, and a session of the simulator and a counter count each as a point.
//! A hook called between two messages, by a query of a driver, states into no record.
//!
//! It is on in a test (`builtin.is_test`), and in a program whose root file declares
//! `pub const uim_options: uim.Options = .{ .sometimes = true };`, such as one that runs sessions
//! of the simulator. Off, the call is nothing: it makes no variable of the thread and stores
//! nothing, and the runtime installs nothing. The condition is an argument, worked out by the
//! line that states it: one without side effects is left out by the optimizer where the call is
//! nothing, and it reads what its function has at hand, as an assertion does.

const std = @import("std");
const options = @import("options.zig");

/// What the app core of the compiled machine `M` states is sometimes so, by the names of
/// `M.Sometimes`.
pub fn Sometimes(comptime M: type) type {
    return Stating(M.Sometimes, options.sometimes);
}

/// The call and the record of the names `Name`, which count where `switched_on`.
fn Stating(comptime Name: type, comptime switched_on: bool) type {
    return struct {
        /// Does a call count: is the build on, and are there names?
        pub const counts = switched_on and @typeInfo(Name).@"enum".field_names.len != 0;
        /// The names stated while it was installed; of no size where nothing counts.
        pub const Record = if (counts) std.EnumSet(Name) else void;
        /// What was installed on a thread, which `enter` returns and `leave` puts back.
        pub const Installed = if (counts) ?*Record else void;
        pub const empty: Record = if (counts) .empty else {};
        pub const none: Installed = if (counts) null else {};

        threadlocal var current: Installed = none;

        /// States that what `name` names is so where `so` holds: it is counted where a record
        /// is installed on this thread.
        pub inline fn at(comptime name: Name, so: bool) void {
            if (comptime !counts) return;
            if (so) if (current) |record| record.insert(name);
        }

        /// Installs `record` on this thread, and returns what was installed before.
        pub fn enter(record: *Record) Installed {
            if (comptime !counts) return {};
            defer current = record;
            return current;
        }

        /// Puts back what `enter` returned.
        pub fn leave(before: Installed) void {
            if (comptime !counts) return;
            current = before;
        }
    };
}

test "a call states into the record installed on its thread, and into none where none is" {
    const Names = enum { many_pages, retried };
    const S = Stating(Names, true);
    S.at(.many_pages, true);
    var outer: S.Record = .empty;
    var inner: S.Record = .empty;
    const before = S.enter(&outer);
    S.at(.retried, false);
    const in_outer = S.enter(&inner);
    S.at(.many_pages, true);
    S.leave(in_outer);
    S.at(.retried, true);
    S.leave(before);
    S.at(.many_pages, true);
    try std.testing.expectEqual(S.Record.initOne(.retried), outer);
    try std.testing.expectEqual(S.Record.initOne(.many_pages), inner);
}

// Off, a call runs at compile time, which a store to a variable of the thread can't, and its
// record has no size.
test "off, a call is nothing" {
    const Names = enum { many_pages };
    const S = Stating(Names, false);
    comptime S.at(.many_pages, true);
    try std.testing.expectEqual(0, @sizeOf(S.Record));
    try std.testing.expect(!Stating(enum {}, true).counts);
}
