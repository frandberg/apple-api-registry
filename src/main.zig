//! apple-api: extracts the facts about Apple's SDK APIs from the headers, and
//! checks the semantics against them.
//!
//!   apple-api extract [options] --output FILE Framework...
//!   apple-api validate [options] [--facts FILE] --semantics DIR...
//!   apple-api fmt [--check] PATH...
//!   apple-api review slices|options [options] [--facts FILE] [--unreviewed] Framework...
//!   apple-api sweep [options] [--target TRIPLE]... [--jobs N] [--repeat] [--exclusions FILE] --output DIR [Framework...]
//!   apple-api list-frameworks [--sdk PATH] [--semantics DIR]...
//!
//! Options:
//!   --sdk PATH            SDK root (default: `xcrun --sdk macosx --show-sdk-path`)
//!   --libclang PATH       libclang.dylib (default: next to `xcrun --find clang`)
//!   --target TRIPLE       clang target (default: arm64-apple-macos14.0; sweep:
//!                         arm64 and x86_64; repeatable for sweep)
//!   --semantics DIR       semantics directory (repeatable); `extract` uses its
//!                         `umbrella` entries to choose the headers to import
//!   --header H            also import <H> (repeatable)
//!   --framework-dir DIR   look for frameworks in DIR too (clang -F; repeatable)
//!   --clang-arg ARG       extra clang argument (repeatable)
//!   --module-cache DIR    clang module cache (default: clang's own)
//!   --no-api-notes        don't apply the SDK's API notes
//!   --output FILE         where to write the facts (JSON)
//!   --facts FILE          validate against these facts instead of extracting
//!                         every framework that has semantics
//!   --check               fmt: report files that aren't formatted, change nothing
//!   --unreviewed          review: leave out candidates that have an entry
//!   --jobs N              sweep: extractions to run at once (default: CPU count)
//!   --repeat              sweep: extract everything twice and compare
//!   --exclusions FILE     sweep: frameworks known not to parse, and why
//!   --output DIR          sweep: where to write summary.tsv

const std = @import("std");
const facts_mod = @import("facts");
const Semantics = @import("semantics").Semantics;
const extract = @import("extract/extract.zig");
const validate = @import("validate/validate.zig");
const sweep = @import("sweep/sweep.zig");
const slices = @import("review/slices.zig");
const options = @import("review/options.zig");

