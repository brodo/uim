//! Refused by the header: the reason c of the condition a_b and the reason b_c of a, which C names alike.

const std = @import("std");
const uim = @import("uim");

const State = struct { on: bool = false };
const First = enum { c };
const Second = enum { b_c };

const conditions = struct {
    pub fn a_b(on: bool) uim.Holds(First) {
        return if (on) .yes else .{ .no = .c };
    }
    pub fn a(on: bool) uim.Holds(Second) {
        return if (on) .yes else .{ .no = .b_c };
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .a_b, .reads = &.{.state(.on)}, .why = First },
        .{ .name = .a, .reads = &.{.state(.on)}, .why = Second },
    },
    .holds = conditions,
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{
            .{ .name = .one, .do = .stay, .when = .a_b },
            .{ .name = .two, .do = .stay, .when = .a },
        },
    }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
