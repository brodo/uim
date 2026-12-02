//! A machine whose app core states what is sometimes so (`uim.Sometimes`), for its test and for
//! a program that counts the names outside a test (sometimes_program.zig).
//!
//! The app core shows the pages of its rows, four to a page, and three rows come each time the
//! detail opens. It states, three calls down from `viewModel`, that the rows are sometimes on more
//! than one page (`many_pages`) and on more than a thousand (`thousand_pages`), which no session of
//! sixty messages reaches; and in `onOpen` that the detail sometimes opens again (`opened_again`).
//! No hook is handed anything to state with: the runtime installs its record on the thread.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

pub const HomeModel = struct { pages: u32 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .sometimes = &.{ .many_pages, .opened_again, .thousand_pages },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .view_model = HomeModel,
            .actions = &.{.{ .name = .look, .do = .to(.Detail) }},
        },
        .{ .name = .Detail, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
};

pub const M = uim.Compiled(machine);
pub const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Sometimes = uim.Sometimes(M);
const Made = @import("made.zig").Made;

const per_page = 4;

/// The app core, which is its world too: it holds its rows and checks nothing.
pub const Core = struct {
    rows: u32 = 0,
    opened: u32 = 0,

    pub const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{});
        }
    };

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        if (view != .Detail) return;
        c.opened += 1;
        c.rows += 3;
        Sometimes.at(.opened_again, c.opened > 1);
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime view != .Home) return {};
        return homeModel(c.rows);
    }

    fn homeModel(rows: u32) HomeModel {
        return .{ .pages = pageCount(rows) };
    }

    fn pageCount(rows: u32) u32 {
        return pagesOf(rows, per_page);
    }

    fn pagesOf(rows: u32, per: u32) u32 {
        const pages = std.math.divCeil(u32, rows, per) catch unreachable;
        Sometimes.at(.many_pages, pages > 1);
        Sometimes.at(.thousand_pages, pages > 1000);
        return pages;
    }

    pub fn check(_: *Core, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {}
};

/// Did the sessions that reached `reached` reach the names a session of sixty messages reaches,
/// and not the one none does?
pub fn reachedAsExpected(reached: *const S.PointSet) bool {
    return reached.has(.{ .sometimes = .many_pages }) and reached.has(.{ .sometimes = .opened_again }) and
        !reached.has(.{ .sometimes = .thousand_pages });
}
