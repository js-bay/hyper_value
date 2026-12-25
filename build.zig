const std = @import("std");
const manifest = @import("build.zig.zon");

const BuildEncoding = enum {
    nan_box64,
    tagged_union,
};

const example_files = [_][]const u8{
    "examples/schema_basic.zig",
    "examples/lua_runtime.zig",
    "examples/preferred_encoding.zig",
    "examples/tagged_union_fallback.zig",
    "examples/word_sentinel.zig",
};

const doc_build_steps = [_][]const u8{
    "zig build test-fmt\tCheck formatting of Zig sources, examples, tools, and manifests",
    "zig build check-docs\tVerify README.md matches template, examples, and API reflection",
    "zig build docs\tRegenerate README.md from docs/README.template.md, src/root.zig, and examples/*.zig",
    "zig build test --summary all\tRun target tests (both encodings), examples, and host docgen tests",
    "zig build test-target -Dencoding=nan_box64 --summary all\tRun target suite filtered to nan_box64",
    "zig build test-target -Dencoding=tagged_union --summary all\tRun target suite filtered to tagged_union",
    "zig build test -Doptimize=ReleaseSafe --summary all\tRun test suite under ReleaseSafe optimization",
    "zig build fuzz --fuzz=100K --summary all\tRun coverage-guided fuzz tests",
    "zig build bench\tRun hyper_value microbenchmark",
    "zig build check-tests\tCompile test binaries, benchmarks, and examples for the selected -Dtarget",
    "zig build check-core\tCompile and link freestanding check_core (e.g. wasm32-freestanding)",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const enc_opt = b.option(BuildEncoding, "encoding", "Filter test suite to a specific Value encoding (default tests both)");

    const hyper_value = b.addModule("hyper_value", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_opts = b.addOptions();
    test_opts.addOption(?[]const u8, "encoding", if (enc_opt) |e| @tagName(e) else null);
    const test_options_mod = test_opts.createModule();

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "hyper_value", .module = hyper_value },
                .{ .name = "test_options", .module = test_options_mod },
            },
        }),
    });
    const run_tests = b.addRunArtifact(tests);

    const fuzz_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fuzz_tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "hyper_value", .module = hyper_value },
                .{ .name = "test_options", .module = test_options_mod },
            },
        }),
        .filters = &.{"fuzz "},
        // Zig's self-hosted x86_64 Debug backend emits zero sanitizer-coverage PCs (pcs_len == 0) under --fuzz.
        .use_llvm = true,
    });
    const run_fuzz = b.addRunArtifact(fuzz_tests);
    b.step("fuzz", "Run fuzz tests (pass --fuzz=N for coverage-guided fuzzing)").dependOn(&run_fuzz.step);

    const bench_hyper_value = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });
    const bench_exe = b.addExecutable(.{
        .name = "hyper_value_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bench.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "hyper_value", .module = bench_hyper_value }},
        }),
    });
    const bench_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "hyper_value", .module = hyper_value }},
        }),
    });
    const run_bench = b.addRunArtifact(bench_exe);
    const run_bench_tests = b.addRunArtifact(bench_tests);
    b.step("bench", "Run hyper_value benchmarks").dependOn(&run_bench.step);

    // Core freestanding object + unhosted link check (forces full generic instantiation and verifies zero OS/libc dependencies).
    const core_mod = b.createModule(.{
        .root_source_file = b.path("src/check_core.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "hyper_value", .module = hyper_value }},
    });
    const core_obj = b.addObject(.{
        .name = "hyper_value_core",
        .root_module = core_mod,
    });
    const check_core_step = b.step("check-core", "Compile and link freestanding check_core for the selected target");
    check_core_step.dependOn(&core_obj.step);
    if (target.result.os.tag == .freestanding) {
        const core_freestanding = b.addExecutable(.{
            .name = "hyper_value_core_link",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/check_core.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "hyper_value", .module = hyper_value }},
            }),
        });
        core_freestanding.entry = .disabled;
        core_freestanding.rdynamic = true;
        check_core_step.dependOn(&core_freestanding.step);
    }

    // Cross-target compile-only verification for tests, fuzz harness, benchmarks, and example binaries.
    const check_tests_step = b.step("check-tests", "Compile test binaries, benchmarks, and examples for the selected target");
    check_tests_step.dependOn(check_core_step);
    check_tests_step.dependOn(&tests.step);
    check_tests_step.dependOn(&fuzz_tests.step);
    check_tests_step.dependOn(&bench_exe.step);
    check_tests_step.dependOn(&bench_tests.step);

    const test_target_step = b.step("test-target", "Run core, contract, and example tests for the selected -Dtarget");
    test_target_step.dependOn(&run_tests.step);
    test_target_step.dependOn(&run_bench_tests.step);
    b.step("build-tests", "Emit test binary artifact (for explicit QEMU execution)").dependOn(&b.addInstallArtifact(tests, .{}).step);

    for (example_files, 0..) |rel_path, idx| {
        const ex_mod = b.createModule(.{
            .root_source_file = b.path(rel_path),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "hyper_value", .module = hyper_value }},
        });
        const ex_exe = b.addExecutable(.{
            .name = b.fmt("hyper_value_example_{d}", .{idx}),
            .root_module = ex_mod,
        });
        const ex_test = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(rel_path),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "hyper_value", .module = hyper_value }},
            }),
        });
        const run_ex_test = b.addRunArtifact(ex_test);
        test_target_step.dependOn(&run_ex_test.step);
        check_tests_step.dependOn(&ex_exe.step);
        check_tests_step.dependOn(&ex_test.step);
    }

    // Host documentation generator & drift check.
    const doc_opts = b.addOptions();
    doc_opts.addOption([]const u8, "pkg_name", @tagName(manifest.name));
    doc_opts.addOption([]const u8, "pkg_version", manifest.version);
    doc_opts.addOption([]const u8, "min_zig_version", manifest.minimum_zig_version);
    doc_opts.addOption([]const []const u8, "build_steps", &doc_build_steps);
    const build_meta = doc_opts.createModule();

    const host_hyper_value = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    });
    const docgen_exe = b.addExecutable(.{
        .name = "hyper_value_docgen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/docgen.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
            .imports = &.{
                .{ .name = "hyper_value", .module = host_hyper_value },
                .{ .name = "build_meta", .module = build_meta },
            },
        }),
    });

    const docgen_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/docgen.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
            .imports = &.{
                .{ .name = "hyper_value", .module = host_hyper_value },
                .{ .name = "build_meta", .module = build_meta },
            },
        }),
    });
    const run_docgen_tests = b.addRunArtifact(docgen_tests);
    b.step("test-docgen", "Run host documentation generator unit tests").dependOn(&run_docgen_tests.step);

    const test_step = b.step("test", "Run target tests, example tests, and host docgen tests");
    test_step.dependOn(test_target_step);
    test_step.dependOn(&run_docgen_tests.step);

    const run_docs = b.addRunArtifact(docgen_exe);
    b.step("docs", "Regenerate README.md from docs/README.template.md, code reflection, and examples").dependOn(&run_docs.step);

    const run_check_docs = b.addRunArtifact(docgen_exe);
    run_check_docs.addArg("--check");
    b.step("check-docs", "Verify README.md is up to date with docs/README.template.md, code reflection, and examples").dependOn(&run_check_docs.step);

    const fmt_paths: []const std.Build.LazyPath = &.{
        b.path("src"),
        b.path("examples"),
        b.path("tools"),
        b.path("build.zig"),
        b.path("build.zig.zon"),
    };

    const fmt_step = b.step("fmt", "Run zig fmt on hyper_value source files");
    const fmt = b.addFmt(.{
        .paths = fmt_paths,
        .check = false,
    });
    fmt_step.dependOn(&fmt.step);

    const test_fmt_step = b.step("test-fmt", "Check formatting of hyper_value source files");
    const test_fmt = b.addFmt(.{
        .paths = fmt_paths,
        .check = true,
    });
    test_fmt_step.dependOn(&test_fmt.step);
}
