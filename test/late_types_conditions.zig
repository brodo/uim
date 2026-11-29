//! The functions of the conditions of late_types_machine.zig, typed on the compiled machine's
//! `View`, `Payload` and `ErrorInfo`: the machine names `Of` as its `holds_of`, and this file
//! imports no machine.

/// The namespace of the functions, for the compiled machine `M`.
pub fn Of(comptime M: type) type {
    return struct {
        pub fn canTry(view: M.View, ready: bool) bool {
            return view == .Home and ready;
        }

        pub fn wantsAgain(payload: M.Payload) bool {
            return switch (payload) {
                .none => false,
                inline else => |pick| pick.again,
            };
        }

        pub fn failedOnDisk(err: ?M.ErrorInfo) bool {
            const e = err orelse return false;
            return e.name == .@"Disk.Full";
        }
    };
}
