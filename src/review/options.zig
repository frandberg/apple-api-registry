//! `apple-api review options`: the options types (`NS_OPTIONS`,
//! `CF_OPTIONS`) a person should check. Most are plain sets of one-bit
//! flags, which consumers handle without semantics. The candidates have a
//! constant that isn't one bit: a mask, a combination, a value of a
//! multi-bit field, or a second zero. Each needs an `option_field`,
//! `plain_enum` or `flags` (checked: ordinary flags) entry.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Facts = @import("facts").Facts;
const TK = @import("facts").kinds.TypeKind;
const Semantics = @import("semantics").Semantics;
const slices = @import("slices.zig");

pub const Candidate = struct {
    decl: *const Facts.Decl,
    /// The C name entries use: the enum's or its typedef's.
    name: []const u8,
    /// Why it's a candidate: `NSFooMask = 0xf0 (multi-bit)`, ...
    why: []const u8,
};

fn isDeprecated(a: Facts.Availability) bool {
    if (a.state == .deprecated or a.always_deprecated) return true;
    for (a.platforms) |p| if (p.deprecated.major > 0) return true;
    return false;
}

/// The constants' values truncated to the type's width, without
/// unavailable ones.
fn width(facts: *const Facts, d: *const Facts.Decl) u7 {
    const size = facts.ty(d.int_type).size * 8;
    return if (size == 8 or size == 16 or size == 32 or size == 64) @intCast(size) else 64;
}

/// Why `d`, an options type, is a candidate, or null if every
/// non-deprecated constant is a single bit (and at most one is zero).
pub fn reasons(gpa: Allocator, facts: *const Facts, d: *const Facts.Decl) ?[]const u8 {
    const w = width(facts, d);
    const mask: u64 = if (w >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(w)) - 1;
    var out: std.ArrayList(u8) = .empty;
    var zeros: usize = 0;
    for (d.constants) |c| {
        if (c.avail.state == .not_available or isDeprecated(c.avail)) continue;
        const v = @as(u64, @truncate(@as(u128, @bitCast(c.value)))) & mask;
        if (v == 0) {
            zeros += 1;
            if (zeros == 2) out.print(gpa, "{s}{s} = 0 (a second zero)", .{ if (out.items.len > 0) ", " else "", c.name }) catch @panic("out of memory");
        } else if (@popCount(v) > 1) {
            out.print(gpa, "{s}{s} = 0x{x} (multi-bit)", .{ if (out.items.len > 0) ", " else "", c.name, v }) catch @panic("out of memory");
        }
    }
    return if (out.items.len > 0) out.items else null;
}

/// The name entries use for an enum: its own, or the typedef naming it.
fn cName(facts: *const Facts, typedefs: *const std.StringHashMapUnmanaged([]const u8), d: *const Facts.Decl) ?[]const u8 {
    _ = facts;
    if (d.name.len > 0) return d.name;
    return typedefs.get(d.usr);
}

/// Whether `name` has an `option_field`, `plain_enum` or `flags` entry.
pub fn reviewed(sem: *const Semantics, name: []const u8) bool {
    for (sem.entries.items) |e| {
        const t = switch (e.data) {
            .option_field => |f| f.type,
            .plain_enum => |t| t,
            .flags => |t| t,
            else => continue,
        };
        if (std.mem.eql(u8, t, name)) return true;
    }
    return false;
}

pub const ReviewOptions = struct {
    frameworks: []const []const u8,
    unreviewed: bool,
};

/// Prints each candidate as a `flags` entry, then a tab and why it is one.
pub fn review(gpa: Allocator, facts: *const Facts, sem: *const Semantics, opts: ReviewOptions, w: *std.Io.Writer) !usize {
    // Anonymous enums are named by their typedef: `typedef enum {...} name`.
    var typedefs: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (facts.decls) |*d| {
        if (d.kind != .typedef) continue;
        var n: Facts.Nullability = .invalid;
        const u = facts.desugar(d.underlying, &n);
        if (facts.ty(u).kind == TK.@"enum") try typedefs.put(gpa, facts.ty(u).decl, d.name);
    }
    var count: usize = 0;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (facts.decls) |*d| {
        if (d.kind != .@"enum" or !d.flag_enum or !d.defined) continue;
        const owner = slices.ownerOf(facts, sem, d.loc.file);
        if (!isListed(opts.frameworks, owner)) continue;
        const name = cName(facts, &typedefs, d) orelse continue;
        if ((try seen.getOrPut(gpa, name)).found_existing) continue;
        const why = reasons(gpa, facts, d) orelse continue;
        if (opts.unreviewed and reviewed(sem, name)) continue;
        if (opts.frameworks.len > 1) try w.print("{s}\t", .{owner});
        try w.writeAll("{\"kind\":\"flags\",\"type\":");
        try std.json.Stringify.encodeJsonString(name, .{}, w);
        try w.print("}}\t{s}\n", .{why});
        count += 1;
    }
    return count;
}

fn isListed(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}
