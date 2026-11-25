//! Refused by the checks: a type of the machine named `Secret`, held by a field of a form, whose
//! C name would be that of `uim.Secret`.

const uim = @import("uim");

const Secret = struct { text: []const u8 };

const Login = struct {
    user: ?[]const u8 = null,
    password: ?Secret = null,
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{.{ .name = .Login, .type = Login }},
    .views = &.{.{ .name = .Home, .kind = .main, .form = .Login }},
};

test {
    _ = uim.Compiled(machine).machine;
}
