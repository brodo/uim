//! The stacks of views a window of a machine can hold, listed from its tables
//! alone, and the check that none is deeper than the machine's `max_depth`
//! (uim/docs/ui-machine-format.md, section 9). A test of a project calls it
//! through `uim.stacks.expectBounded(M)` (stacks_expect.zig), which logs what
//! it finds; this file does no IO.
//!
//! `problem` says what is wrong, naming the stack that is too deep by its
//! views, the bottom one first; `Listing` is the listing itself, with the
//! deepest stack of each kind of window. It allocates nothing: a listing is
//! arrays of the sizes `Sizes` names, so `problemAtComptime` runs it when a
//! machine is compiled, for a machine small enough to afford it.
//!
//! The listing follows what the runtime does (runtime.zig), with what the
//! tables don't say taken every way. A state is the kind of a window, the
//! call that holds its slot, and its stack; the listing begins with a window
//! of each kind at its kind's `start` and goes on from every state it finds:
//!
//! - Every action the top view accepts is taken, but the app's, which act in
//!   no window, and, while a detached call holds the slot, those that could
//!   start a blocking or detached operation. While a blocking call holds it,
//!   none is, but while it asks (below). So is every action of a view that only
//!   transient views cover, from the stack with the views over it closed.
//! - A condition holds or doesn't: every case of a route and its `otherwise`
//!   are taken, and the `requires` of each open view fails, which leaves the
//!   view where it is, the views over it staying.
//! - An operation fails where it is reached, `prepare` refusing it, with each
//!   of its error routes and each route of the window's kind and of the
//!   machine's it leaves an error to, and so does a blocking or
//!   detached one reached while the slot is taken (`Busy`). Otherwise a
//!   concurrent one goes on with `then`; a detached one takes the slot and
//!   goes on with `then`; a blocking one takes the slot, and the window waits.
//! - The call that holds the slot ends, from every state it holds it in: a
//!   blocking one with `then`, the action's in place of its own, or with an
//!   error route; a detached one leaving the stack as it is, or with an error
//!   route.
//! - The call that holds the slot asks with each view its operation names in
//!   `asks`, over the stack, from every state it holds it in with
//!   a view open. While that view is on top, its actions are taken as beside
//!   a detached call, a blocking one's too; the call doesn't end; and an
//!   answer or a cancel closes the view, the call holding the slot still.
//! - The call a quit runs first (`at_quit`) asks with each view its
//!   operation names over every stack with a view open: such a stack is
//!   checked against the bound, and no state is listed from it, as nothing
//!   happens while it asks but the end of its question.
//! - The target of each `.openAt` and `.openWith` of the kind, wherever it
//!   stands in the machine, is followed from every state whose slot is free.
//! - An `.over` shows its view, and its target is followed in the same
//!   message over the stack that makes.
//! - Each dialog the model opens in the kind (`opens`) opens over every
//!   stack between two messages that holds no such dialog, where the slot
//!   holds no blocking call that asks nothing and no question is on top; its
//!   actions are taken from there, and its `requires`, `.back`, closes it.
//! - A `.reopen` and a `.reopenWith` begin at the `start` of the kind they
//!   name, or leave the window as it is: another window has the params, or
//!   the slot is taken, where the operation that led there fails too.
//!
//! One thing more comes of the order the runtime ends calls in. A call that
//! waits for the turn of its subject begins, and may end, inside the message
//! that freed the turn: when a concurrent operation replaces a call of its
//! own whose step waited for the turn of an effect, before that operation
//! goes on, and when a call ends, before its own `then` or error route is
//! followed. So what such a call leads to, the end of the call in the slot
//! or the target of an `.openAt` another call's route reaches, comes between
//! two steps of one message. The listing keeps what is left of the message
//! with the state (`Call`, a resume) and takes those steps there. Only a
//! machine with a blocking or detached operation that writes a subject has
//! such states.
//!
//! What is listed is what the machine allows, not what happens: a stack no
//! session reaches is among them where it takes an error no executor gives.

const std = @import("std");
const m = @import("machine.zig");

/// The sizes of the arrays of a listing. A machine too large for one is
/// refused with a problem that names the size to raise.
pub const Sizes = struct {
    /// The most states listed.
    states: usize = 1 << 14,
    /// The most routes and operations followed from one state.
    followed: usize = 1 << 12,
    /// The most `then`s of actions that replace an operation's.
    thens: usize = 64,
    /// The most `.openAt`s the machine has.
    open_ats: usize = 64,
    /// The most calls that wait to go on at once in one message.
    resumes: usize = 4,
    /// The most stacks the `.over`s reached from one state show.
    overs: usize = 64,
};

