//! A runtime of a machine of one kind, driven as the host drives it: every
//! message to a window goes to the one window, and every event is read as
//! the event of that window (`Runtime(M).One`). The tests of a machine that
//! names no windows drive it so; those of the windows drive `Runtime(M)`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

pub fn OneWindow(comptime M: type) type {
    return struct {
        const Self = @This();
        pub const R = uim.Runtime(M);
        pub const Event = R.One.Event;
        pub const Shown = R.One.Shown;
        const window = R.One.window;

        inner: *R,

        /// A runtime of its own, which `destroy` destroys.
        pub fn create(gpa: Allocator, app: R.App) Self {
            return .{ .inner = R.create(gpa, app) };
        }

        /// `rt` driven so; it stays the caller's.
        pub fn of(rt: *R) Self {
            return .{ .inner = rt };
        }

        pub fn destroy(s: Self) void {
            s.inner.destroy();
        }

        fn one(s: Self, ev: R.Event) Event {
            return s.inner.oneEvent(ev);
        }

        pub fn start(s: Self) Event {
            return s.one(s.inner.start());
        }
        pub fn send(s: Self, comptime action: M.Action, payload: M.PayloadOf(action), revision: ?u64) Event {
            return s.one(s.inner.send(window, action, payload, revision));
        }
        pub fn sendAny(s: Self, action: M.Action, payload: M.Payload, revision: ?u64) Event {
            return s.one(s.inner.sendAny(window, action, payload, revision));
        }
        pub fn edit(s: Self, fields: M.Fields, revision: ?u64) Event {
            return s.one(s.inner.edit(window, fields, revision));
        }
        pub fn startTask(s: Self, task: M.Task) Event {
            return s.one(s.inner.startTask(window, task));
        }
        pub fn resolve(s: Self, id: u64, step: u32, outcome: R.Outcome) Event {
            return s.one(s.inner.resolve(id, step, outcome));
        }
        pub fn progress(s: Self, id: u64, step: u32, data: M.Progress) Event {
            return s.one(s.inner.progress(id, step, data));
        }
        pub fn cancel(s: Self, id: u64) Event {
            return s.one(s.inner.cancel(id));
        }
        pub fn notify(s: Self, notification: M.Notification) Event {
            return s.one(s.inner.notify(notification));
        }
        pub fn post(s: Self, run: u64, notification: M.Notification) Event {
            return s.one(s.inner.post(run, notification));
        }
        pub fn postTask(s: Self, run: u64, task: M.Task) Event {
            return s.one(s.inner.postTask(run, task));
        }
        pub fn endRun(s: Self, run: u64, err: ?R.OpError) Event {
            return s.one(s.inner.endRun(run, err));
        }
        pub fn refresh(s: Self) Event {
            return s.one(s.inner.refresh());
        }
        pub fn refuse(s: Self, rejected: R.Rejected) Event {
            return s.one(s.inner.refuse(window, rejected));
        }

        pub fn depth(s: Self) usize {
            return s.inner.depth(window);
        }
        pub fn revisionOf(s: Self) ?u64 {
            return s.inner.revisionOf(window);
        }
        pub fn frameAt(s: Self, index: usize) R.Frame {
            return s.inner.frameAt(window, index);
        }
        pub fn top(s: Self) ?R.Frame {
            return s.inner.top(window);
        }
        pub fn waiting(s: Self) ?*const R.Request {
            return s.inner.waiting(window);
        }
        pub fn quitPhase(s: Self) uim.runtime.Quit {
            return s.inner.quitPhase();
        }
        pub fn state(s: Self) *const M.State {
            return s.inner.state();
        }
        pub fn answer(s: Self, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
            return s.inner.answer(window, p, argument);
        }
        pub fn givenOf(s: Self, comptime view: ?M.View, comptime action: M.Action) M.GivenOf(view, action) {
            return s.inner.givenOf(window, view, action);
        }
        pub fn running(s: Self, a: Allocator) []const R.Running {
            return s.inner.running(a);
        }
        pub fn isInFlight(s: Self, id: u64) bool {
            return s.inner.isInFlight(id);
        }
        pub fn request(s: Self, id: u64) ?*const R.Request {
            return s.inner.request(id);
        }
        pub fn awaits(s: Self, id: u64) bool {
            return s.inner.awaits(id);
        }
        pub fn isLate(s: Self, id: u64) bool {
            return s.inner.isLate(id);
        }
        pub fn stepAt(s: Self, id: u64) ?u32 {
            return s.inner.stepAt(id);
        }
        pub fn isCancelling(s: Self, id: u64) bool {
            return s.inner.isCancelling(id);
        }
        pub fn holds(s: Self, id: u64) bool {
            return s.inner.holds(id);
        }
        pub fn turnOf(s: Self, id: u64) ?R.Turn {
            return s.inner.turnOf(id);
        }
        pub fn calls(s: Self, a: Allocator) []const R.InTurn {
            return s.inner.calls(a);
        }
        pub fn slice(
            s: Self,
            arena: Allocator,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) ?[]const M.Item {
            return s.inner.slice(arena, window, list, offset, limit, revision);
        }
        pub fn openWithList(s: Self, list: M.List) ?R.Frame {
            return s.inner.openWithList(window, list);
        }
        pub fn takeStarted(s: Self) []const *const R.Request {
            return s.inner.takeStarted();
        }
        pub fn takeSources(s: Self) []const R.Switched {
            return s.inner.takeSources();
        }
        pub fn runsOn(s: Self, a: Allocator) []const R.Run {
            return s.inner.runsOn(a);
        }
        pub fn runOf(s: Self, id: u64) ?R.Run {
            return s.inner.runOf(id);
        }
        pub fn availableActions(s: Self) []const M.Action {
            return s.inner.availableActions(window);
        }
        pub fn withheld(s: Self) []const R.Withheld {
            return s.inner.withheld(window);
        }
        pub fn isAvailable(s: Self, action: M.Action) bool {
            return s.inner.isAvailable(window, action);
        }
    };
}
