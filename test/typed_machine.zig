//! A machine whose types cross the C ABI, for typed_test.zig: every kind of
//! field, ints of several widths, a list of structs, types that hold
//! themselves, an enum with a text and the machine's texts.

const uim = @import("uim");

pub const State = struct {};

pub const Path = struct {
    path: []const u8,
};

pub const Item = struct {
    name: []const u8,
    tags: []const []const u8,
    size: ?u32 = null,
};

pub const Pick = struct {
    count: i64,
    ratio: ?f64 = null,
    flag: ?bool = null,
    mode: ?Speed = null,
    note: ?[]const u8 = null,
    items: ?[]const Item = null,
    where: ?Where = null,
    sizes: ?[]const i16 = null,
    modes: ?[]const Letter = null,
};

pub const Speed = enum {
    fast,
    slow,
    very_slow,

    pub fn text(value: Speed) []const u8 {
        return switch (value) {
            .fast => "Fast",
            .slow => "Slow",
            .very_slow => "Very slow\u{2026}",
        };
    }
};

pub const Where = struct {
    x: i32,
    label: ?[]const u8 = null,
};

pub const Letter = enum { a, b };

/// What a shell creates a core with.
pub const Setup = struct {
    label: []const u8,
    limit: ?u32 = null,
};

pub const Found = struct {
    items: []const Item,
    total: u64,
    mode: ?Pace = null,
};

pub const Pace = enum { fast, slow };

pub const Model = struct {
    last: ?[]const u8 = null,
};

pub const Sure = struct {
    sure: bool,
};

pub const Loose = struct {
    value: []const u8,
    labels: ?[]const Label = null,
};

pub const Tree = struct {
    children: ?[]const Tree = null,
};

pub const RenameFields = struct {
    name: ?[]const u8 = null,
    keep: ?bool = null,
};

pub const Chain = struct {
    name: []const u8,
    next: ?*const Chain = null,
};

pub const Oddity = enum { odd, odder };

/// A label: a key and its value.
pub const Label = struct { key: []const u8, value: []const u8 };

/// What the app says, on every platform.
pub const texts = struct {
    pub const pick = "Pick";
    /// Every byte C escapes: a quote, a backslash, a question mark (which
    /// could begin a trigraph), a newline, a tab and UTF-8.
    pub const tricky = "\"Say \\what\"??=\n\tnext \u{2026} \u{1F600}";
    pub const empty: []const u8 = "";
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .texts = texts,
    .state = State,
    .other_errors = &.{ .@"Pick.Gone", .@"Pick.Failed" },
    .conditions = conditions,
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .error_data = &.{ .{ .name = .@"Pick.Conflict", .type = Path }, .{ .name = .@"Pick.Odd", .type = Oddity } },
    .notifications = &.{ .{ .name = .moved, .type = Path }, .{ .name = .linked, .type = Chain } },
    .forms = &.{.{ .name = .Rename, .type = RenameFields }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .view_model = Model,
            .lists = &.{.{ .name = .items, .type = Item }},
            .actions = &.{
                .{ .name = .open, .do = .to(.Detail), .payload = Path },
                .{ .name = .pick, .do = .to(.@"Op.Pick"), .payload = Pick },
                .{ .name = .loose, .do = .to(.@"Op.Loose"), .payload = Loose },
                .{ .name = .plain, .do = .to(.@"Op.Plain") },
                .{ .name = .run, .do = .to(.@"Op.Run"), .payload = Pick },
                .{ .name = .quit, .do = .quit },
            },
        },
        .{
            .name = .Detail,
            .kind = .dialog,
            .form = .Rename,
            .params = Path,
            .view_model = Model,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .confirm, .do = .back, .payload = Sure },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .view_model = Model,
            .actions = &.{
                .{ .name = .close, .do = .back },
            },
        },
    },
    .subject = Path,
    .settings = Setup,
    // Each operation asks for the effects it lists in their order, with its own request where the
    // effect takes one: Op.Loose takes two steps.
    .operations = &.{
        .{ .name = .@"Op.Pick", .then = .stay, .request = Pick, .subject = true, .effects = &.{.@"Fs.Pick"} },
        .{ .name = .@"Op.Loose", .then = .stay, .request = Loose, .effects = &.{ .@"Fs.Plain", .@"Fs.Loose" } },
        .{ .name = .@"Op.Plain", .then = .stay, .effects = &.{.@"Fs.Plain"} },
        .{ .name = .@"Op.Run", .then = .stay, .request = Pick, .effects = &.{.@"Fs.Run"} },
    },
    .effects = &.{
        .{ .name = .@"Fs.Pick", .request = Pick, .result = Found },
        .{ .name = .@"Fs.Loose", .request = Loose, .result = Tree },
        .{ .name = .@"Fs.Plain" },
        .{ .name = .@"Fs.Run", .request = Pick, .result = Pick },
    },
};

pub const M = uim.Compiled(machine);
const View = M.View;
const ViewParams = M.ViewParams;
const Context = M.Context;
const Payload = M.Payload;

pub const conditions = struct {};