fn usage() noreturn {
    std.debug.print(
        \\usage: apple-api extract [--sdk PATH] [--libclang PATH] [--target TRIPLE] [--semantics DIR]...
        \\                         [--header H]... [--framework-dir DIR]... [--clang-arg ARG]...
        \\                         [--module-cache DIR] [--no-api-notes] --output FILE Framework...
        \\       apple-api validate [extract options] [--facts FILE] --semantics DIR...
        \\       apple-api fmt [--check] PATH...
        \\       apple-api review slices|options [extract options] [--facts FILE] [--unreviewed] Framework...
        \\       apple-api sweep [extract options] [--target TRIPLE]... [--jobs N] [--repeat]
        \\                       [--exclusions FILE] --output DIR [Framework...]
        \\       apple-api list-frameworks [--sdk PATH] [--semantics DIR]...
        \\
    , .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 2) usage();
    const command = args[1];

    var opts: extract.Options = .{ .frameworks = &.{}, .semantics = undefined };
    var output: ?[]const u8 = null;
    var facts_path: ?[]const u8 = null;
    var check = false;
    var repeat = false;
    var unreviewed = false;
    var jobs: ?usize = null;
    var exclusions_path: ?[]const u8 = null;
    var targets: std.ArrayList([]const u8) = .empty;
    // The options `sweep` passes on to each `extract`.
    var pass: std.ArrayList([]const u8) = .empty;
    var semantics: std.ArrayList([]const u8) = .empty;
    var headers: std.ArrayList([]const u8) = .empty;
    var framework_dirs: std.ArrayList([]const u8) = .empty;
    var extra: std.ArrayList([]const u8) = .empty;
    var positional: std.ArrayList([]const u8) = .empty;

    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const takes_value = for ([_][]const u8{ "--sdk", "--libclang", "--target", "--semantics", "--header", "--framework-dir", "--clang-arg", "--module-cache", "--output", "--facts", "--jobs", "--exclusions" }) |o| {
            if (std.mem.eql(u8, a, o)) break true;
        } else false;
        if (takes_value) {
            i += 1;
            if (i >= args.len) usage();
            const v = args[i];
            for ([_][]const u8{ "--sdk", "--libclang", "--semantics", "--header", "--framework-dir", "--clang-arg", "--module-cache" }) |o| {
                if (std.mem.eql(u8, a, o)) try pass.appendSlice(gpa, &.{ a, v });
            }
            if (std.mem.eql(u8, a, "--sdk")) opts.sdk = v;
            if (std.mem.eql(u8, a, "--libclang")) opts.libclang = v;
            if (std.mem.eql(u8, a, "--target")) {
                opts.target = v;
                try targets.append(gpa, v);
            }
            if (std.mem.eql(u8, a, "--jobs")) jobs = std.fmt.parseInt(usize, v, 10) catch usage();
            if (std.mem.eql(u8, a, "--exclusions")) exclusions_path = v;
            if (std.mem.eql(u8, a, "--semantics")) try semantics.append(gpa, v);
            if (std.mem.eql(u8, a, "--header")) try headers.append(gpa, v);
            if (std.mem.eql(u8, a, "--framework-dir")) {
                try framework_dirs.append(gpa, v);
                try extra.append(gpa, try std.fmt.allocPrint(gpa, "-F{s}", .{v}));
            }
            if (std.mem.eql(u8, a, "--clang-arg")) try extra.append(gpa, v);
            if (std.mem.eql(u8, a, "--module-cache")) opts.module_cache = v;
            if (std.mem.eql(u8, a, "--output")) output = v;
            if (std.mem.eql(u8, a, "--facts")) facts_path = v;
        } else if (std.mem.eql(u8, a, "--no-api-notes")) {
            opts.api_notes = false;
            try pass.append(gpa, a);
        } else if (std.mem.eql(u8, a, "--repeat")) {
            repeat = true;
        } else if (std.mem.eql(u8, a, "--unreviewed")) {
            unreviewed = true;
        } else if (std.mem.eql(u8, a, "--check")) {
            check = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            usage();
        } else {
            try positional.append(gpa, a);
        }
    }

    if (std.mem.eql(u8, command, "fmt")) {
        if (positional.items.len == 0) usage();
        return fmt(gpa, io, positional.items, check);
    }

    // The extractor only uses `umbrella` entries, but reads all kinds.
    const sem = try Semantics.loadStrict(gpa, io, semantics.items, std.enums.values(Semantics.Kind));
    opts.semantics = &sem;
    opts.headers = headers.items;
    opts.extra = extra.items;

    if (std.mem.eql(u8, command, "list-frameworks")) {
        var buf: [4096]u8 = undefined;
        var w = std.Io.File.stdout().writer(io, &buf);
        for (try extract.listFrameworks(gpa, io, opts.sdk, &sem)) |f| try w.interface.print("{s}\n", .{f});
        try w.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "sweep")) {
        var exclusions: []const sweep.Exclusion = &.{};
        if (exclusions_path) |path| {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
            const file = try std.json.parseFromSliceLeaky(sweep.ExclusionsFile, gpa, bytes, .{ .allocate = .alloc_always });
            if (file.format != 1) return error.UnsupportedFormat;
            exclusions = file.exclusions;
        }
        const ok = try sweep.sweep(gpa, io, .{
            .exe = try std.process.executablePathAlloc(io, gpa),
            .extract_args = pass.items,
            .frameworks = if (positional.items.len > 0) positional.items else try extract.listFrameworks(gpa, io, opts.sdk, &sem),
            .targets = if (targets.items.len > 0) targets.items else &.{ "arm64-apple-macos14.0", "x86_64-apple-macos14.0" },
            .jobs = jobs orelse (std.Thread.getCpuCount() catch 4),
            .repeat = repeat,
            .output = output orelse usage(),
            .exclusions = exclusions,
        });
        if (!ok) std.process.exit(1);
        return;
    }

    if (std.mem.eql(u8, command, "review")) {
        // review slices|options Framework...: candidates in those frameworks' headers.
        if (positional.items.len < 2) usage();
        const what = positional.items[0];
        if (!std.mem.eql(u8, what, "slices") and !std.mem.eql(u8, what, "options")) usage();
        const frameworks = positional.items[1..];
        const facts = if (facts_path) |path|
            try facts_mod.json.read(gpa, try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited))
        else blk: {
            // `System` isn't a framework: name its headers with --header.
            var fws: std.ArrayList([]const u8) = .empty;
            for (frameworks) |f| if (!std.mem.eql(u8, f, "System")) try fws.append(gpa, f);
            opts.frameworks = fws.items;
            break :blk try extract.extract(gpa, io, opts);
        };
        var buf: [64 * 1024]u8 = undefined;
        var w = std.Io.File.stdout().writer(io, &buf);
        const n = if (std.mem.eql(u8, what, "slices"))
            try slices.review(gpa, &facts, &sem, .{ .frameworks = frameworks, .unreviewed = unreviewed }, &w.interface)
        else
            try options.review(gpa, &facts, &sem, .{ .frameworks = frameworks, .unreviewed = unreviewed }, &w.interface);
        try w.interface.flush();
        std.debug.print("{d} candidates\n", .{n});
        return;
    }

    if (std.mem.eql(u8, command, "validate")) {
        if (semantics.items.len == 0 or positional.items.len > 0) usage();
        const sdk = opts.sdk orelse try extract.run(gpa, io, &.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" });
        var facts: facts_mod.Facts = undefined;
        if (facts_path) |path| {
            facts = try facts_mod.json.read(gpa, try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited));
        } else {
            const t = try validate.targets(gpa, &sem);
            opts.sdk = sdk;
            opts.frameworks = t.frameworks;
            opts.headers = try std.mem.concat(gpa, []const u8, &.{ t.headers, headers.items });
            facts = try extract.extract(gpa, io, opts);
        }
        var diags: Semantics.Diagnostics = .{ .gpa = gpa };
        validate.validate(gpa, io, &facts, &sem, .{ .sdk = sdk, .framework_dirs = framework_dirs.items }, &diags);
        if (diags.messages.items.len > 0) {
            diags.print();
            std.debug.print("{d} problems\n", .{diags.messages.items.len});
            std.process.exit(1);
        }
        var buf: [256]u8 = undefined;
        var w = std.Io.File.stdout().writer(io, &buf);
        try w.interface.print("{d} entries in {d} files: ok\n", .{ sem.entries.items.len, sem.files.items.len });
        try w.interface.flush();
        return;
    }

    if (!std.mem.eql(u8, command, "extract")) usage();
    const out_path = output orelse usage();
    if (positional.items.len == 0 and headers.items.len == 0) usage();
    opts.frameworks = positional.items;
    const facts = try extract.extract(gpa, io, opts);

    var file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(io, &buf);
    try facts_mod.json.write(gpa, &facts, &w.interface);
    try w.interface.flush();
}

