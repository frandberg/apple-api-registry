//! Parses headers with libclang and extracts the facts.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Facts = @import("facts").Facts;
const clang = @import("clang.zig");
const Extractor = @import("Extractor.zig");

/// Name of the synthetic source file holding the `#import`s.
pub const umbrella_file_name = "apple_api_umbrella.m";

pub const Options = struct {
    /// Frameworks to import; each is `<Name/Name.h>` unless `umbrellas` says otherwise.
    frameworks: []const []const u8,
    /// Framework -> headers to import instead of `<Name/Name.h>` (semantics `umbrella` entries).
    umbrellas: *const std.StringHashMapUnmanaged([]const []const u8),
    /// Extra headers to import, after the frameworks'.
    headers: []const []const u8 = &.{},
    /// SDK root (default: `xcrun --sdk macosx --show-sdk-path`).
    sdk: ?[]const u8 = null,
    /// libclang.dylib (default: next to `xcrun --find clang`).
    libclang: ?[]const u8 = null,
    target: []const u8 = "arm64-apple-macos14.0",
    /// Apply the SDK's API notes (needs clang modules).
    api_notes: bool = true,
    module_cache: ?[]const u8 = null,
    /// Extra clang arguments.
    extra: []const []const u8 = &.{},
};

pub fn extract(gpa: Allocator, io: std.Io, opts: Options) !Facts {
    const sdk_path = opts.sdk orelse try run(gpa, io, &.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" });
    const lib_path = opts.libclang orelse defaultLibclang(gpa, io);

    const lib = clang.Lib.load(lib_path) catch |err| {
        std.debug.print("could not load libclang from {s}: {s}\nPass --libclang /path/to/libclang.dylib\n", .{ lib_path, @errorName(err) });
        return err;
    };

    // One translation unit that imports every requested framework.
    var imports: std.ArrayList([]const u8) = .empty;
    for (opts.frameworks) |f| {
        if (opts.umbrellas.get(f)) |headers| {
            for (headers) |h| try imports.append(gpa, h);
        } else {
            try imports.append(gpa, try std.fmt.allocPrint(gpa, "{s}/{s}.h", .{ f, f }));
        }
    }
    try imports.appendSlice(gpa, opts.headers);

    var umbrella: std.ArrayList(u8) = .empty;
    for (imports.items) |h| try umbrella.appendSlice(gpa, try std.fmt.allocPrint(gpa, "#import <{s}>\n", .{h}));

    var clang_args: std.ArrayList([*:0]const u8) = .empty;
    const base_args = [_][]const u8{ "-x", "objective-c", "-target", opts.target, "-fobjc-arc", "-Wno-everything" };
    for (base_args) |a| try clang_args.append(gpa, (try gpa.dupeSentinel(u8, a, 0)).ptr);
    if (opts.api_notes) {
        // API notes are Apple's YAML corrections next to the headers (nullability,
        // error domains, ...). Clang only applies them when importing modules.
        try clang_args.appendSlice(gpa, &.{ "-fmodules", "-fapinotes-modules" });
        if (opts.module_cache) |dir| try clang_args.append(gpa, (try std.fmt.allocPrintSentinel(gpa, "-fmodules-cache-path={s}", .{dir}, 0)).ptr);
    }
    if (sdk_path.len > 0) {
        try clang_args.append(gpa, "-isysroot");
        try clang_args.append(gpa, (try gpa.dupeSentinel(u8, sdk_path, 0)).ptr);
    }
    for (opts.extra) |a| try clang_args.append(gpa, (try gpa.dupeSentinel(u8, a, 0)).ptr);

    var unsaved = [_]clang.UnsavedFile{.{
        .filename = umbrella_file_name,
        .contents = umbrella.items.ptr,
        .length = umbrella.items.len,
    }};

    const index = lib.createIndex(0, 0);
    var tu: clang.TranslationUnit = null;
    const options = clang.parse_skip_function_bodies | clang.parse_include_attributed_types | clang.parse_visit_implicit_attributes;
    const rc = lib.parseTranslationUnit2(
        index,
        umbrella_file_name,
        clang_args.items.ptr,
        @intCast(clang_args.items.len),
        &unsaved,
        unsaved.len,
        options,
        &tu,
    );
    if (rc != 0 or tu == null) {
        std.debug.print("libclang failed to parse the headers (error {d})\n", .{rc});
        return error.ParseFailed;
    }

    var errors: usize = 0;
    const ndiag = lib.getNumDiagnostics(tu);
    for (0..ndiag) |d| {
        const diag = lib.getDiagnostic(tu, @intCast(d));
        defer lib.disposeDiagnostic(diag);
        if (lib.getDiagnosticSeverity(diag) < 3) continue; // errors and fatals only
        errors += 1;
        if (errors <= 20) std.debug.print("clang: {s}\n", .{lib.str(gpa, lib.formatDiagnostic(diag, 0))});
    }
    if (errors > 0) std.debug.print("warning: {d} clang errors; output may be incomplete\n", .{errors});

    var extractor = Extractor.init(gpa, &lib, umbrella_file_name);
    var facts = extractor.collect(lib.getTranslationUnitCursor(tu), .{
        .clang = lib.str(gpa, lib.getClangVersion()),
        .sdk = sdkVersion(gpa, io, sdk_path),
        .target = opts.target,
        .api_notes = opts.api_notes,
        .requested = opts.frameworks,
        .imports = imports.items,
    });
    try facts.index(gpa);
    return facts;
}

/// Frameworks in the SDK that have an umbrella header (`Name.framework/Headers/Name.h`)
/// or an `umbrella` entry, sorted.
pub fn listFrameworks(gpa: Allocator, io: std.Io, sdk: ?[]const u8, umbrellas: *const std.StringHashMapUnmanaged([]const []const u8)) ![]const []const u8 {
    const sdk_path = sdk orelse try run(gpa, io, &.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" });
    const fw_path = try std.fs.path.join(gpa, &.{ sdk_path, "System/Library/Frameworks" });
    var dir = try std.Io.Dir.cwd().openDir(io, fw_path, .{ .iterate = true });
    defer dir.close(io);
    var list: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".framework")) continue;
        const name = try gpa.dupe(u8, entry.name[0 .. entry.name.len - ".framework".len]);
        const umbrella = try std.fmt.allocPrint(gpa, "{s}/Headers/{s}.h", .{ entry.name, name });
        const has_umbrella = if (dir.access(io, umbrella, .{})) true else |_| false;
        if (has_umbrella or umbrellas.contains(name)) try list.append(gpa, name);
    }
    std.mem.sort([]const u8, list.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);
    return list.items;
}

