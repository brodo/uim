const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The thread sanitizer, on the library and its tests: the host's threads and the seeds of an
    // exploration, each on a thread of its own, run under it.
    const sanitize_thread = b.option(bool, "sanitize-thread", "Build the library and its tests with TSan");

    // The library an app links: what a machine is written in and compiled
    // into, the runtime, the host, the C ABI and the simulator.
    const uim = b.addModule("uim", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = sanitize_thread,
    });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = uim })).step);

    // The tests, each on machines written in Zig beside it.
    for ([_][]const u8{
        "test/compile_test.zig",               "test/check_test.zig",              "test/runtime_test.zig",
        "test/steps_test.zig",                 "test/host_test.zig",               "test/sim_test.zig",
        "test/typed_executor_test.zig",        "test/message_log_test.zig",        "test/large_test.zig",
        "test/time_test.zig",                  "test/sources_test.zig",            "test/reasons_test.zig",
        "test/projections_test.zig",           "test/once_more_test.zig",          "test/quit_test.zig",
        "test/many_actions_test.zig",          "test/hosted_test.zig",             "test/ends_call_test.zig",
        "test/quiet_error_test.zig",           "test/internal_error_test.zig",     "test/hosted_once_more_test.zig",
        "test/turns_spike_test.zig",           "test/turns_test.zig",              "test/two_payloads_spike_test.zig",
        "test/windows_spike_test.zig",         "test/windows_sim_test.zig",        "test/stopping_spike_test.zig",
        "test/once_more_ends_test.zig",        "test/reopen_with_spike_test.zig",  "test/stacks_test.zig",
        "test/waiting_after_failure_test.zig", "test/swarm_test.zig",              "test/scheduled_test.zig",
        "test/hosted_points_test.zig",         "test/hosted_exploration_test.zig", "test/secret_test.zig",
        "test/under_test.zig",                 "test/asks_test.zig",               "test/asks_end_test.zig",
        "test/scripts_test.zig",               "test/type_names_spike_test.zig",   "test/at_quit_test.zig",
        "test/given_test.zig",                 "test/asks_cancelling_test.zig",    "test/fallbacks_test.zig",
        "test/view_error_test.zig",            "test/app_error_test.zig",          "test/many_reasons_test.zig",
        "test/task_errors_test.zig",           "test/app_given_sim_test.zig",      "test/late_types_test.zig",
        "test/request_contract_test.zig",      "test/sim_values_test.zig",         "test/cancel_of_test.zig",
        "test/model_opens_test.zig",           "test/refusals_test.zig",           "test/abi_payload_test.zig",
        "test/payload_names_test.zig",         "test/invariant_faults_test.zig",   "test/offers_test.zig",
        "test/stopped_internal_test.zig",      "test/unrouted_internal_test.zig",  "test/history_test.zig",
        "test/layers_planted_test.zig",        "test/growth_test.zig",             "test/work_test.zig",
        "test/sometimes_test.zig",             "test/directed_test.zig",           "test/relations_test.zig",
        "test/world_step_test.zig",            "test/ending_test.zig",             "test/open_with_test.zig",
        "test/on_edit_test.zig",               "test/over_test.zig",               "test/beside_test.zig",
    }) |path| {
        const tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(path),
                .target = target,
                .optimize = optimize,
                .sanitize_thread = sanitize_thread,
                .imports = &.{.{ .name = "uim", .module = uim }},
            }),
        });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    // A program that runs sessions outside a test, whose root file asks the library to count what
    // its app core states is sometimes so: it ends with 0 where the sessions counted it.
    const sometimes_program = b.addExecutable(.{
        .name = "sometimes_program",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/sometimes_program.zig"),
            .target = target,
            .optimize = optimize,
            .sanitize_thread = sanitize_thread,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    const sometimes_run = b.addRunArtifact(sometimes_program);
    sometimes_run.expectExitCode(0);
    test_step.dependOn(&sometimes_run.step);

    // The example app of docs/getting-started.md, which a test holds the doc's code to: its
    // tests, and `zig build shelf`, which runs it in a terminal.
    const shelf_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/shelf/shelf_test.zig"),
            .target = target,
            .optimize = optimize,
            .sanitize_thread = sanitize_thread,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    const shelf_step = b.step("shelf-tests", "Run the tests of the example app alone, and check its doc");
    shelf_step.dependOn(&b.addRunArtifact(shelf_tests).step);
    test_step.dependOn(shelf_step);
    // The docs show the example's code as it is: the test reads both, copied beside it.
    const doc_dir = b.addWriteFiles();
    _ = doc_dir.addCopyDirectory(b.path("docs"), "docs", .{ .include_extensions = &.{".md"} });
    _ = doc_dir.addCopyDirectory(b.path("examples/shelf"), "shelf", .{});
    const doc_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = doc_dir.addCopyFile(b.path("examples/doc_test.zig"), "doc_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    shelf_step.dependOn(&b.addRunArtifact(doc_tests).step);
    const shelf_exe = b.addExecutable(.{
        .name = "shelf",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/shelf/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    const shelf_run = b.addRunArtifact(shelf_exe);
    shelf_run.stdio = .inherit;
    b.step("shelf", "Run the example app of docs/getting-started.md in a terminal").dependOn(&shelf_run.step);

    // A process that ends in a session names it (src/sessions.zig): test/ends_in_session.zig
    // runs a session of each kind on a machine whose app core asserts what the third put
    // breaks (`uim.Always`). Each run passes only if it ends by the signal of an abort, with the
    // panic line that names the assertion and with what names the session on its standard
    // error, which the build shows for no run that passes. A session on a scheduler names the
    // same history each time; the others are held to what every course of theirs prints. Where
    // assertions are off, or the platform has no such signal, nothing is run.
    const os = target.result.os.tag;
    const signalled = os == .linux or os.isDarwin() or os.isBSD();
    if (signalled and (optimize == .debug or optimize == .safe)) {
        const has_scheduler = switch (target.result.cpu.arch) {
            .aarch64, .x86_64 => true,
            else => false,
        };
        const swarm = ".{ .hold_chance = 0.4, .swarm = .{ .full = 3 }, .shell_chance = 0.5 }";
        const Ends = struct { root: []const u8, kind: []const u8, scheduler: bool = false, names: []const []const u8 };
        const Program = struct { root: []const u8, exe: *std.Build.Step.Compile };
        var programs: std.ArrayList(Program) = .empty;
        for ([_]Ends{
            .{ .root = "test/ends_in_session.zig", .kind = "explored", .scheduler = true, .names = &.{
                "panic: assertion puts_within_most failed",
                "\nuim: the process ends in a session of the simulator, on its thread:\n" ++
                    "  round 4 of an exploration through a host, seed 1, of at most 50\n" ++
                    "  it runs again in its round 4 by: exploreScheduled(gpa, io, &maker, &.{1}, .{ .rounds = 50, " ++
                    ".messages = 60, .starts = 16, .swarm = .{ .full = 3 } })\n" ++
                    "  a session through a host on a scheduler, seed 14971601782005023387\n",
                "  with them, it runs again by: courseTurns(gpa, &maker, turns, 60, " ++ swarm ++ ")\n",
                "  its history, 19 entries, the last the newest:\n",
                "    send put, revision 1 <- send put {}\n      execute Put #3 at step 1\n      check\n" ++
                    "    result of #3 at step 1\n\n",
            } },
            .{ .root = "test/ends_in_session.zig", .kind = "scheduled", .scheduler = true, .names = &.{
                "panic: assertion puts_within_most failed",
                "\nuim: the process ends in a session of the simulator, on its thread:\n" ++
                    "  a session through a host on a scheduler, seed 1\n" ++
                    "  it runs again by: courseScheduledWith(gpa, &maker, 1, 60, " ++ swarm ++ ")\n",
                "  its history, 19 entries, the last the newest:\n" ++
                    "    start, seed 1, the world's 14971601782005023387\n",
                "      execute Put #3 at step 1\n      check\n    result of #3 at step 1\n\n",
            } },
            // A task that needs more than its stack faults at the page that guards its end, and
            // Zig's message of the fault aborts: the session on the thread that faulted is named.
            .{
                .root = "test/ends_in_session.zig",
                .kind = "overflow",
                .scheduler = true,
                .names = &.{
                    " at address 0x",
                    "\nuim: the process ends in a session of the simulator, on its thread:\n" ++
                        "  a session through a host on a scheduler, seed 1\n",
                    // The third put's execute faulted before the history recorded it.
                    "  its history, 16 entries, the last the newest:\n",
                    "    send put, revision 2\n\n",
                },
            },
            .{ .root = "test/ends_in_session.zig", .kind = "replay", .scheduler = true, .names = &.{
                "panic: assertion puts_within_most failed",
                "  a replay of a history of 58 entries on one thread, at entry 19\n" ++
                    "  it runs again by: replayHosted(gpa, &maker, history), with its history\n",
                "      execute Put #3 at step 1\n      check\n    result of #3 at step 1\n\n",
            } },
            // On the host's core thread, which entered no session: what lasts of the session.
            .{ .root = "test/ends_in_session.zig", .kind = "threads", .names = &.{
                "panic: assertion puts_within_most failed",
                "\nuim: the process ends on a thread that entered no session of the simulator; 1 ran:\n" ++
                    "  a session through a host on real threads, seed 1\n" ++
                    "  on threads the seed may take another course; on a scheduler it runs by: " ++
                    "simulateScheduled(gpa, &maker, 1, 60), a course of its own\n" ++
                    "  the effects it answers as the shell:",
                "  its history is read by no other thread as it runs: simulateHostedKeeping writes it to a " ++
                    "file as it goes, which a later process replays\n\n",
            } },
            // With the simulator's panic handler in the program's root: named before the panic.
            .{ .root = "test/ends_in_session_panic.zig", .kind = "threads", .names = &.{
                "which a later process replays\n\nthread ",
                "panic: assertion puts_within_most failed",
            } },
        }) |case| {
            if (case.scheduler and !has_scheduler) continue;
            // Each program is compiled once, whatever kinds of sessions run it.
            const program = for (programs.items) |p| {
                if (std.mem.eql(u8, p.root, case.root)) break p.exe;
            } else made: {
                const exe = b.addExecutable(.{
                    .name = "ends_in_session",
                    .root_module = b.createModule(.{
                        .root_source_file = b.path(case.root),
                        .target = target,
                        .optimize = optimize,
                        .sanitize_thread = sanitize_thread,
                        .imports = &.{.{ .name = "uim", .module = uim }},
                    }),
                });
                programs.append(b.allocator, .{ .root = case.root, .exe = exe }) catch @panic("OOM");
                break :made exe;
            };
            const run = b.addRunArtifact(program);
            run.setName(b.fmt("run ends_in_session {s}", .{case.kind}));
            run.addArgs(&.{ case.kind, "1", "60" });
            run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
            for (case.names) |text| run.expectStdErrMatch(text);
            test_step.dependOn(&run.step);
        }

        // A session that keeps its history in a file as it goes leaves it where the assertion
        // ends the process; a later process reads it back and replays it to the same assertion,
        // and a round's turns, with what each knew, run it again (`Keep`, `readKept`).
        const program = programs.items[0].exe;
        const Kept = struct { kind: []const u8, file: []const u8, scheduler: bool = false };
        for ([_]Kept{
            .{ .kind = "threads", .file = "history-1.jsonl" },
            .{ .kind = "explored", .file = "history-round-of-1.jsonl", .scheduler = true },
        }) |case| {
            if (case.scheduler and !has_scheduler) continue;
            const run = b.addRunArtifact(program);
            run.setName(b.fmt("run ends_in_session {s}, keeping its history", .{case.kind}));
            run.addArgs(&.{ case.kind, "1", "60" });
            const dir = run.addOutputDirectoryArg("kept");
            run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
            run.expectStdErrMatch(b.fmt("  its history is written to the file {s} as it goes", .{case.file}));
            for ([_][]const u8{ "kept", "kept_turns" }) |reads| {
                // A history of real threads has one turn, of its seed alone, which takes a course
                // of its own on a scheduler.
                if (std.mem.eql(u8, reads, "kept_turns") and !case.scheduler) continue;
                const again = b.addRunArtifact(program);
                again.setName(b.fmt("run ends_in_session {s} of {s}", .{ reads, case.kind }));
                again.addArg(reads);
                again.addDirectoryArg(dir);
                again.addArg(case.file);
                again.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
                again.expectStdErrMatch("panic: assertion puts_within_most failed");
                again.expectStdErrMatch("    result of #3 at step 1\n\n");
                if (std.mem.eql(u8, reads, "kept")) again.expectStdErrMatch("  a replay of a history of ");
                test_step.dependOn(&again.step);
            }
        }
    }

    // What doesn't compile: each file of test/refused/ holds one mistake, which
    // Zig's compiler, the C ABI, the header or the host refuses. Its build
    // passes only if it fails with the error beside it.
    const Refused = struct { name: []const u8, @"error": []const u8 };
    for ([_]Refused{
        .{
            .name = "unknown_target",
            .@"error" = "error: views.Home.actions.go: \"Nowhere\" is not a view, a route or an operation",
        },
        .{
            .name = "field_without_label",
            .@"error" = "error: forms.Note.label: of body: the label is empty; " ++
                "a form that declares labels labels every field",
        },
        .{
            .name = "condition_of_another_type",
            .@"error" = "error: conditions.idle: it reads the state sync.status, a " ++
                "condition_of_another_type.Status, but its function takes a bool there",
        },
        .{
            .name = "condition_reads_what_its_place_lacks",
            .@"error" = "error: tasks.Sync: the condition \"hasPath\" reads the param path, " ++
                "which a task doesn't have",
        },
        .{
            .name = "condition_not_at_compile_time",
            .@"error" = "condition_not_at_compile_time.zig:21:22: error: unable to resolve comptime value",
        },
        .{
            .name = "no_c_layout",
            .@"error" = "error: views.Home.actions.pick.payload: in no_c_layout.Pick.either: " ++
                "C has no layout for the union no_c_layout.Either: a union that crosses is a union(enum)",
        },
        .{
            .name = "int_of_odd_width",
            .@"error" = "error: views.Home.actions.pick.payload: in int_of_odd_width.Pick.where.line: " ++
                "C has no type for a u7",
        },
        .{
            .name = "float_of_odd_width",
            .@"error" = "error: notifications.Saved: in float_of_odd_width.Saved.ratio: C has no type for a f16",
        },
        .{
            .name = "field_without_c_type",
            .@"error" = "error: views.Home.lists.picks: in field_without_c_type.Pick.rows[].cells: " ++
                "no C type holds a [4]u8",
        },
        .{
            .name = "union_without_case",
            .@"error" = "error: views.Home.actions.pick.payload: in union_without_case.Pick.shape: " ++
                "C has no layout for union_without_case.Shape, which has no case",
        },
        .{
            .name = "case_called_tag",
            .@"error" = "error: views.Home.actions.pick.payload: in case_called_tag.Pick.shape.tag: " ++
                "a case is a field beside the tag of the C struct, so it can't be called tag",
        },
        .{
            .name = "has_beside_optional",
            .@"error" = "error: views.Home.actions.pick.payload: in has_beside_optional.Pick.count: " ++
                "C holds a ?T with a has_count in front of it, which is a field of Pick too; " ++
                "one of the two is named otherwise",
        },
        .{
            .name = "len_beside_list",
            .@"error" = "error: views.Home.actions.pick.payload: in len_beside_list.Pick.lines: " ++
                "C holds a list with a lines_len beside it, which is a field of Pick too; " ++
                "one of the two is named otherwise",
        },
        .{
            .name = "field_not_an_identifier",
            .@"error" = "error: views.Home.actions.pick.payload: in field_not_an_identifier.Pick.first line: " ++
                "C can't call a field so: its name has letters, digits and _ alone",
        },
        .{
            .name = "case_called_as_cpp_word",
            .@"error" = "error: views.Home.actions.pick.payload: in case_called_as_cpp_word.Pick.shape.concept: " ++
                "C or C++ reserves the word, so a field can't be called so",
        },
        .{
            .name = "case_of_list",
            .@"error" = "error: views.Home.actions.pick.payload: in case_of_list.Pick.shape.lines: " ++
                "a case is a value, a *const to a struct or a union, " ++
                "or a string, not a []const i64; a list gets a struct of its own",
        },
        .{
            .name = "case_of_optional",
            .@"error" = "error: views.Home.actions.pick.payload: in case_of_optional.Pick.shape.line: " ++
                "a case can't be a ?T; a case without a value is void",
        },
        .{
            .name = "case_without_c_type",
            .@"error" = "error: views.Home.actions.pick.payload: in case_without_c_type.Pick.shape.bytes: " ++
                "no C type holds a [2]u8",
        },
        .{
            .name = "pointer_not_boxed",
            .@"error" = "error: views.Home.actions.pick.payload: in pointer_not_boxed.Pick.count: " ++
                "a pointer must be a ?*const to a struct or a union",
        },
        .{
            .name = "list_not_const",
            .@"error" = "error: views.Home.actions.pick.payload: in list_not_const.Pick.lines: " ++
                "a list must be a []const",
        },
        .{
            .name = "list_of_lists",
            .@"error" = "error: views.Home.actions.pick.payload: in list_of_lists.Pick.rows: " ++
                "no C type holds a list of []const i64",
        },
        .{
            .name = "pointer_to_many",
            .@"error" = "error: views.Home.actions.pick.payload: in pointer_to_many.Pick.bytes: " ++
                "no C type holds a [*]const u8",
        },
        .{
            .name = "one_c_name",
            .@"error" = "error: the type one_c_name.files.Item and the type one_c_name.tags.Item " ++
                "both make the C name <prefix>_Item",
        },
        .{
            .name = "executor_of_many_as_one",
            .@"error" = "error: Executor.of(.Save, impl) serves one effect: executor_of_many_as_one.Saver needs " ++
                "run(job: *Job, request: M.RequestOf(effect)) !M.ResultOf(effect); " ++
                "one that serves many is routed with routesOf",
        },
        .{
            .name = "executor_of_one_as_many",
            .@"error" = "error: routesOf serves many effects: executor_of_one_as_many.Saver needs " ++
                "run(comptime effect: M.Effect, job: *Job, request: M.RequestOf(effect)) !M.ResultOf(effect); " ++
                "one that serves one is routed with Executor.of",
        },
        .{ .name = "effect_routed_twice", .@"error" = "error: Save is listed twice" },
        .{
            .name = "every_of_two_kinds",
            .@"error" = "error: sources.Clock: uim.host.every runs a source that posts one kind or starts one " ++
                "task, but it posts 2 and starts 0",
        },
        .{
            .name = "every_of_a_kind_with_data",
            .@"error" = "error: sources.Clock: uim.host.every runs a source that posts a kind that carries " ++
                "nothing or a uim.Instant, but tick carries a every_of_a_kind_with_data.Count",
        },
        .{
            .name = "param_unlike_field",
            .@"error" = "error: views.Edit.params.title: the param is a i64, but the field of its name in the " ++
                "form Note is a ?[]const u8; a param fills the field of its name in the view's form, " ++
                "so it is a []const u8 or a ?[]const u8",
        },
        .{
            .name = "own_secret",
            .@"error" = "error: forms.Login: the type own_secret.Secret is named as uim.Secret, whose C name " ++
                "<prefix>_Secret tells a shell that a field is secret; a type of the machine is named otherwise",
        },
        .{
            .name = "word_one_c_name",
            .@"error" = "error: the type word_one_c_name.Shape and the tag of word_one_c_name.Shape " ++
                "both make the C name <prefix>_Shape_tag",
        },
        .{
            .name = "field_word_one_c_name",
            .@"error" = "error: the form Note and the hint of a field of the form Note " ++
                "both make the C name <prefix>_Note_hint",
        },
        .{
            .name = "shown_as_one_c_name",
            .@"error" = "error: the view as_Model and the view model type shown_as_one_c_name.Model " ++
                "both make the C name <prefix>_shown_as_Model",
        },
        .{
            .name = "way_sets_unknown_param",
            .@"error" = "error: routes.Export.Route.otherwise: no view and no operation declares " ++
                "the param \"format\"",
        },
        .{
            .name = "reads_without_subject",
            .@"error" = "error: operations.Op.Look: it reads its subject, but has none: " ++
                "set \"subject\", or leave out \"reads\"",
        },
        .{
            .name = "reason_given_in_no_view",
            .@"error" = "error: conditions.on: it gives the reason gone for no value of what it reads, " ++
                "in any view where an action's `when` names it and can hold",
        },
        .{
            .name = "app_core_without_why_not",
            .@"error" = "error: app_core_without_why_not.Core has no `whyNot` hook for the reasons of on",
        },
        .{
            .name = "reason_without_words",
            .@"error" = "reason_without_words.zig:44:16: error: switch must handle all possibilities",
        },
        .{
            .name = "reason_one_c_name",
            .@"error" = "error: the reason a_b.c and the reason a.b_c both make the C name <prefix>_REASON_a_b_c",
        },
        .{
            .name = "projection_not_declared",
            .@"error" = "error: conditions.movable: it reads the projection \"movable\", " ++
                "which the machine doesn't declare",
        },
        .{
            .name = "projection_of_many_values",
            .@"error" = "error: projections.infoOf: its answer, a ?projection_of_many_values.ItemInfo, " ++
                "has too many values to try; a projection answers a bool, an exhaustive enum or an optional of one",
        },
        .{
            .name = "projection_of_no_param",
            .@"error" = "error: projections.movable: it takes the state open, but a projection takes a param, " ++
                "`.param(.name)`; one that takes nothing is the live state",
        },
        .{
            .name = "projection_in_task",
            .@"error" = "error: tasks.Sync: the condition \"movable\" reads the projection movable, " ++
                "which a task doesn't have",
        },
        .{
            .name = "app_core_without_project",
            .@"error" = "error: app_core_without_project.Core has no `project` hook for the machine's projections",
        },
        .{
            .name = "world_without_fail",
            .@"error" = "error: world_without_fail.World has no `fail` hook, which makes the data of " ++
                "Save.Failed, an error of error_data an executor fails with",
        },
        .{
            .name = "maker_not_const",
            .@"error" = "error: exploreScheduled takes its maker as a *const, which each seed's thread makes its " ++
                "cores of, not a *maker_not_const.Make",
        },
        .{
            .name = "never_not_a_point",
            .@"error" = "error: never_not_a_point.Make.never: .{ .case = .{ .route = .Go, .case = 0 } } " ++
                "is not a point of the machine",
        },
        .{
            .name = "never_ruled_out",
            .@"error" = "error: never_ruled_out.Make.never: .{ .reason = .{ .view = .On, .reason = .{ .canGo = " ++
                ".locked } } } is not a point of the machine: the relation onUnlocked, with the requires of On " ++
                "rules it out",
        },
        .{
            .name = "never_named_twice",
            .@"error" = "error: never_named_twice.Make.never: .changed is named twice",
        },
        .{
            .name = "app_action_to_view",
            .@"error" = "error: app.actions.home: it goes on to the view Home where it runs in no window: " ++
                "from the start, an app action or an app task",
        },
        .{
            .name = "reopen_with_in_no_window",
            .@"error" = "error: operations.Op.Make: it goes on to .reopenWith where it runs in no window: " ++
                "from the start, an app action or an app task",
        },
        .{
            .name = "reopen_with_not_a_then",
            .@"error" = "error: views.Home.actions.go: a .reopenWith is the then of an operation alone: " ++
                "it reopens the window with what the call that ended found",
        },
        .{
            .name = "reopen_with_of_concurrent",
            .@"error" = "error: operations.Op.Make: a .reopenWith follows a blocking operation alone: " ++
                "a concurrent one follows its then when its call is made, before the call found anything",
        },
        .{
            .name = "open_with_not_a_then",
            .@"error" = "error: views.Home.actions.go: a .openWith is the then of an operation alone: " ++
                "it opens a window with what the call that ended found",
        },
        .{
            .name = "open_with_of_concurrent",
            .@"error" = "error: operations.Op.Make: a .openWith follows a blocking operation alone: " ++
                "a concurrent one follows its then when its call is made, before the call found anything",
        },
        .{
            .name = "reopen_with_two_kinds",
            .@"error" = "error: views.Home.actions.sheet: a .reopenWith of Sheet where another then of Op.Make " ++
                "reopens Doc: the params of a call reopen one kind",
        },
        .{
            .name = "app_core_without_reopens",
            .@"error" = "app_core_without_reopens.Core has no `reopens` hook for the params of Doc " ++
                "a call of Op.Make reopens its window with",
        },
        .{
            .name = "given_proves_nothing",
            .@"error" = "error: views.Home.actions.delete: reaches Confirm without its required params: id",
        },
        .{
            .name = "given_not_tried",
            .@"error" = "error: views.Home.actions.delete: reaches Confirm without its required params: id",
        },
        .{
            .name = "given_unknown_param",
            .@"error" = "error: views.Home.actions.go.given.nope: no view, operation or payload declares the " ++
                "param; what an action is given fills the params of its context",
        },
        .{
            .name = "given_of_another_type",
            .@"error" = "error: views.Home.actions.open.given.id: it is a u32, but the param of its name is a " ++
                "[]const u8; a param has one type up to ?",
        },
        .{
            .name = "given_beside_payload",
            .@"error" = "error: views.Home.actions.open.given.id: the payload has a field of its name too; " ++
                "a send has one value of a name",
        },
        .{
            .name = "given_null_without_reason",
            .@"error" = "error: views.Home.actions.delete: the condition \"idle\" names its reasons, but its " ++
                "function takes the param id as a []const u8, which is not called while the param is null here: " ++
                "it takes a ?[]const u8",
        },
        .{
            .name = "app_core_without_given",
            .@"error" = "app_core_without_given.Core has no `given` hook for what the machine's actions are given",
        },
        .{
            .name = "app_core_without_app_error_model",
            .@"error" = "error: app_core_without_app_error_model.Core has no `appErrorModel` hook for the " ++
                "machine's app_error_model",
        },
        .{
            .name = "app_error_model_never_built",
            .@"error" = "error: app_error_model: no operation's error stays the app's",
        },
        .{ .name = "payload_not_a_struct", .@"error" = "error: views.Home.actions.pick: a payload is a struct" },
        .{
            .name = "param_of_two_types",
            .@"error" = "error: views.Home.actions.count.payload.title: it is a u32, but a []const u8 in " ++
                "views.Edit.params.title; a param or payload field has one type in the whole machine",
        },
        .{
            .name = "params_not_a_struct",
            .@"error" = "error: operations.Op.Run: params_not_a_struct.Which must be a struct",
        },
    }) |case| {
        const refused = b.addTest(.{
            .name = case.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/refused/{s}.zig", .{case.name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "uim", .module = uim }},
            }),
        });
        refused.expect_errors = .{ .contains = case.@"error" };
        test_step.dependOn(&refused.step);
    }

    // The library's layers, read from its source, which is copied beside the test. The test
    // reads the copy's folder too, by the path `sources` gives it.
    const layers_dir = b.addWriteFiles();
    _ = layers_dir.addCopyDirectory(b.path("src"), "src", .{ .include_extensions = &.{".zig"} });
    const layers_paths = b.addOptions();
    layers_paths.addOptionPathDirectory("sources", layers_dir.getDirectory());
    const layers_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = layers_dir.addCopyFile(b.path("test/layers_test.zig"), "layers_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "layers_paths", .module = layers_paths.createModule() },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(layers_tests).step);

    // A machine whose types cross the C ABI, and the header of its ABI as a
    // C compiler reads it. The test calls the core through that header.
    const typed_h = headerOf(b, b.path("src"), "typed.h", b.path("test/typed_machine.zig"), &.{}, "t");
    const typed_header = b.addTranslateC(.{
        .root_source_file = typed_h,
        .target = target,
        .optimize = optimize,
    });
    const typed_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/typed_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "typed_h", .module = typed_header.createModule() },
                // The header as text, for its comments.
                .{ .name = "typed_h_text", .module = b.createModule(.{ .root_source_file = typed_h }) },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(typed_tests).step);

    // A machine of two kinds of windows, and its header as a C compiler reads it. The test drives a
    // session of several windows through that header.
    const windowed_h = headerOf(b, b.path("src"), "windowed.h", b.path("test/windows_machine.zig"), &.{}, "w");
    const windowed_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/windows_abi_test.zig"),
            .target = target,
            .optimize = optimize,
            .sanitize_thread = sanitize_thread,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "windowed_h", .module = b.addTranslateC(.{
                    .root_source_file = windowed_h,
                    .target = target,
                    .optimize = optimize,
                }).createModule() },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(windowed_tests).step);

    // A machine that imports a module of the build's options, and its header: the module, of no
    // target, is compiled for the host in the generator and for the target in the test.
    const machine_options = b.addOptions();
    machine_options.addOption([]const u8, "version", "1.2.3");
    const machine_options_module = machine_options.createModule();
    const options_imports: []const std.Build.Module.Import = &.{
        .{ .name = "machine_options", .module = machine_options_module },
    };
    const options_machine_file = b.path("test/options_machine.zig");
    const options_h = headerOf(b, b.path("src"), "options.h", options_machine_file, options_imports, "o");
    const options_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/options_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "options_h", .module = b.addTranslateC(.{
                    .root_source_file = options_h,
                    .target = target,
                    .optimize = optimize,
                }).createModule() },
                .{ .name = "options_machine", .module = b.createModule(.{
                    .root_source_file = options_machine_file,
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "uim", .module = uim },
                        .{ .name = "machine_options", .module = machine_options_module },
                    },
                }) },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(options_tests).step);

    // A machine whose header holds what the typed machine's doesn't: its shells compile it alone.
    const shapes_h = headerOf(b, b.path("src"), "shapes.h", b.path("test/header_machine.zig"), &.{}, "s");

    // A shell in C and one in C++ on each of those headers, with every warning an error.
    const shells = b.addObject(.{
        .name = "header_shells",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    shells.root_module.addIncludePath(typed_h.dirname());
    shells.root_module.addIncludePath(windowed_h.dirname());
    shells.root_module.addIncludePath(shapes_h.dirname());
    const warnings = [_][]const u8{ "-Wall", "-Wextra", "-Wpedantic", "-Werror" };
    const c_flags = warnings ++ .{"-std=c99"};
    const cpp_flags = warnings ++ .{"-std=c++17"};
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/shell.c"), .flags = &c_flags });
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/shell.cpp"), .flags = &cpp_flags });
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/windows.c"), .flags = &c_flags });
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/windows.cpp"), .flags = &cpp_flags });
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/shapes.c"), .flags = &c_flags });
    shells.root_module.addCSourceFile(.{ .file = b.path("test/header/shapes.cpp"), .flags = &cpp_flags });
    test_step.dependOn(&shells.step);

    // The shelf of docs/getting-started.md over its C ABI: the header of its machine, its core as
    // a library and a shell in C on both, which the test runs on a transcript in a folder of its
    // own. `zig build shelf-c` runs that shell in a terminal, on the folder it runs in. Under the
    // thread sanitizer the shell is built with it too, which links its runtime: the core's
    // threads run under it behind the C ABI as they do in the tests.
    if (target.result.os.tag != .windows) {
        const shelf_h = headerOf(b, b.path("src"), "shelf.h", b.path("examples/shelf/machine.zig"), &.{}, "shelf");
        const shelf_core = b.addLibrary(.{
            .name = "shelf_core",
            .linkage = .static,
            .root_module = b.createModule(.{
                .root_source_file = b.path("examples/shelf/abi.zig"),
                .target = target,
                .optimize = optimize,
                .sanitize_thread = sanitize_thread,
                .imports = &.{.{ .name = "uim", .module = uim }},
            }),
        });
        const shelf_c = b.addExecutable(.{
            .name = "shelf_c",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .sanitize_thread = sanitize_thread,
            }),
        });
        shelf_c.root_module.addCSourceFile(.{ .file = b.path("examples/shelf/shell.c"), .flags = &c_flags });
        shelf_c.root_module.addIncludePath(shelf_h.dirname());
        shelf_c.root_module.linkLibrary(shelf_core);
        const transcript = b.addRunArtifact(shelf_c);
        transcript.setName("run the shelf's shell in C on a transcript");
        _ = transcript.addOutputDirectoryArg("shelf");
        transcript.addArg("echo");
        transcript.setStdIn(.{ .lazy_path = b.path("examples/shelf/transcript.in") });
        transcript.expectStdOutEqual(@embedFile("examples/shelf/transcript.out"));
        shelf_step.dependOn(&transcript.step);
        const interactive = b.addRunArtifact(shelf_c);
        interactive.addArg(".");
        interactive.stdio = .inherit;
        b.step("shelf-c", "Run the shell in C of docs/getting-started.md in a terminal").dependOn(&interactive.step);
    }

    // What a shown event costs to build, with a long list in the main view's model, alone and
    // under a menu. It runs only when asked for, in the mode `-Doptimize` names.
    const bench = b.addExecutable(.{
        .name = "shown_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/shown_bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "uim", .module = uim }},
        }),
    });
    const bench_step = b.step("bench", "Measure what a shown event costs with a long list");
    bench_step.dependOn(&b.addRunArtifact(bench).step);
}

