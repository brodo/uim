//! A machine that uses every part of the format, for oom_test.zig.

const std = @import("std");
const uim = @import("uim");

pub const State = struct {
    ok: bool,
    forms: Forms,
};

pub const Forms = struct {
    F: ?FormState = null,
};

pub const FormState = struct {
    valid: ?bool = null,
};

pub const Id = struct {
    id: []const u8,
};

pub const Title = struct {
    title: ?[]const u8 = null,
    params: ?[]const Label = null,
};

pub const Subject = struct {
    op: []const u8,
};

pub const Watched = struct {
    ok: bool,
};

pub const FFields = struct {
    name: ?[]const u8 = null,
};

pub const Row = struct {
    name: []const u8,
};

pub const Done = struct {
    tags: []const []const u8,
};

pub const Step = struct {
    percent: i64,
};

pub const Broken = struct {
    @"error": bool,
};

/// A label: a key and its value.
pub const Label = struct { key: []const u8, value: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Init"),
    .state = State,
    .other_errors = &.{.@"E.Bad"},
    .conditions = conditions,
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .error_data = &.{.{ .name = .@"E.Net", .type = Subject }},
    .notifications = &.{.{ .name = .watcher, .type = Watched }},
    .forms = &.{.{ .name = .F, .type = FFields }},
    .global = &.{
        .{ .name = .quit, .do = .quit },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Title,
            .lists = &.{.{ .name = .rows, .type = Row }},
            .actions = &.{
                .{ .name = .open, .do = .to(.Dlg), .payload = Id },
                .{ .name = .load, .do = .to(.@"Op.Load") },
                .{ .name = .sync, .do = .to(.@"Op.Sync") },
                .{ .name = .pure, .do = .to(.@"Op.Pure") },
                .{ .name = .bad, .do = .to(.@"Op.Bad") },
            },
        },
        .{
            .name = .Dlg,
            .kind = .dialog,
            .form = .F,
            .params = Id,
            .view_model = Title,
            .requires = .{ .holds = .ok, .otherwise = .back },
            .actions = &.{
                .{ .name = .submit, .do = .to(.Pick), .valid_form = true },
                .{ .name = .close, .do = .back },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .view_model = Title,
            .actions = &.{
                .{ .name = .close, .do = .back },
            },
        },
    },
    .routes = &.{
        .{ .name = .Pick, .cases = &.{
            .{ .when = .paramsIdMatchesX, .do = .to(.@"Op.Save") },
        }, .otherwise = .back },
    },
    .operations = &.{
        .{ .name = .@"Op.Init", .then = .to(.Home), .request = Subject, .subject = Subject },
        .{ .name = .@"Op.Save", .then = .back, .cancellable = true, .params = Id, .request = Subject, .result = Done, .subject = Subject, .progress = Step },
        .{ .name = .@"Op.Load", .then = .stay, .mode = .concurrent, .request = Subject, .subject = Subject },
        .{ .name = .@"Op.Sync", .then = .stay, .mode = .detached, .request = Subject, .subject = Subject },
        .{ .name = .@"Op.Pure", .then = .stay },
        .{ .name = .@"Op.Bad", .then = .stay },
        .{ .name = .@"Op.Tick", .then = .stay, .request = Subject, .subject = Subject },
    },
    .tasks = &.{
        .{ .name = .Tick, .op = .@"Op.Tick", .when = .ok },
    },
};

pub const M = uim.Compiled(machine);
const View = M.View;
const ViewParams = M.ViewParams;
const Context = M.Context;
const Payload = M.Payload;

pub const conditions = struct {
    pub fn ok(s: *const State) bool {
        return s.ok;
    }

    pub fn paramsIdMatchesX(_: *const State, _: ?View, params: Context) bool {
        return (if (params.id) |it| std.mem.startsWith(u8, it, "x") else false);
    }
};
