//! apple-api: extracts the facts about Apple's SDK APIs from the headers.
//!
//!   apple-api extract [options] --output FILE Framework...
//!   apple-api list-frameworks [--sdk PATH] [--semantics DIR]...
//!
//! extract options:
//!   --sdk PATH            SDK root (default: `xcrun --sdk macosx --show-sdk-path`)
//!   --libclang PATH       libclang.dylib (default: next to `xcrun --find clang`)
//!   --target TRIPLE       clang target (default: arm64-apple-macos14.0)
//!   --semantics DIR       semantics directory; its `umbrella` entries say which
//!                         headers to import for a framework (repeatable)
//!   --header H            also import <H> (repeatable)
//!   --framework-dir DIR   look for frameworks in DIR too (clang -F; repeatable)
//!   --clang-arg ARG       extra clang argument (repeatable)
//!   --module-cache DIR    clang module cache (default: clang's own)
//!   --no-api-notes        don't apply the SDK's API notes
//!   --output FILE         where to write the facts (JSON)

const std = @import("std");
const facts_mod = @import("facts");
const extract = @import("extract/extract.zig");
const umbrella = @import("semantics/umbrella.zig");

fn usage() noreturn {
    std.debug.print(
        \\usage: apple-api extract [--sdk PATH] [--libclang PATH] [--target TRIPLE] [--semantics DIR]...
        \\                         [--header H]... [--framework-dir DIR]... [--clang-arg ARG]...
        \\                         [--module-cache DIR] [--no-api-notes] --output FILE Framework...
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

    var opts: extract.Options = .{ .frameworks = &.{}, .umbrellas = undefined };
    var output: ?[]const u8 = null;
    var semantics: std.ArrayList([]const u8) = .empty;
    var headers: std.ArrayList([]const u8) = .empty;
    var extra: std.ArrayList([]const u8) = .empty;
    var frameworks: std.ArrayList([]const u8) = .empty;

    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const takes_value = for ([_][]const u8{ "--sdk", "--libclang", "--target", "--semantics", "--header", "--framework-dir", "--clang-arg", "--module-cache", "--output" }) |o| {
            if (std.mem.eql(u8, a, o)) break true;
        } else false;
        if (takes_value) {
            i += 1;
            if (i >= args.len) usage();
            const v = args[i];
            if (std.mem.eql(u8, a, "--sdk")) opts.sdk = v;
            if (std.mem.eql(u8, a, "--libclang")) opts.libclang = v;
            if (std.mem.eql(u8, a, "--target")) opts.target = v;
            if (std.mem.eql(u8, a, "--semantics")) try semantics.append(gpa, v);
            if (std.mem.eql(u8, a, "--header")) try headers.append(gpa, v);
            if (std.mem.eql(u8, a, "--framework-dir")) try extra.append(gpa, try std.fmt.allocPrint(gpa, "-F{s}", .{v}));
            if (std.mem.eql(u8, a, "--clang-arg")) try extra.append(gpa, v);
            if (std.mem.eql(u8, a, "--module-cache")) opts.module_cache = v;
            if (std.mem.eql(u8, a, "--output")) output = v;
        } else if (std.mem.eql(u8, a, "--no-api-notes")) {
            opts.api_notes = false;
        } else if (std.mem.startsWith(u8, a, "-")) {
            usage();
        } else {
            try frameworks.append(gpa, a);
        }
    }

    const umbrellas = try umbrella.load(gpa, io, semantics.items);

    if (std.mem.eql(u8, command, "list-frameworks")) {
        var buf: [4096]u8 = undefined;
        var w = std.Io.File.stdout().writer(io, &buf);
        for (try extract.listFrameworks(gpa, io, opts.sdk, &umbrellas)) |f| try w.interface.print("{s}\n", .{f});
        try w.interface.flush();
        return;
    }
    if (!std.mem.eql(u8, command, "extract")) usage();
    const out_path = output orelse usage();
    if (frameworks.items.len == 0 and headers.items.len == 0) usage();

    opts.frameworks = frameworks.items;
    opts.umbrellas = &umbrellas;
    opts.headers = headers.items;
    opts.extra = extra.items;
    const facts = try extract.extract(gpa, io, opts);

    var file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(io, &buf);
    try facts_mod.json.write(gpa, &facts, &w.interface);
    try w.interface.flush();
}