/// For the build script of a project that depends on this package: the C
/// header, called `name`, of the ABI that `uim.abi.exportAll` exports under
/// `prefix` for the machine in `machine_file`. That file declares `M`, the
/// compiled machine, and imports `uim`, files beside it and the modules
/// `imports` names. Those are compiled for the host, where the generator runs:
/// a module of no target, as one of `b.addOptions()` is, is the same module the
/// project's own machine imports. The header is written again whenever the
/// machine or one of them changes.
///
///     const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
///     const options = b.addOptions();
///     options.addOption([]const u8, "version", "1.0.0");
///     const imports: []const std.Build.Module.Import = &.{.{ .name = "options", .module = options.createModule() }};
///     const header = @import("uim").addMachineHeader(b, uim_dep, "app.h", b.path("src/machine.zig"), imports, "app");
///     b.getInstallStep().dependOn(&b.addInstallHeaderFile(header, "app.h").step);
pub fn addMachineHeader(
    b: *std.Build,
    uim_dep: *std.Build.Dependency,
    name: []const u8,
    machine_file: std.Build.LazyPath,
    imports: []const std.Build.Module.Import,
    prefix: []const u8,
) std.Build.LazyPath {
    return headerOf(b, uim_dep.path("src"), name, machine_file, imports, prefix);
}

