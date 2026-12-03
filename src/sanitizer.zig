//! The thread sanitizer's fibers, for the simulator's scheduler (scheduled.zig). The sanitizer
//! follows a change of stack where it is told of it: each task of a scheduler is a fiber of the
//! sanitizer's too, and the scheduler tells it of each change of task, which orders what the task
//! before did before what the next one does, as two tasks never run at once. A fiber of the
//! sanitizer's has its state of the thread: what it read and wrote, its locks, and the stack of
//! the functions it is in, which each instrumented function pushes as it is called and pops as
//! it returns.
//!
//! Where the build has no sanitizer, a fiber is nothing, each function does nothing, and no
//! function of the sanitizer's runtime is referenced.

const builtin = @import("builtin");

const enabled = builtin.sanitize_thread;

/// A fiber of the sanitizer's.
pub const Fiber = if (enabled) *anyopaque else void;

/// The runtime's functions, which compiler-rt's libtsan has on every platform it runs on.
const tsan = struct {
    extern fn __tsan_get_current_fiber() *anyopaque;
    extern fn __tsan_create_fiber(flags: c_uint) *anyopaque;
    extern fn __tsan_destroy_fiber(fiber: *anyopaque) void;
    extern fn __tsan_switch_to_fiber(fiber: *anyopaque, flags: c_uint) void;
};

/// The fiber that runs: the thread's own where no other was switched to.
pub fn current() Fiber {
    return if (enabled) tsan.__tsan_get_current_fiber() else {};
}

/// A new fiber, which begins with an empty stack of functions. It is destroyed with `destroy`.
pub fn create() Fiber {
    return if (enabled) tsan.__tsan_create_fiber(0) else {};
}

/// Frees `fiber`, which `create` made and which does not run.
pub fn destroy(fiber: Fiber) void {
    if (enabled) tsan.__tsan_destroy_fiber(fiber);
}

/// The sanitizer goes on in `fiber`, and what was done before happens before what `fiber` does
/// after. It is called right before the change of stack, with no function returning between
/// them: inline, as a function that returned would pop its frame off the stack of `fiber`, which
/// never pushed it.
pub inline fn switchTo(fiber: Fiber) void {
    if (enabled) tsan.__tsan_switch_to_fiber(fiber, 0);
}
