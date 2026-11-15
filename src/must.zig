//! `must`: how the library and an app core's hooks allocate. Without memory
//! the process ends: an app with a UI can't go on without its core.

/// `result`, or the end of the process if memory ran out.
pub fn must(result: anytype) @typeInfo(@TypeOf(result)).error_union.payload {
    return result catch |e| switch (e) {
        error.OutOfMemory => @panic("out of memory"),
    };
}
