//! Reads the `umbrella` entries of semantics files: the headers to import for
//! frameworks without an umbrella header. This is the only kind of semantics
//! the extractor uses.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Framework -> headers, from every `*.json` file in `dirs`.
pub fn load(gpa: Allocator, io: std.Io, dirs: []const []const u8) !std.StringHashMapUnmanaged([]const []const u8) {
    var map: std.StringHashMapUnmanaged([]const []const u8) = .empty;
    for (dirs) |path| {
        var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
            const bytes = try dir.readFileAlloc(io, entry.name, gpa, .limited(16 << 20));
            const root = std.json.parseFromSliceLeaky(std.json.Value, gpa, bytes, .{}) catch |err| {
                std.debug.print("{s}/{s}: invalid JSON: {s}\n", .{ path, entry.name, @errorName(err) });
                return err;
            };
            const framework = (root.object.get("framework") orelse return error.MissingFramework).string;
            const entries = (root.object.get("entries") orelse continue).array;
            for (entries.items) |e| {
                const kind = (e.object.get("kind") orelse return error.MissingKind).string;
                if (!std.mem.eql(u8, kind, "umbrella")) continue;
                const list = (e.object.get("headers") orelse return error.MissingHeaders).array;
                const headers = try gpa.alloc([]const u8, list.items.len);
                for (headers, list.items) |*h, v| h.* = v.string;
                const gop = try map.getOrPut(gpa, try gpa.dupe(u8, framework));
                if (gop.found_existing) {
                    std.debug.print("{s}/{s}: more than one umbrella entry for {s}\n", .{ path, entry.name, framework });
                    return error.DuplicateUmbrella;
                }
                gop.value_ptr.* = headers;
            }
        }
    }
    return map;
}
