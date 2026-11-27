//! A file in a folder below the root of the module of type_names_spike_test.zig.

pub const Deep = struct {
    /// A type in a namespace of a file in a folder.
    pub const Nested = enum {
        /// A case.
        one,
        two,
    };
};

pub const Alias = Deep;
