//! A program, not a test, that runs sessions of the simulator through a host on real threads,
//! and counts what the app core states is sometimes so, as its root file asks
//! (`uim.Options.sometimes`). It ends with 0 where the sessions reached the names a session of
//! sixty messages reaches and not the one none does, and with 1 otherwise; the build runs it.

const std = @import("std");
const sm = @import("sometimes_machine.zig");

pub const uim_options: @import("uim").Options = .{ .sometimes = true };

pub fn main(init: std.process.Init) !u8 {
    const mk: sm.Core.Make = .{};
    var reached: sm.S.PointSet = .{};
    for (0..8) |seed| if (try sm.S.simulateHostedCounting(init.gpa, init.io, &mk, seed, 60, &reached)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return 1;
    };
    return @intFromBool(!sm.reachedAsExpected(&reached));
}
