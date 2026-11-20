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
///     // and read it with the "facts" module: registry.module("facts")
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The facts model and its JSON form, for tools that consume facts.
    const facts = b.addModule("facts", .{
        .root_source_file = b.path("src/facts/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The extractor (loads libclang at run time).
    const exe = b.addExecutable(.{
        .name = "apple-api",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "facts", .module = facts }},
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run apple-api").dependOn(&run.step);

    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = facts })).step);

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

    const update = b.addUpdateSourceFiles();
    update.addCopyFileToSource(outputs[0], "test/expected/Fixture.facts.json");
    b.step("update-fixtures", "Regenerate test/expected from the fixtures").dependOn(&update.step);
}

/// `apple-api extract` on test/fixtures; the caller adds `--output FILE Fixture`.
fn extractFixture(b: *std.Build, exe: *std.Build.Step.Compile) *std.Build.Step.Run {
    const run = b.addRunArtifact(exe);
    run.addArgs(&.{ "extract", "--framework-dir" });
    run.addDirectoryArg(b.path("test/fixtures"));
    return run;
}
