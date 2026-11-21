//! `apple-api sweep`: extracts every framework in the SDK, one at a time, for
//! each target, and reports the ones that don't extract cleanly. Each
//! extraction runs as its own process, so a libclang crash is reported
//! rather than ending the sweep.
//!
//! Frameworks that are known not to parse (C++ headers, missing X11) are
//! listed with a reason in an exclusions file; an excluded framework that
//! extracts cleanly is reported too, so the list doesn't go stale.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    /// This executable, to run `extract`.
    exe: []const u8,
    /// Arguments passed to every `extract` (`--sdk`, `--semantics`, ...).
    extract_args: []const []const u8,
    frameworks: []const []const u8,
    targets: []const []const u8,
    jobs: usize,
    /// Extract twice and compare.
    repeat: bool,
    /// Where facts are written while a job runs, and summary.tsv.
    output: []const u8,
    exclusions: []const Exclusion,
};

pub const Reason = enum {
    /// The headers are C++.
    cxx_headers,
    /// The headers need X11's, which the SDK doesn't have.
    needs_x11,
};

pub const Exclusion = struct {
    framework: []const u8,
    reason: Reason,
};

pub const ExclusionsFile = struct {
    format: u32,
    exclusions: []const Exclusion,
};

pub const Status = enum { ok, clang_errors, failed, crashed, nondeterministic };

const Job = struct {
    target: []const u8,
    framework: []const u8,
    status: Status = .failed,
    clang_errors: usize = 0,
    decls: usize = 0,
    sha256: [64]u8 = @splat('-'),
};

const Shared = struct {
    io: std.Io,
    opts: *const Options,
    jobs: []Job,
    next: std.atomic.Value(usize) = .init(0),
    done: std.atomic.Value(usize) = .init(0),
};

pub fn sweep(gpa: Allocator, io: std.Io, opts: Options) !bool {
    var jobs: std.ArrayList(Job) = .empty;
    for (opts.frameworks) |f| for (opts.targets) |t| try jobs.append(gpa, .{ .target = t, .framework = f });
    try std.Io.Dir.cwd().createDirPath(io, opts.output);

    var shared: Shared = .{ .io = io, .opts = &opts, .jobs = jobs.items };
    var group: std.Io.Group = .init;
    for (0..@max(opts.jobs, 1)) |_| {
        group.concurrent(io, worker, .{&shared}) catch group.async(io, worker, .{&shared});
    }
    try group.await(io);

    // summary.tsv, one line per framework and target.
    var out: std.Io.Writer.Allocating = .init(gpa);
    try out.writer.writeAll("framework\ttarget\tstatus\tclang_errors\tdecls\tsha256\n");
    for (jobs.items) |j| {
        try out.writer.print("{s}\t{s}\t{t}\t{d}\t{d}\t{s}\n", .{ j.framework, j.target, j.status, j.clang_errors, j.decls, &j.sha256 });
    }
    const summary = try std.fs.path.join(gpa, &.{ opts.output, "summary.tsv" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = summary, .data = out.written() });

    // Problems: frameworks that aren't clean and aren't excluded, and
    // excluded ones that are clean on every target.
    var ok = true;
    var clean: usize = 0;
    for (jobs.items) |j| {
        if (j.status == .ok) {
            clean += 1;
            continue;
        }
        if (excluded(opts.exclusions, j.framework) != null and (j.status == .clang_errors or j.status == .failed)) continue;
        ok = false;
        std.debug.print("{s} ({s}): {t}, {d} clang errors\n", .{ j.framework, j.target, j.status, j.clang_errors });
    }
    for (opts.exclusions) |e| {
        var seen = false;
        var all_clean = true;
        for (jobs.items) |j| {
            if (!std.mem.eql(u8, j.framework, e.framework)) continue;
            seen = true;
            if (j.status != .ok) all_clean = false;
        }
        if (seen and all_clean) {
            ok = false;
            std.debug.print("{s}: excluded ({t}), but extracts cleanly; remove the exclusion\n", .{ e.framework, e.reason });
        }
    }
    std.debug.print("{d} frameworks x {d} targets: {d} clean, {d} excluded; summary in {s}\n", .{
        opts.frameworks.len, opts.targets.len, clean, opts.exclusions.len, summary,
    });
    return ok;
}

fn excluded(list: []const Exclusion, framework: []const u8) ?Exclusion {
    for (list) |e| if (std.mem.eql(u8, e.framework, framework)) return e;
    return null;
}

fn worker(s: *Shared) void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    while (true) {
        const i = s.next.fetchAdd(1, .monotonic);
        if (i >= s.jobs.len) return;
        _ = arena.reset(.retain_capacity);
        const j = &s.jobs[i];
        runJob(arena.allocator(), s.io, s.opts, j) catch |err| {
            std.debug.print("{s} ({s}): {t}\n", .{ j.framework, j.target, err });
            j.status = .failed;
        };
        const n = s.done.fetchAdd(1, .monotonic) + 1;
        if (n % 20 == 0 or n == s.jobs.len) std.debug.print("{d}/{d}\n", .{ n, s.jobs.len });
    }
}

fn runJob(gpa: Allocator, io: std.Io, opts: *const Options, j: *Job) !void {
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}-{s}.facts.json", .{ opts.output, j.framework, j.target });
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};
    const first = try extractOnce(gpa, io, opts, j, path);
    j.* = first;
    if (opts.repeat and first.status == .ok) {
        const second = try extractOnce(gpa, io, opts, j, path);
        if (!std.mem.eql(u8, &first.sha256, &second.sha256)) j.status = .nondeterministic;
    }
}

fn extractOnce(gpa: Allocator, io: std.Io, opts: *const Options, j: *const Job, path: []const u8) !Job {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(gpa, &.{ opts.exe, "extract", "--target", j.target });
    try argv.appendSlice(gpa, opts.extract_args);
    try argv.appendSlice(gpa, &.{ "--output", path, j.framework });
    const result = try std.process.run(gpa, io, .{ .argv = argv.items });

    var r: Job = .{ .target = j.target, .framework = j.framework };
    r.clang_errors = clangErrors(result.stderr);
    switch (result.term) {
        .exited => |code| if (code != 0) {
            r.status = .failed;
            return r;
        },
        else => {
            r.status = .crashed;
            return r;
        },
    }
    r.status = if (r.clang_errors > 0) .clang_errors else .ok;

    // The digest skips the first line, which has the clang and SDK versions.
    const facts = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    const body = facts[(std.mem.indexOfScalar(u8, facts, '\n') orelse 0)..];
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(body, &digest, .{});
    r.sha256 = std.fmt.bytesToHex(digest, .lower);
    r.decls = std.mem.count(u8, body, "\n{\"kind\":");
    return r;
}

/// From extract's "warning: N clang errors" line.
fn clangErrors(stderr: []const u8) usize {
    const marker = " clang errors";
    const end = std.mem.indexOf(u8, stderr, marker) orelse return 0;
    var start = end;
    while (start > 0 and std.ascii.isDigit(stderr[start - 1])) start -= 1;
    return std.fmt.parseInt(usize, stderr[start..end], 10) catch 0;
}

test clangErrors {
    try std.testing.expectEqual(@as(usize, 20), clangErrors("clang: x\nwarning: 20 clang errors; output may be incomplete\n"));
    try std.testing.expectEqual(@as(usize, 0), clangErrors(""));
}