/// Rewrites semantics files (or every `*.json` in a directory) in the
/// canonical form; with `check`, only reports the ones that differ.
fn fmt(gpa: std.mem.Allocator, io: std.Io, paths: []const []const u8, check: bool) !void {
    var files: std.ArrayList([]const u8) = .empty;
    for (paths) |p| {
        var dir = std.Io.Dir.cwd().openDir(io, p, .{ .iterate = true }) catch |err| switch (err) {
            error.NotDir => {
                try files.append(gpa, p);
                continue;
            },
            else => return err,
        };
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind == .directory or !std.mem.endsWith(u8, entry.name, ".json")) continue;
            try files.append(gpa, try std.fs.path.join(gpa, &.{ p, entry.name }));
        }
    }
    var diags: Semantics.Diagnostics = .{ .gpa = gpa };
    var unformatted: usize = 0;
    for (files.items) |path| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 << 20));
        const raw = Semantics.parse(gpa, path, bytes, &diags) orelse continue;
        var out: std.Io.Writer.Allocating = .init(gpa);
        try Semantics.write(raw, &out.writer);
        if (std.mem.eql(u8, out.written(), bytes)) continue;
        if (check) {
            std.debug.print("{s}: not formatted\n", .{path});
            unformatted += 1;
        } else {
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
        }
    }
    if (diags.messages.items.len > 0) diags.print();
    if (unformatted > 0 or diags.messages.items.len > 0) std.process.exit(1);
}

test {
    _ = validate;
    _ = sweep;
    _ = slices;
    _ = options;
}