/// The most kinds of windows a machine names.
const max_kinds = @import("check.zig").max_kinds;

/// A state has no such operation, `then`, route or view.
const none: u16 = 0xffff;

/// What is wrong with the stacks a window of the compiled machine `M` can
/// hold, when a test runs: one deeper than `M.max_depth`, named by its
/// views, or a machine too large for the listing; null if nothing is. The
/// text is valid until the next call for `M`. The listing is held in static
/// memory, one per machine, so two threads don't call it for one machine at
/// once.
pub fn problem(comptime M: type) ?[]const u8 {
    return problemWith(M, .{});
}

/// `problem`, with a listing of `sizes`.
pub fn problemWith(comptime M: type, comptime sizes: Sizes) ?[]const u8 {
    return listing(M, sizes).problem();
}

/// The stacks of `M`, listed when a test runs, in the static memory `problem` uses.
pub fn listing(comptime M: type, comptime sizes: Sizes) *const Listing(M.max_depth, sizes) {
    const Held = struct {
        var held: Listing(M.max_depth, sizes) = undefined;
    };
    Held.held.init(&M.machine);
    Held.held.run();
    return &Held.held;
}

/// `problem`, when `M` is compiled: for a machine small enough to afford it,
/// with a listing of `sizes`, which compile time pays for whole.
pub fn problemAtComptime(comptime M: type, comptime sizes: Sizes) ?[]const u8 {
    return AtComptime(M, sizes).found;
}

/// The listing of `M` at compile time, in a declaration of its own, whose work Zig counts apart.
fn AtComptime(comptime M: type, comptime sizes: Sizes) type {
    return struct {
        const found: ?[]const u8 = found: {
            @setEvalBranchQuota(4_000_000_000);
            var held: Listing(M.max_depth, sizes) = undefined;
            held.init(&M.machine);
            held.run();
            const said = held.problem() orelse break :found null;
            const kept = said[0..said.len].*;
            break :found &kept;
        };
    };
}

