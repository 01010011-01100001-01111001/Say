const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const say_mod = b.addModule("say", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "say",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "say", .module = say_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the SAY compiler");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = say_mod,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);

    const integration_mod = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "say", .module = say_mod },
        },
    });
    const integration_tests = b.addTest(.{
        .root_module = integration_mod,
    });
    const run_integration_tests = b.addRunArtifact(integration_tests);

    // Piped stdin/stdout golden transcripts through the real `say serve`
    // binary (Milestone 7, wire slice W3). The runner receives the built
    // executable path as argv[1].
    const transcript_exe = b.addExecutable(.{
        .name = "say-serve-transcripts",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/serve_transcripts.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const wire_transcripts_cmd = b.addRunArtifact(transcript_exe);
    wire_transcripts_cmd.addArtifactArg2(exe, .{ .make_absolute = true });
    wire_transcripts_cmd.setCwd(b.path("."));
    const wire_transcripts_step = b.step("wire-transcripts", "Run piped golden transcripts through the real say serve binary");
    wire_transcripts_step.dependOn(&wire_transcripts_cmd.step);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_unit_tests.step);
    test_step.dependOn(&run_integration_tests.step);
    test_step.dependOn(&wire_transcripts_cmd.step);

    // M8 conformance gate: the full source/Agent IR/optimizer/ICIR/wire
    // test corpus plus piped transcripts through the real `say serve`.
    const conformance_step = b.step("conformance", "Run the full conformance suite");
    conformance_step.dependOn(&run_unit_tests.step);
    conformance_step.dependOn(&run_integration_tests.step);
    conformance_step.dependOn(&wire_transcripts_cmd.step);

    // Mutation fuzz runner (issue #20 workaround for the broken Zig
    // 0.17.1 builtin fuzzer): seeded random mutations of valid SAY
    // sources and Agent IR documents through the full pipeline.
    // Usage: zig build fuzz -- <iterations> <seed>
    const fuzz_exe = b.addExecutable(.{
        .name = "say-fuzz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fuzz_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "say", .module = say_mod },
            },
        }),
    });
    const fuzz_step = b.step("fuzz", "Run the mutation fuzz runner");
    const fuzz_cmd = b.addRunArtifact(fuzz_exe);
    fuzz_cmd.addPassthruArgs();
    fuzz_step.dependOn(&fuzz_cmd.step);

    // Interpreter-vs-native differential harness (Milestone 5):
    // zig build native-diff [-- --optimize <mode>] [--smoke]
    const diff_exe = b.addExecutable(.{
        .name = "say-native-diff",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/native_diff.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "say", .module = say_mod },
            },
        }),
    });
    const diff_step = b.step("native-diff", "Run the interpreter-vs-native differential corpus");
    const diff_cmd = b.addRunArtifact(diff_exe);
    diff_cmd.addPassthruArgs();
    diff_step.dependOn(&diff_cmd.step);

    // Benchmark harness (G5 protocol, workloads W1-W5):
    // zig build bench -Doptimize=ReleaseSafe -- [--workload <id>] [--reps <n>] [--native-mode <mode>]
    const bench_exe = b.addExecutable(.{
        .name = "say-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bench_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "say", .module = say_mod },
            },
        }),
    });
    const bench_step = b.step("bench", "Run the G5 benchmark harness");
    const bench_cmd = b.addRunArtifact(bench_exe);
    bench_cmd.addPassthruArgs();
    bench_step.dependOn(&bench_cmd.step);
}
