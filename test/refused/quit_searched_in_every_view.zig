// The simulator of a machine that asks for an effect, and whose views accept 1240 actions none of
// which quits, searches every view's actions for one that quits, without a limit of branches of its
// own, and exceeds the compiler's default (spike for
// docs/adr/proposed/a-quit-runs-the-machines-quit-operation-whatever-blocks.md; the machine is
// `Bulk` of test/quit_saves_spike_test.zig).

const uim = @import("uim");
const Action = uim.def.Action;

const State = struct {};

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = State,
    .views = &[_]uim.def.View{.{ .name = .Home, .kind = .main, .actions = opens }} ++ views,
    .operations = &.{.{ .name = .@"Op.Read", .then = .stay, .effects = &.{.Read} }},
    .effects = &.{.{ .name = .Read }},
});

test {
    _ = uim.sim.Simulation(M).points;
}

fn view(name: uim.def.Name) uim.def.View {
    return .{ .name = name, .kind = .main, .actions = stays };
}

fn to(name: uim.def.Name, target: uim.def.Name) Action {
    return .{ .name = name, .do = .to(target) };
}

fn stay(name: uim.def.Name) Action {
    return .{ .name = name, .do = .stay };
}

const opens: []const Action = &.{
    to(.o0, .V0),   to(.o1, .V1),   to(.o2, .V2),   to(.o3, .V3),   to(.o4, .V4),   to(.o5, .V5),
    to(.o6, .V6),   to(.o7, .V7),   to(.o8, .V8),   to(.o9, .V9),   to(.o10, .V10), to(.o11, .V11),
    to(.o12, .V12), to(.o13, .V13), to(.o14, .V14), to(.o15, .V15), to(.o16, .V16), to(.o17, .V17),
    to(.o18, .V18), to(.o19, .V19), to(.o20, .V20), to(.o21, .V21), to(.o22, .V22), to(.o23, .V23),
    to(.o24, .V24), to(.o25, .V25), to(.o26, .V26), to(.o27, .V27), to(.o28, .V28), to(.o29, .V29),
    to(.o30, .V30), to(.o31, .V31), to(.o32, .V32), to(.o33, .V33), to(.o34, .V34), to(.o35, .V35),
    to(.o36, .V36), to(.o37, .V37), to(.o38, .V38), to(.o39, .V39),
};

const stays: []const Action = &.{
    to(.read, .@"Op.Read"), stay(.s1),  stay(.s2),  stay(.s3),  stay(.s4),  stay(.s5),
    stay(.s6),              stay(.s7),  stay(.s8),  stay(.s9),  stay(.s10), stay(.s11),
    stay(.s12),             stay(.s13), stay(.s14), stay(.s15), stay(.s16), stay(.s17),
    stay(.s18),             stay(.s19), stay(.s20), stay(.s21), stay(.s22), stay(.s23),
    stay(.s24),             stay(.s25), stay(.s26), stay(.s27), stay(.s28), stay(.s29),
};

const views = [_]uim.def.View{
    view(.V0),  view(.V1),  view(.V2),  view(.V3),  view(.V4),  view(.V5),  view(.V6),  view(.V7),
    view(.V8),  view(.V9),  view(.V10), view(.V11), view(.V12), view(.V13), view(.V14), view(.V15),
    view(.V16), view(.V17), view(.V18), view(.V19), view(.V20), view(.V21), view(.V22), view(.V23),
    view(.V24), view(.V25), view(.V26), view(.V27), view(.V28), view(.V29), view(.V30), view(.V31),
    view(.V32), view(.V33), view(.V34), view(.V35), view(.V36), view(.V37), view(.V38), view(.V39),
};
