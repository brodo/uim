//! What a call of late_types_machine.zig keeps between its steps, which holds the compiled
//! machine's `OpError`: the operation names `Of` as its `keeps_of`, and this file imports no
//! machine.

/// What a call keeps, for the compiled machine `M`.
pub fn Of(comptime M: type) type {
    return struct {
        /// How many writes the call asked for.
        writes: u8 = 0,
        /// The error the first write failed with: the call fails with it after the second.
        failure: ?M.OpError = null,
    };
}
