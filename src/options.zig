//! What a program's root file declares of the library, as `pub const uim_options: uim.Options`,
//! read where the library is compiled into it. A test's root is its runner, which declares none.

const builtin = @import("builtin");
const root = @import("root");

pub const Options = struct {
    /// Count what an app core states is sometimes so (`uim.Sometimes`) outside a test too, as a
    /// program that runs sessions of the simulator does. In a test it is counted always.
    sometimes: bool = false,
};

/// What the program declares, or the defaults where it declares nothing.
pub const declared: Options = if (@hasDecl(root, "uim_options")) root.uim_options else .{};

/// Does this build count what an app core states is sometimes so?
pub const sometimes = builtin.is_test or declared.sometimes;