fn run(gpa: Allocator, io: std.Io, argv: []const []const u8) ![]const u8 {
    const result = try std.process.run(gpa, io, .{ .argv = argv });
    switch (result.term) {
        .exited => |code| if (code != 0) {
            std.debug.print("{s} failed: {s}\n", .{ argv[0], result.stderr });
            return error.CommandFailed;
        },
        else => return error.CommandFailed,
    }
    return std.mem.trim(u8, result.stdout, " \t\r\n");
}

fn defaultLibclang(gpa: Allocator, io: std.Io) []const u8 {
    const fallback = "/Library/Developer/CommandLineTools/usr/lib/libclang.dylib";
    const clang_path = run(gpa, io, &.{ "xcrun", "--find", "clang" }) catch return fallback;
    // .../usr/bin/clang -> .../usr/lib/libclang.dylib
    const bin = std.fs.path.dirname(clang_path) orelse return fallback;
    const usr = std.fs.path.dirname(bin) orelse return fallback;
    return std.fs.path.join(gpa, &.{ usr, "lib", "libclang.dylib" }) catch fallback;
}

/// "macosx26.5 26.5" from the SDK's SDKSettings.json, or "" if unreadable.
fn sdkVersion(gpa: Allocator, io: std.Io, sdk_path: []const u8) []const u8 {
    const path = std.fs.path.join(gpa, &.{ sdk_path, "SDKSettings.json" }) catch return "";
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch return "";
    const Settings = struct { CanonicalName: []const u8 = "", Version: []const u8 = "" };
    const settings = std.json.parseFromSliceLeaky(Settings, gpa, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return "";
    return std.fmt.allocPrint(gpa, "{s} {s}", .{ settings.CanonicalName, settings.Version }) catch "";
}
