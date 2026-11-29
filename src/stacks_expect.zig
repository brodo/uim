//! `uim.stacks`: the listing of the stacks a window can hold (stacks.zig), and the check a test of
//! a project makes with it, which logs the stack that is too deep. The listing does no IO; the
//! check writes to the standard error, so it stands in a layer of its own beside it.
//!
//!     test "the stacks a window can hold are within max_depth" {
//!         try uim.stacks.expectBounded(M);
//!     }

const std = @import("std");
const stacks = @import("stacks.zig");

pub const Sizes = stacks.Sizes;
pub const problem = stacks.problem;
pub const problemWith = stacks.problemWith;
pub const listing = stacks.listing;
pub const problemAtComptime = stacks.problemAtComptime;
pub const Listing = stacks.Listing;

/// Fails the test with what `problem` finds, which it logs as an error.
pub fn expectBounded(comptime M: type) !void {
    return expectBoundedWith(M, .{});
}

/// `expectBounded`, with a listing of `sizes`.
pub fn expectBoundedWith(comptime M: type, comptime sizes: Sizes) !void {
    const found = problemWith(M, sizes) orelse return;
    std.log.err("{s}", .{found});
    return error.StackTooDeep;
}
