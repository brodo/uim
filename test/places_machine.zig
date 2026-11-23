//! A machine with a condition in every place one can stand, constant params
//! and payloads, for compile_test.zig.

const std = @import("std");
const uim = @import("uim");

pub const State = struct {
    sync: Sync,
    store: ?Store = null,
};

pub const Sync = struct {
    status: Status,
    labels: []const Label,
};

pub const Status = enum { idle, busy };

pub const Store = struct {
    open: bool,
};

pub const Path = struct {
    path: []const u8,
};

pub const Pick = struct {
    count: i64,
    label: ?[]const u8 = null,
};

pub const Tagged = struct {
    tags: ?[]const StatusLabel = null,
    where: ?Where = null,
    label: ?[]const u8 = null,
};

pub const Where = struct {
    x: i64,
    next: ?*const Where = null,
};

/// A label: a key and its value.
pub const Label = struct { key: []const u8, value: []const u8 };

/// A status by its key.
pub const StatusLabel = struct { key: []const u8, value: Status };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .other_errors = &.{.@"Sync.Failed"},
    .conditions = &.{
        .{ .name = .notBusy, .reads = &.{.state(.@"sync.status")} },
        .{ .name = .storeOpen, .reads = &.{.live} },
        .{ .name = .pathIsAbsolute, .reads = &.{.param(.path)} },
        .{ .name = .onDetailWithPath, .reads = &.{ .view, .params } },
        .{ .name = .atLeastTwo, .reads = &.{.payload} },
        .{ .name = .syncFailedWithoutLabel, .reads = &.{ .context, .@"error" } },
        .{ .name = .autoIsOn, .reads = &.{ .state(.@"sync.labels"), .view } },
        .{ .name = .always },
    },
    .holds = conditions,
    .global = &.{
        .{ .name = .count, .do = .stay, .when = .onDetailWithPath },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .actions = &.{
                .{ .name = .plain, .do = .stay },
                .{ .name = .free, .do = .stay, .when = .always },
                .{ .name = .sync, .do = .to(.@"Op.Sync"), .when = .notBusy },
                .{ .name = .open, .do = .to(.Detail), .payload = Path },
                .{ .name = .pick, .do = .to(.Pick), .payload = Pick },
                .{ .name = .fixed, .do = .to(.Detail), .params = .of(.{ .path = "/fixed", .label = "f" }) },
                .{ .name = .tagged, .do = .to(.@"Op.Tag"), .params = .of(.{
                    .tags = .{.{ .key = "a", .value = .idle }},
                    .where = .{ .x = 2, .next = &.{ .x = 3 } },
                }) },
            },
        },
        .{
            .name = .Detail,
            .kind = .dialog,
            .global = true,
            .params = Path,
            .requires = .{ .holds = .storeOpen, .otherwise = .back },
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .reveal, .do = .back, .when = .pathIsAbsolute },
            },
        },
    },
    .routes = &.{
        .{ .name = .Pick, .cases = &.{
            .{ .when = .atLeastTwo, .do = .to(.Home) },
            .{ .when = .syncFailedWithoutLabel, .do = .stay },
        }, .otherwise = .stay },
    },
    .operations = &.{
        .{ .name = .@"Op.Sync", .then = .stay, .mode = .concurrent },
        .{ .name = .@"Op.Tag", .then = .stay, .params = Tagged, .request = Tagged, .effects = &.{.Tag} },
    },
    .effects = &.{.{ .name = .Tag, .request = Tagged, .result = Store }},
    .tasks = &.{
        .{ .name = .AutoSync, .op = .@"Op.Sync", .when = .autoIsOn },
    },
};

pub const M = uim.Compiled(machine);
pub const View = M.View;
pub const ViewParams = M.ViewParams;
pub const Context = M.Context;
pub const Payload = M.Payload;

pub const conditions = struct {
    /// Reads a value of the state.
    pub fn notBusy(status: Status) bool {
        return status != .busy;
    }

    /// Reads the live state, whole, by value.
    pub fn storeOpen(s: State) bool {
        const store = s.store orelse return false;
        return store.open;
    }

    /// Reads a param of its view.
    pub fn pathIsAbsolute(path: []const u8) bool {
        return std.mem.startsWith(u8, path, "/");
    }

    /// A global action reads the top view and whichever params it holds.
    pub fn onDetailWithPath(view: View, params: ViewParams) bool {
        return view == .Detail and params == .Detail and params.Detail.path.len != 0;
    }

    /// A route reads the payload of whichever type it is.
    pub fn atLeastTwo(payload: Payload) bool {
        return switch (payload) {
            .Pick => |pick| pick.count >= 2,
            else => false,
        };
    }

    /// A route reads the error and the context.
    pub fn syncFailedWithoutLabel(context: Context, failed: ?M.ErrorInfo) bool {
        const e = failed orelse return false;
        return e.name == .@"Sync.Failed" and context.label == null;
    }

    /// A task reads the state and the top view.
    pub fn autoIsOn(labels: []const Label, view: View) bool {
        if (view != .Home) return false;
        for (labels) |label| {
            if (std.mem.eql(u8, label.key, "auto")) return std.mem.eql(u8, label.value, "on");
        }
        return false;
    }

    /// Reads nothing.
    pub fn always() bool {
        return true;
    }
};
