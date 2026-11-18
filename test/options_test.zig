//! The header of a machine that imports a module of the build's options: the
//! generator compiles the machine with the module for the host, and the header
//! has the text the option words, as the machine compiled for the target has it.

const std = @import("std");
const h = @import("options_h");
const machine = @import("options_machine");
const options = @import("machine_options");

test "the header of a machine that imports a module of options has the text the option words" {
    try std.testing.expectEqualStrings("Version 1.2.3", "Version " ++ options.version);
    try std.testing.expectEqualStrings(machine.texts.version, h.O_TEXT_version);
}
