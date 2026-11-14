//! Running out of memory in the compiler: every allocation of the loader and
//! the generator is made to fail once. Each must report `error.OutOfMemory`
//! and leak nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compiler = @import("compiler");
const expect = std.testing.expect;

/// A machine that uses every part of the format, and its types.
const machine_text = @embedFile("oom.ziggy");
const types = @embedFile("oom.ziggy-schema");

/// A machine with mistakes, so that the loader also writes diagnostics.
const broken_text =
    \\.format = "ui-machine/1", .start = "Nowhere", .state = "Broken",
    \\.views = {"home": .{ .kind = "window", .form = "G", .params = {"maxLength": 1},
    \\  .actions = {"Go": .{ .do = .{ .replace = "back" }, .when = {"Variable": "x"} }} }},
    \\.operations = {"Op.A": .{ .mode = "slow" }}
;

fn loadOnce(gpa: Allocator, text: []const u8, valid: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diags: compiler.load.Diagnostics = .init(gpa);
    defer diags.deinit();
    if (compiler.load.load(arena.allocator(), text, types, "test.ziggy", &diags)) |_| {
        try expect(valid);
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidMachine => try expect(!valid and diags.messages.items.len > 5),
    }
}

test "the loader" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadOnce, .{ machine_text, true });
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadOnce, .{ broken_text, false });
}

fn generateOnce(gpa: Allocator) !void {
    var diags: compiler.gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    // The caller's writer is not under test: it has memory.
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const source: compiler.gen.Source = .{ .machine = machine_text, .types = types, .name = "test.ziggy" };
    try compiler.gen.generate(gpa, source, &out.writer, &diags);
    try expect(std.mem.indexOf(u8, out.written(), "pub const machine: m.Machine") != null);
}

test "the generator" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generateOnce, .{});
}

fn headerOnce(gpa: Allocator) !void {
    var diags: compiler.gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const source: compiler.gen.Source = .{ .machine = machine_text, .types = types, .name = "test.ziggy" };
    try compiler.gen.generateHeader(gpa, source, "t", &out.writer, &diags);
    try expect(std.mem.indexOf(u8, out.written(), "struct t_Subject {") != null);
}

test "the header" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, headerOnce, .{});
}