/// The listing of the stacks a window can hold, of a machine whose
/// `max_depth` is `max_depth`: `init`, then `run`, then `problem`, `count`
/// and `deepest`.
pub fn Listing(comptime max_depth: usize, comptime sizes: Sizes) type {
    return struct {
        const Self = @This();

        t: *const m.Tables,
        /// The states: each the kind, the call in the slot, the resumes with their count,
        /// and the stack, the bottom view first.
        rows: [sizes.states][width]u16,
        lens: [sizes.states]u16,
        count: usize,
        /// Where each state is in `rows`, by its hash: its index and one, 0 for none.
        index: [2 * sizes.states]u32,
        /// The deepest stack of each kind: its state's index and one, 0 for none.
        deepest_at: [max_kinds]u32,
        /// The `then`s of the actions, which a state names by their place here.
        thens: [sizes.thens]m.Target,
        then_count: usize,
        /// The `.openAt`s of the machine, each once.
        open_ats: [sizes.open_ats]m.Target.OpenAt,
        open_at_count: usize,
        /// Does an effect take a turn, and a blocking or detached operation write a subject?
        /// Then a call may begin, and end, inside the message of another.
        waiting: bool,
        /// The state being followed: its resumes and its stack, or the stack an `.over` showed
        /// while its target is followed.
        resumes: [sizes.resumes]Call,
        stack: [max_depth]u16,
        /// The stacks the `.over`s reached from the state at hand showed, each once: an `At`
        /// names one by its place and one.
        overs: [sizes.overs][max_depth]u16,
        over_lens: [sizes.overs]u16,
        over_count: usize,
        /// The routes and operations followed from the state at hand, each with where it was
        /// reached, so that none is followed twice: exact, by their place in `seen_at`.
        seen: [sizes.followed][9]u16,
        seen_count: usize,
        seen_at: [2 * sizes.followed]u32,
        /// An entry of `seen_at` is of the state at hand where its stamp is `stamp`.
        seen_stamp: [2 * sizes.followed]u32,
        stamp: u32,
        said: [2048]u8,
        said_len: usize,

        /// What a row holds before its resumes: the kind, the operation and the `then` of
        /// the call in the slot, and the count of the resumes.
        const head = 4;
        const width = head + 2 * sizes.resumes + max_depth;

        /// A call: its operation, and the `then` of the action that replaces its own. In the
        /// slot, the blocking or detached call that holds it. As a resume, a call whose
        /// message is not over: a concurrent one that goes on with its `then` or fails at its
        /// first step, or one that ended and whose `then` or error route is to be followed.
        const Call = struct { op: u16 = none, then: u16 = none };

        /// Where a target is followed: in a window of `kind` whose slot `slot` holds, with
        /// the first `resumes` of the state's resumes left and the first `len` views of
        /// its stack open: the state's own for `over` 0, else the one the `.over` at
        /// `over - 1` among `overs` showed.
        const At = struct { kind: u16, slot: Call, resumes: usize, len: usize, over: u16 = 0 };

        /// An empty listing of the machine of `t`.
        pub fn init(e: *Self, t: *const m.Tables) void {
            e.t = t;
            e.count = 0;
            @memset(&e.index, 0);
            @memset(&e.deepest_at, 0);
            e.then_count = 0;
            e.open_at_count = 0;
            @memset(&e.seen_stamp, 0);
            e.seen_count = 0;
            e.over_count = 0;
            e.stamp = 0;
            e.said_len = 0;
            var turns = false;
            for (t.effects) |effect| turns = turns or effect.turn != null;
            var writers = false;
            for (t.operations) |op| writers = writers or (op.mode != .concurrent and writes(op));
            e.waiting = turns and writers;
        }

        /// Lists the stacks of every kind of window, or stops at what is wrong.
        pub fn run(e: *Self) void {
            const t = e.t;
            e.note(t.start);
            for (t.windows) |kind| {
                e.note(kind.start);
                for (kind.errors) |route| e.note(route.target);
            }
            for (t.errors) |route| e.note(route.target);
            for (t.global) |action| e.noteAction(action);
            for (t.app) |info| e.noteAction(info.def.*);
            for (t.views) |view| {
                for (view.actions) |action| e.noteAction(action);
                if (view.requires) |otherwise| e.note(otherwise);
            }
            for (t.routes) |route| {
                for (route.cases) |to| e.note(to);
                e.note(route.otherwise);
            }
            for (t.operations) |op| {
                e.note(op.then);
                for (op.errors) |route| e.note(route.target);
            }
            // A window of each kind begins with no view, its slot free.
            for (0..t.windows.len) |kind| {
                e.arrive(.{ .kind = @intCast(kind), .slot = .{}, .resumes = 0, .len = 0 }, &.{}, null);
            }
            var next: usize = 0;
            while (next < e.count and e.said_len == 0) : (next += 1) e.follow(next);
        }

        /// What is wrong: a stack deeper than `max_depth`, or a machine too large for the
        /// listing. Null if every stack is listed and none is too deep.
        pub fn problem(e: *const Self) ?[]const u8 {
            return if (e.said_len == 0) null else e.said[0..e.said_len];
        }

        /// The deepest stack a window of `kind` can hold, by its views' indices, the bottom
        /// one first; the first found of that depth.
        pub fn deepest(e: *const Self, kind: usize) []const u16 {
            const at = e.deepest_at[kind];
            if (at == 0) return &.{};
            return e.stackOf(at - 1);
        }

        /// Is the stack `views`, by its views' indices, the bottom one first, among the stacks a
        /// window of `kind` can hold?
        pub fn holds(e: *const Self, kind: usize, views: []const u16) bool {
            for (0..e.count) |i| {
                if (e.rows[i][0] == kind and std.mem.eql(u16, e.stackOf(i), views)) return true;
            }
            return false;
        }

        /// The views of the state `i`.
        fn stackOf(e: *const Self, i: usize) []const u16 {
            const row = &e.rows[i];
            return row[head + 2 * row[3] .. e.lens[i]];
        }

        /// Does a call of `op` take the turn of a subject?
        fn writes(op: m.Operation) bool {
            return op.subject and !op.reads;
        }

        /// Does a call of the operation `op` wait for the turn of its subject, so that it may
        /// begin and end inside the message of another call?
        fn waits(e: *const Self, op: u16) bool {
            const of = e.t.operations[op];
            return e.waiting and of.mode != .concurrent and writes(of);
        }

        /// Does a call of the operation `op` ask with the view `v`?
        fn asksWith(e: *const Self, op: u16, v: u16) bool {
            for (e.t.operations[op].asks) |a| if (a == v) return true;
            return false;
        }

        /// Is a dialog the model opens open in the stack at `at`?
        fn modelOpened(e: *const Self, at: At) bool {
            for (e.stack[0..at.len]) |v| if (m.openedOf(e.t, v) != null) return true;
            return false;
        }

        fn opensAt(e: *const Self, kind: u16) bool {
            for (e.open_ats[0..e.open_at_count]) |o| if (o.kind == kind) return true;
            return false;
        }

        // ---- what the machine names ----

        fn noteAction(e: *Self, action: m.Action) void {
            e.note(action.do);
            if (action.then) |then| e.note(then);
        }

        /// Keeps each `.openAt` in `target`.
        fn note(e: *Self, target: m.Target) void {
            switch (target) {
                .replace => |inner| e.note(inner.*),
                .cancel_of => |x| e.note(x.target.*),
                .over => |x| e.note(x.target.*),
                // Of an `.openWith`, whose target is followed once the window shows a view, as an
                // `.openAt`'s is.
                .open_at, .open_with => |o| {
                    for (e.open_ats[0..e.open_at_count]) |held| {
                        if (held.kind == o.kind and same(held.target.*, o.target.*)) break;
                    } else if (e.open_at_count == sizes.open_ats) {
                        e.tooLarge("more than ", sizes.open_ats, " `.openAt`s", "open_ats");
                    } else {
                        e.open_ats[e.open_at_count] = o;
                        e.open_at_count += 1;
                    }
                    e.note(o.target.*);
                },
                else => {},
            }
        }

        /// Do `a` and `b` say the same?
        fn same(a: m.Target, b: m.Target) bool {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                .view => |x| x == b.view,
                .route => |x| x == b.route,
                .operation => |x| x == b.operation,
                .open => |x| x == b.open,
                .open_each => |x| x == b.open_each,
                .reopen => |x| x == b.reopen,
                .reopen_with => |x| x == b.reopen_with,
                .replace => |x| same(x.*, b.replace.*),
                .open_at => |x| x.kind == b.open_at.kind and same(x.target.*, b.open_at.target.*),
                .open_with => |x| x.kind == b.open_with.kind and same(x.target.*, b.open_with.target.*),
                .cancel_of => |x| x.operation == b.cancel_of.operation and same(x.target.*, b.cancel_of.target.*),
                .over => |x| x.view == b.over.view and same(x.target.*, b.over.target.*),
                .back, .home, .stay, .quit, .close => true,
            };
        }

        /// The place of `then` among the `then`s, `none` for null.
        fn thenOf(e: *Self, then: ?m.Target) u16 {
            const target = then orelse return none;
            for (e.thens[0..e.then_count], 0..) |held, i| if (same(held, target)) return @intCast(i);
            if (e.then_count == sizes.thens) {
                e.tooLarge("more than ", sizes.thens, " `then`s of actions", "thens");
                return none;
            }
            e.thens[e.then_count] = target;
            e.then_count += 1;
            return @intCast(e.then_count - 1);
        }

        // ---- the states ----

        fn hash(words: []const u16) u64 {
            var sum: u64 = 0xcbf29ce484222325;
            for (words) |x| sum = (sum ^ x) *% 0x100000001b3;
            return sum;
        }

        /// The machine is at `at` with the views `stack` open, and `more` left of a message
        /// besides the resumes of `at`: a state, kept once.
        fn arrive(e: *Self, at: At, stack: []const u16, more: ?Call) void {
            if (e.said_len != 0) return;
            var row: [width]u16 = undefined;
            row[0] = at.kind;
            row[1] = at.slot.op;
            row[2] = at.slot.then;
            var n: usize = head;
            for (e.resumes[0..at.resumes]) |call| {
                row[n] = call.op;
                row[n + 1] = call.then;
                n += 2;
            }
            var resumes = at.resumes;
            if (more) |call| {
                if (resumes == sizes.resumes)
                    return e.tooLarge("more than ", sizes.resumes, " calls wait to go on in one message", "resumes");
                row[n] = call.op;
                row[n + 1] = call.then;
                n += 2;
                resumes += 1;
            }
            row[3] = @intCast(resumes);
            @memcpy(row[n .. n + stack.len], stack);
            n += stack.len;

            var slot: usize = @intCast(hash(row[0..n]) % e.index.len);
            while (e.index[slot] != 0) : (slot = (slot + 1) % e.index.len) {
                const i = e.index[slot] - 1;
                if (e.lens[i] == n and std.mem.eql(u16, e.rows[i][0..n], row[0..n])) return;
            }
            if (e.count == sizes.states) return e.tooLarge("more than ", sizes.states, " states", "states");
            @memcpy(e.rows[e.count][0..n], row[0..n]);
            e.lens[e.count] = @intCast(n);
            e.index[slot] = @intCast(e.count + 1);
            const best = e.deepest_at[at.kind];
            if (stack.len != 0 and (best == 0 or stack.len > e.stackOf(best - 1).len))
                e.deepest_at[at.kind] = @intCast(e.count + 1);
            e.count += 1;
        }

        /// Follows everything that can happen in the state `i`.
        fn follow(e: *Self, i: usize) void {
            const t = e.t;
            const row = &e.rows[i];
            const slot: Call = .{ .op = row[1], .then = row[2] };
            const resumes: usize = row[3];
            for (e.resumes[0..resumes], 0..) |*call, r| {
                call.* = .{ .op = row[head + 2 * r], .then = row[head + 2 * r + 1] };
            }
            const views = e.stackOf(i);
            @memcpy(e.stack[0..views.len], views);
            const at: At = .{ .kind = row[0], .slot = slot, .resumes = resumes, .len = views.len };
            e.stamp += 1;
            e.seen_count = 0;
            e.over_count = 0;

            // A window that begins: at its kind's `start`.
            if (at.len == 0 and slot.op == none and resumes == 0)
                return e.go(at, t.windows[at.kind].start, none, none);

            // The call a quit runs first may ask over whatever is shown, and nothing happens
            // while it asks but the end of its question, which leaves the stack as it was.
            if (t.at_quit) |q| if (at.len != 0) for (t.operations[q].asks) |v| e.fits(at, v);

            // The call in the slot asks with the view on top: its actions are taken though it
            // blocks, and it ends only once the view closes. Where it asks with none, it may ask
            // with each of its views, over whatever is shown.
            const asking = slot.op != none and at.len != 0 and e.asksWith(slot.op, e.stack[at.len - 1]);
            if (slot.op != none and !asking and at.len != 0) for (t.operations[slot.op].asks) |v| e.show(at, v);
            const blocked = slot.op != none and t.operations[slot.op].mode == .blocking and !asking;
            if (at.len != 0 and !blocked) {
                const top = &t.views[e.stack[at.len - 1]];
                // Between two messages, an action of the top view is sent.
                if (resumes == 0) for (top.accepts) |info| {
                    if (info.app or (slot.op != none and info.exclusive)) continue;
                    // An answer or a cancel closes the view the call asked with, which goes on.
                    if (info.def.question != null) {
                        if (asking) e.arrive(at, e.stack[0 .. at.len - 1], null);
                        continue;
                    }
                    e.go(at, info.def.do, e.thenOf(info.def.then), none);
                };
                // So is one of a view that only transient views cover, the views over it closed.
                var covered = at.len - 1;
                while (resumes == 0 and covered > 0 and t.views[e.stack[covered]].kind.rank() != 0) {
                    covered -= 1;
                    var under = at;
                    under.len = covered + 1;
                    for (t.views[e.stack[covered]].accepts) |info| {
                        if (info.app or info.def.question != null or (slot.op != none and info.exclusive)) continue;
                        e.go(under, info.def.do, e.thenOf(info.def.then), none);
                    }
                }
                // The `requires` of each open view fails, and the view is left where it is.
                for (0..at.len) |j| if (t.views[e.stack[j]].requires != null) e.leave(at, j);
                // At the end of a message, a dialog the model opens opens over the stack where no
                // view of its kind is open, and no question is on top.
                if (resumes == 0 and !asking and !e.modelOpened(at)) for (t.opened) |o| {
                    if (std.mem.indexOfScalar(m.Index, o.kinds, at.kind) != null) e.show(at, o.view);
                };
            }
            var free = at;
            free.slot = .{};
            if (asking) {
                // It ends after its view closed, by an answer, a cancel, or with its window.
            } else if (slot.op != none) {
                // The call in the slot ends: inside a message, only one that waited for its turn.
                if (resumes != 0) {
                    if (e.waits(slot.op)) e.ended(free, slot);
                } else if (e.waits(slot.op) and e.opensAt(at.kind)) {
                    // Calls that waited for it begin before its own route is followed.
                    e.arrive(free, e.stack[0..at.len], slot);
                } else e.ended(free, slot);
            } else for (e.open_ats[0..e.open_at_count]) |o| {
                if (o.kind == at.kind) e.go(at, o.target.*, none, none);
            }
            if (resumes != 0) {
                var rest = at;
                rest.resumes -= 1;
                e.ended(rest, e.resumes[resumes - 1]);
            }
        }

        /// The call `call` goes on at `at`, which it holds no slot of: it fails, with an error
        /// route, or is done, a blocking or a concurrent one with its `then`, a detached one
        /// leaving the stack as it is.
        fn ended(e: *Self, at: At, call: Call) void {
            const op = &e.t.operations[call.op];
            e.failed(at, call.op);
            if (op.mode == .detached) return e.arrive(at, e.stack[0..at.len], null);
            e.go(at, if (call.then != none) e.thens[call.then] else op.then, none, call.op);
        }

        /// The operation `op` fails at `at`: each of its error routes, and each route of the kind
        /// of the window and of the machine's it leaves an error to (`m.routeTaken`).
        fn failed(e: *Self, at: At, op: u16) void {
            const t = e.t;
            for (t.operations[op].errors) |route| e.go(at, route.target, none, op);
            // Each fallback once: a bit per place among the kind's routes and the machine's.
            var gone: [2]u64 = @splat(0);
            for (0..t.error_count) |err| {
                const taken = m.routeTaken(t, op, at.kind, @intCast(err)) orelse continue;
                if (taken.of == .operation) continue;
                const list = &gone[@intFromBool(taken.of == .machine)];
                if (taken.place < 64) {
                    const bit = @as(u64, 1) << @intCast(taken.place);
                    if (list.* & bit != 0) continue;
                    list.* |= bit;
                }
                e.go(at, m.routeOf(t, op, at.kind, taken).target, none, op);
            }
        }

        /// Was the route or operation `node` followed from the state at hand, at `at`, with
        /// `then` to replace an operation's and `via` the operation before it? It is now.
        fn followed(e: *Self, at: At, node: usize, then: u16, via: u16) bool {
            const key = [9]u16{
                at.kind,          at.slot.op,     at.slot.then, @intCast(at.resumes),
                @intCast(at.len), @intCast(node), then,         via,
                at.over,
            };
            var slot: usize = @intCast(hash(&key) % e.seen_at.len);
            while (e.seen_stamp[slot] == e.stamp) : (slot = (slot + 1) % e.seen_at.len) {
                if (std.mem.eql(u16, &e.seen[e.seen_at[slot]], &key)) return true;
            }
            if (e.seen_count == sizes.followed) {
                e.tooLarge("more than ", sizes.followed, " routes and operations followed from one state", "followed");
                return true;
            }
            e.seen[e.seen_count] = key;
            e.seen_at[slot] = @intCast(e.seen_count);
            e.seen_stamp[slot] = e.stamp;
            e.seen_count += 1;
            return false;
        }

        /// The stack `views`, which an `.over` reached from the state at hand showed, by its place
        /// among `overs` and one; null where the listing has no room for it.
        fn overOf(e: *Self, views: []const u16) ?u16 {
            for (e.overs[0..e.over_count], e.over_lens[0..e.over_count], 1..) |*held, len, i| {
                if (std.mem.eql(u16, held[0..len], views)) return @intCast(i);
            }
            if (e.over_count == sizes.overs) {
                e.tooLarge("more than ", sizes.overs, " stacks `.over`s show from one state", "overs");
                return null;
            }
            @memcpy(e.overs[e.over_count][0..views.len], views);
            e.over_lens[e.over_count] = @intCast(views.len);
            e.over_count += 1;
            return @intCast(e.over_count);
        }

        /// Goes to `target` at `at` and on from there, as the runtime resolves a target, every
        /// way. `then` replaces the `then` of the first operation on the way, and `via` is
        /// the operation whose `then` or error route led here.
        fn go(e: *Self, at: At, target: m.Target, then: u16, via: u16) void {
            if (e.said_len != 0) return;
            const t = e.t;
            const stack = e.stack[0..at.len];
            switch (target) {
                .view => |v| e.show(at, v),
                .route => |r| {
                    if (e.followed(at, r, then, via)) return;
                    for (t.routes[r].cases) |to| e.go(at, to, then, via);
                    e.go(at, t.routes[r].otherwise, then, via);
                },
                .operation => |o| {
                    if (e.followed(at, t.routes.len + o, then, via)) return;
                    const op = &t.operations[o];
                    // `prepare` refuses it, or the slot is taken and it fails with `Busy`.
                    e.failed(at, o);
                    const next = if (then != none) e.thens[then] else op.then;
                    if (op.mode == .concurrent) {
                        // Where it replaces a call of its own, calls that waited begin first.
                        if (e.interrupted(at, o)) return e.arrive(at, stack, .{ .op = o, .then = then });
                        return e.go(at, next, none, o);
                    }
                    if (at.slot.op != none) return;
                    // Done at its first step, it holds the slot no longer.
                    e.go(at, next, none, o);
                    var held = at;
                    held.slot = .{ .op = o, .then = if (op.mode == .blocking) then else none };
                    if (op.mode == .detached) e.go(held, next, none, o) else e.arrive(held, stack, null);
                },
                .back => if (at.len != 0) e.arrive(at, stack[0..@max(at.len - 1, 1)], null),
                .home => if (at.len != 0) e.arrive(at, stack[0..1], null),
                .stay => if (at.len != 0) e.arrive(at, stack, null),
                .replace => |inner| {
                    var under = at;
                    if (at.len != 0 and t.views[stack[at.len - 1]].kind != .main) under.len -= 1;
                    e.go(under, inner.*, then, via);
                },
                // The calls it cancels end later, by their own routes: it changes no stack.
                .cancel_of => |x| e.go(at, x.target.*, then, via),
                // The view is shown, and its target followed over the stack that makes.
                .over => |x| {
                    var open: [max_depth + 1]u16 = undefined;
                    const n = e.opened(stack, x.view, &open);
                    if (n > max_depth) return e.tooDeep(at.kind, open[0..n]);
                    var over = at;
                    over.len = n;
                    over.over = e.overOf(open[0..n]) orelse return;
                    const kept = e.stack;
                    @memcpy(e.stack[0..n], open[0..n]);
                    e.go(over, x.target.*, then, via);
                    e.stack = kept;
                },
                // The session ends or the window closes; what is left of a message goes on.
                .quit, .close => if (at.resumes != 0) e.arrive(at, stack, null),
                .open, .open_each => e.arrive(at, stack, null),
                // An `.openWith` may bring forward the window it is in, which goes on at once.
                .open_at, .open_with => |o| {
                    // Another window of the kind, or this one, which goes on where its slot is free.
                    e.arrive(at, stack, null);
                    if (o.kind == at.kind and at.slot.op == none) e.go(at, o.target.*, then, via);
                },
                .reopen, .reopen_with => |k| {
                    // Another window has the params, or the slot is taken as an error is routed.
                    e.arrive(at, stack, null);
                    if (at.slot.op != none) {
                        if (via != none) e.failed(at, via);
                        return;
                    }
                    // A window that begins with nothing left of a message is listed from the first.
                    if (at.resumes == 0) return;
                    e.go(.{ .kind = k, .slot = .{}, .resumes = at.resumes, .len = 0 }, t.windows[k].start, none, none);
                },
            }
        }

        /// Does the concurrent operation `op`, reached at `at`, let calls that waited begin
        /// before it goes on? It writes a subject, so it may replace a call of its own that
        /// held the turn, no call of it is replaced already in this message, and something
        /// such a call leads to acts in this window: the end of the call in its slot, or the
        /// target of an `.openAt` of its kind.
        fn interrupted(e: *const Self, at: At, op: u16) bool {
            if (!e.waiting or !writes(e.t.operations[op])) return false;
            for (e.resumes[0..at.resumes]) |call| if (call.op == op) return false;
            return (at.slot.op != none and e.waits(at.slot.op)) or e.opensAt(at.kind);
        }

        /// Shows the view `v` at `at`, as the runtime does by its kind: a state, or the stack
        /// that is one view too deep.
        fn show(e: *Self, at: At, v: u16) void {
            var open: [max_depth + 1]u16 = undefined;
            const n = e.opened(e.stack[0..at.len], v, &open);
            if (n > max_depth) return e.tooDeep(at.kind, open[0..n]);
            e.arrive(at, open[0..n], null);
        }

        /// The stack that is one view too deep where `v` opens at `at`, and no state: a view
        /// the call a quit runs first asks with, whose end leaves `at`'s stack, or what is under
        /// the transient views it closed, and nothing deeper.
        fn fits(e: *Self, at: At, v: u16) void {
            var open: [max_depth + 1]u16 = undefined;
            const n = e.opened(e.stack[0..at.len], v, &open);
            if (n > max_depth) e.tooDeep(at.kind, open[0..n]);
        }

        /// The view at `j` of the stack at `at`, whose `requires` fails, is left where it is,
        /// as the runtime leaves it: `.back` takes it out, `.home` with the views between it and
        /// the main view; a view its `otherwise` names of its kind takes its place, a main view
        /// that of the main view or of the whole stack, and one of another kind opens over the
        /// views under it once it is out. A question on top stays there. No stack it makes is
        /// deeper than the one it comes from.
        fn leave(e: *Self, at: At, j: usize) void {
            const t = e.t;
            const stack = e.stack[0..at.len];
            const left = &t.views[stack[j]];
            var open: [max_depth + 1]u16 = undefined;
            var n: usize = 0;
            // The views under the question on top, where one is over the view left.
            const top = stack[at.len - 1];
            const question = j + 1 < at.len and e.asked(top);
            const under = stack[0 .. at.len - @intFromBool(question)];
            switch (left.requires.?) {
                .back => if (j != 0) {
                    @memcpy(open[0..j], under[0..j]);
                    @memcpy(open[j .. under.len - 1], under[j + 1 ..]);
                    n = under.len - 1;
                } else return,
                .home => if (j != 0) {
                    open[0] = under[0];
                    @memcpy(open[1 .. under.len - j], under[j + 1 ..]);
                    n = under.len - j;
                } else return,
                .view => |v| if (t.views[v].kind == left.kind) {
                    @memcpy(open[0..under.len], under);
                    open[j] = v;
                    n = under.len;
                } else {
                    var rest: [max_depth]u16 = undefined;
                    var r: usize = 0;
                    // A main view opens over nothing; another opens over the views under it once
                    // the view left is out.
                    if (t.views[v].kind != .main) {
                        @memcpy(rest[0..j], under[0..j]);
                        @memcpy(rest[j .. under.len - 1], under[j + 1 ..]);
                        r = under.len - 1;
                    }
                    n = e.opened(rest[0..r], v, &open);
                },
                // The checks allow only back, home or a view.
                else => return,
            }
            if (question) {
                open[n] = top;
                n += 1;
            }
            if (n > max_depth) return e.tooDeep(at.kind, open[0..n]);
            e.arrive(at, open[0..n], null);
        }

        /// Does an operation ask with the view `v`?
        fn asked(e: *const Self, v: u16) bool {
            for (e.t.operations) |op| for (op.asks) |a| if (a == v) return true;
            return false;
        }

        /// `base` with `v` opened over it as its kind opens, in `open`: its length.
        fn opened(e: *const Self, base: []const u16, v: u16, open: *[max_depth + 1]u16) usize {
            const t = e.t;
            var n = base.len;
            @memcpy(open[0..n], base);
            const kind = t.views[v].kind;
            switch (kind) {
                .main => n = 0,
                .dialog => {
                    while (n > 0 and t.views[open[n - 1]].kind.rank() != 0) n -= 1;
                    if (n > 0 and open[n - 1] == v) return n;
                },
                .foldout, .popover, .menu => while (n > 0 and t.views[open[n - 1]].kind.rank() >= kind.rank()) {
                    n -= 1;
                },
            }
            open[n] = v;
            return n + 1;
        }

        // ---- what is wrong ----

        fn put(e: *Self, text: []const u8) void {
            const room = e.said.len - e.said_len;
            const n = @min(room, text.len);
            @memcpy(e.said[e.said_len .. e.said_len + n], text[0..n]);
            e.said_len += n;
        }

        fn putNumber(e: *Self, number: usize) void {
            var digits: [20]u8 = undefined;
            var at: usize = digits.len;
            var left = number;
            while (true) {
                at -= 1;
                digits[at] = @intCast('0' + left % 10);
                left /= 10;
                if (left == 0) break;
            }
            e.put(digits[at..]);
        }

        fn tooDeep(e: *Self, kind: u16, views: []const u16) void {
            if (e.said_len != 0) return;
            e.put("a window of ");
            e.put(e.t.windows[kind].name);
            e.put(" can hold a stack of ");
            e.putNumber(views.len);
            e.put(" views, and the machine's max_depth is ");
            e.putNumber(max_depth);
            e.put(": ");
            for (views, 0..) |v, i| {
                if (i != 0) e.put(", ");
                e.put(e.t.views[v].name);
            }
        }

        fn tooLarge(e: *Self, what: []const u8, size: usize, of: []const u8, name: []const u8) void {
            if (e.said_len != 0) return;
            e.put("the machine is too large for the listing of its stacks: ");
            e.put(what);
            e.putNumber(size);
            e.put(of);
            e.put("; a listing with a greater `");
            e.put(name);
            e.put("` in its uim.stacks.Sizes holds it");
        }
    };
}
