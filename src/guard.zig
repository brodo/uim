//! The page that guards the end of a task's stack on the simulator's scheduler (scheduled.zig):
//! it may not be read or written, so a task whose stack grows past its end faults there and ends
//! the process; a frame larger than a page that touches nothing of the page jumps over it, unless
//! the compiler probes the stack. Where the platform protects no memory, the page is an ordinary
//! one.

const std = @import("std");
const Always = @import("assertions.zig").Always;

/// The size of the page that guards a stack: the platform's page.
pub fn size() usize {
    return std.heap.pageSize();
}

/// Makes `page`, the first page of a stack, one that may not be read or written: true where it
/// is, false where the platform protects no memory.
pub fn protect(page: []u8) bool {
    std.process.protectMemory(aligned(page), .{}) catch return false;
    return true;
}

/// Makes `page`, which `protect` guarded, an ordinary page again, before its memory is freed.
pub fn release(page: []u8) void {
    std.process.protectMemory(aligned(page), .{ .read = true, .write = true }) catch unreachable;
}

fn aligned(page: []u8) []align(std.heap.page_size_min) u8 {
    Always.at(.guard_page_is_a_page, page.len == size());
    return @alignCast(page);
}
