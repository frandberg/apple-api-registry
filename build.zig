const std = @import("std");

/// Use from another project:
///
///     const registry = b.dependency("apple_api_registry", .{});
///     const extract = b.addRunArtifact(registry.artifact("apple-api"));
///     extract.addArgs(&.{ "extract", "--semantics" });
///     extract.addDirectoryArg(registry.path("semantics"));
///     extract.addArg("--output");
///     const facts = extract.addOutputFileArg("facts.json");
///     extract.addArgs(&.{ "Foundation", "AppKit" });
///     // and read it with the "facts" module: registry.module("facts"),
///     // and the semantics with registry.module("semantics")
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The facts model and its JSON form, for tools that consume facts.
    const facts = b.addModule("facts", .{
        .root_source_file = b.path("src/facts/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The semantics model, its loader and the canonical writer, for tools
    // that consume semantics.
    const semantics = b.addModule("semantics", .{
        .root_source_file = b.path("src/semantics/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The extractor (loads libclang at run time) and validator.
    const exe = b.addExecutable(.{
        .name = "apple-api",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "facts", .module = facts },
                .{ .name = "semantics", .module = semantics },
            },
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run apple-api").dependOn(&run.step);

    const test_step = b.step("test", "Run the tests");
    for ([_]*std.Build.Module{ facts, semantics, exe.root_module }) |m| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
    }

    // The fixture's facts must match the committed ones, and two extractions
    // must be identical.
    const compare = b.addExecutable(.{
        .name = "compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/compare.zig"),
            .target = b.graph.host,
        }),
    });
    const expected = b.path("test/expected/Fixture.facts.json");
    var outputs: [2]std.Build.LazyPath = undefined;
    for (&outputs, 0..) |*o, i| {
        const run_extract = extractFixture(b, exe);
        // Distinct arguments, so the two runs aren't cached as one.
        run_extract.addArgs(&.{ "--clang-arg", if (i == 0) "-DFX_RUN_A" else "-DFX_RUN_B", "--output" });
        o.* = run_extract.addOutputFileArg("Fixture.facts.json");
        run_extract.addArg("Fixture");
    }
    for (outputs) |o| {
        const check = b.addRunArtifact(compare);
        check.addFileArg(expected);
        check.addFileArg(o);
        test_step.dependOn(&check.step);
    }

    // The semantics in this repository are formatted, and so are the tests'.
    const fmt_check = b.addRunArtifact(exe);
    fmt_check.addArgs(&.{ "fmt", "--check" });
    fmt_check.addDirectoryArg(b.path("semantics"));
    fmt_check.addDirectoryArg(b.path("test/semantics/good"));
    addJsonInputs(b, fmt_check, "semantics");
    addJsonInputs(b, fmt_check, "test/semantics/good");
    test_step.dependOn(&fmt_check.step);

    // Semantics for the fixture: the good ones validate (extracting the
    // fixture), each bad one fails with its code.
    const good = b.addRunArtifact(exe);
    good.addArgs(&.{ "validate", "--framework-dir" });
    good.addDirectoryArg(b.path("test/fixtures"));
    good.addArg("--semantics");
    good.addDirectoryArg(b.path("test/semantics/good"));
    addFixtureInputs(b, good);
    addJsonInputs(b, good, "test/semantics/good");
    good.expectExitCode(0);
    test_step.dependOn(&good.step);
    for (bad_semantics) |case| {
        const bad = b.addRunArtifact(exe);
        bad.setName(b.fmt("validate bad/{s}", .{case[0]}));
        bad.addArgs(&.{ "validate", "--facts" });
        bad.addFileArg(expected);
        bad.addArg("--framework-dir");
        bad.addDirectoryArg(b.path("test/fixtures"));
        bad.addArg("--semantics");
        bad.addDirectoryArg(b.path(b.fmt("test/semantics/bad/{s}", .{case[0]})));
        addJsonInputs(b, bad, b.fmt("test/semantics/bad/{s}", .{case[0]}));
        addFixtureInputs(b, bad);
        bad.addCheck(.{ .expect_stderr_match = b.fmt(": {s}: ", .{case[1]}) });
        bad.expectExitCode(1);
        test_step.dependOn(&bad.step);
    }

    const update = b.addUpdateSourceFiles();
    update.addCopyFileToSource(outputs[0], "test/expected/Fixture.facts.json");
    b.step("update-fixtures", "Regenerate test/expected from the fixtures").dependOn(&update.step);
}

/// test/semantics/bad/<case> and the code `apple-api validate` must report.
const bad_semantics = [_][2][]const u8{
    .{ "json", "json" },
    .{ "framework_name", "framework_name" },
    .{ "unsupported_kind", "unsupported_kind" },
    .{ "missing_field", "missing_field" },
    .{ "extra_field", "extra_field" },
    .{ "missing_evidence", "missing_evidence" },
    .{ "bad_value", "bad_value" },
    .{ "duplicate", "duplicate" },
    .{ "conflict", "conflict" },
    .{ "unknown_header", "unknown_header" },
    .{ "unknown_type", "unknown_type" },
    .{ "unknown_symbol", "unknown_symbol" },
    .{ "unknown_constant", "unknown_constant" },
    .{ "unknown_values_from", "unknown_values_from" },
    .{ "wrong_owner", "wrong_owner" },
    .{ "not_needed_plain_enum", "not_needed" },
    .{ "not_needed_header_owner", "not_needed" },
    .{ "not_needed_umbrella", "not_needed" },
    .{ "bits_range", "bits_range" },
    .{ "overlap", "overlap" },
    .{ "value_outside_field", "value_outside_field" },
    .{ "no_match", "no_match" },
    .{ "unknown_target", "unknown_target" },
    .{ "unknown_param", "unknown_param" },
    .{ "not_pointer", "not_pointer" },
    .{ "not_integer", "not_integer" },
    .{ "void_elements", "void_elements" },
    .{ "const_capacity", "const_capacity" },
    .{ "duplicate_slice", "duplicate" },
    .{ "wrong_owner_slice", "wrong_owner" },
    .{ "bad_method_key", "bad_value" },
    .{ "range_location", "not_integer" },
    .{ "not_needed_flags_enum", "not_needed" },
    .{ "not_needed_flags_bits", "not_needed" },
    .{ "conflict_flags", "conflict" },
};

/// `apple-api extract` on test/fixtures; the caller adds `--output FILE Fixture`.
fn extractFixture(b: *std.Build, exe: *std.Build.Step.Compile) *std.Build.Step.Run {
    const run = b.addRunArtifact(exe);
    run.addArgs(&.{ "extract", "--framework-dir" });
    run.addDirectoryArg(b.path("test/fixtures"));
    addFixtureInputs(b, run);
    return run;
}

/// A directory argument doesn't make the step depend on the files in it.
fn addFixtureInputs(b: *std.Build, run: *std.Build.Step.Run) void {
    for (fixture_headers) |h| run.addFileInput(b.path(h));
}

/// Adds every `*.json` in `dir` (relative to the build root) as an input.
fn addJsonInputs(b: *std.Build, run: *std.Build.Step.Run, dir: []const u8) void {
    const io = b.graph.io;
    var d = b.root.openDir(io, dir, .{ .iterate = true }) catch |err|
        std.debug.panic("unable to open {s}: {t}", .{ dir, err });
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to read {s}: {t}", .{ dir, err })) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        run.addFileInput(b.path(b.fmt("{s}/{s}", .{ dir, entry.name })));
    }
}

const fixture_headers = [_][]const u8{
    "test/fixtures/Fixture.framework/Headers/Fixture.h",
    "test/fixtures/FixtureBase.framework/Headers/FixtureBase.h",
};