/// Builds `uim-gen` for the machine in `machine_file`, which imports `uim` and
/// `imports`, and runs it. It runs at build time, so it is built for the host.
fn headerOf(
    b: *std.Build,
    src: std.Build.LazyPath,
    name: []const u8,
    machine_file: std.Build.LazyPath,
    imports: []const std.Build.Module.Import,
    prefix: []const u8,
) std.Build.LazyPath {
    const uim = b.createModule(.{ .root_source_file = src.path(b, "root.zig"), .target = b.graph.host });
    const uim_import: []const std.Build.Module.Import = &.{.{ .name = "uim", .module = uim }};
    const machine = b.createModule(.{
        .root_source_file = machine_file,
        .target = b.graph.host,
        .imports = std.mem.concat(b.allocator, std.Build.Module.Import, &.{ uim_import, imports }) catch @panic("OOM"),
    });
    const gen = b.addExecutable(.{
        .name = "uim-gen",
        .root_module = b.createModule(.{
            .root_source_file = src.path(b, "gen_main.zig"),
            .target = b.graph.host,
            .imports = &.{
                .{ .name = "uim", .module = uim },
                .{ .name = "machine", .module = machine },
            },
        }),
    });
    const run = b.addRunArtifact(gen);
    run.addArg(b.fmt("--prefix={s}", .{prefix}));
    // The doc comments, from the folder of the machine's root and from the library's own: the
    // files read are dependencies, so a change of a comment alone writes the header again.
    run.addDirectoryArg2(machine_file.dirname(), .{ .prefix = "--source=", .make_absolute = true });
    run.addDirectoryArg2(src, .{ .prefix = "--source=", .make_absolute = true });
    _ = run.addDepFileOutputArg2("uim-gen.d", .{ .prefix = "--deps=" });
    return run.addOutputFileArg(name);
}
