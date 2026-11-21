//! Pointer + length parameters: resolving `slice` entries' targets against
//! the facts, and `apple-api review slices`, which lists the candidates a
//! person should check.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Facts = @import("facts").Facts;
const TK = @import("facts").kinds.TypeKind;
const Semantics = @import("semantics").Semantics;

/// A method or function a `slice` entry can name.
pub const Target = struct {
    /// The declaration: the function, or the class, category or protocol
    /// that declares the method.
    decl: *const Facts.Decl,
    params: []const Facts.Param,
    variadic: bool,
};

/// Finds a method (`-[NSData getBytes:length:]`, declared in the class, one
/// of its categories or the protocol) or a function.
pub fn resolve(facts: *const Facts, target: Semantics.Target) ?Target {
    switch (target) {
        .function => |name| {
            for (facts.decls) |*d| {
                if (d.kind == .function and std.mem.eql(u8, d.name, name)) return .{ .decl = d, .params = d.params, .variadic = d.variadic };
            }
            return null;
        },
        .method => |key| {
            const k = Semantics.parseMethodKey(key);
            for (facts.decls) |*d| {
                if (d.kind != .class and d.kind != .protocol) continue;
                if (!std.mem.eql(u8, d.name, k.container)) continue;
                if (findMethod(d, k.selector, k.class_method)) |m| return .{ .decl = d, .params = m.params, .variadic = m.variadic };
                if (d.kind == .class) for (facts.categoriesOf(d.usr)) |cat| {
                    if (findMethod(cat, k.selector, k.class_method)) |m| return .{ .decl = cat, .params = m.params, .variadic = m.variadic };
                };
            }
            return null;
        },
    }
}

fn findMethod(d: *const Facts.Decl, selector: []const u8, class_method: bool) ?*const Facts.Method {
    for (d.methods) |*m| {
        if (m.class_method == class_method and std.mem.eql(u8, m.selector, selector)) return m;
    }
    return null;
}

pub fn findParam(params: []const Facts.Param, name: []const u8) ?Facts.Param {
    for (params) |p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

/// The type a slice's `length` names: a parameter (`count`) or a field of
/// one (`range.length`, for `NSRange` parameters).
pub fn lengthType(facts: *const Facts, params: []const Facts.Param, length: []const u8) ?Facts.TypeRef {
    const dot = std.mem.indexOfScalar(u8, length, '.') orelse {
        const p = findParam(params, length) orelse return null;
        return p.type;
    };
    const p = findParam(params, length[0..dot]) orelse return null;
    const rec = recordOf(facts, p.type) orelse return null;
    for (rec.fields) |f| if (std.mem.eql(u8, f.name, length[dot + 1 ..])) return f.type;
    return null;
}

fn recordOf(facts: *const Facts, t: Facts.TypeRef) ?*const Facts.Decl {
    const c = canonical(facts, t);
    if (c.kind != TK.record) return null;
    return facts.decl(c.decl);
}

/// Whether `t` is a range: a struct of an integer `location` and `length`
/// (`NSRange`, `CFRange`).
pub fn isRange(facts: *const Facts, t: Facts.TypeRef) bool {
    const rec = recordOf(facts, t) orelse return false;
    if (rec.fields.len != 2) return false;
    return std.mem.eql(u8, rec.fields[0].name, "location") and std.mem.eql(u8, rec.fields[1].name, "length") and
        isInteger(facts, rec.fields[0].type) and isInteger(facts, rec.fields[1].type);
}

fn canonical(facts: *const Facts, t: Facts.TypeRef) *const Facts.Type {
    const ty = facts.ty(t);
    return if (ty.canonical != Facts.invalid_type) facts.ty(ty.canonical) else ty;
}

/// The element type of a pointer or array parameter that points to data
/// (not a function, a block or an opaque struct like `CGContextRef`), or
/// null.
pub fn element(facts: *const Facts, t: Facts.TypeRef) ?Facts.TypeRef {
    const c = canonical(facts, t);
    switch (c.kind) {
        TK.pointer => {
            const p = canonical(facts, c.pointee);
            if (p.kind == TK.function_proto or p.kind == TK.function_no_proto) return null;
            if (p.kind == TK.record and p.size < 0) return null;
            return c.pointee;
        },
        TK.constant_array, TK.incomplete_array => return c.element,
        else => return null,
    }
}

pub fn isVoid(facts: *const Facts, elem: Facts.TypeRef) bool {
    return canonical(facts, elem).kind == TK.void_type;
}

pub fn isConst(facts: *const Facts, elem: Facts.TypeRef) bool {
    return facts.ty(elem).is_const or canonical(facts, elem).is_const;
}

pub fn isInteger(facts: *const Facts, t: Facts.TypeRef) bool {
    return switch (canonical(facts, t).kind) {
        TK.char_u, TK.uchar, TK.ushort, TK.uint, TK.ulong, TK.ulonglong, TK.char_s, TK.schar, TK.short, TK.int, TK.long, TK.longlong => true,
        else => false,
    };
}

/// Names that say "length": count, cnt, n, length, len, size, capacity,
/// num…, max…, …Count, …Cnt, …Length, …Size, …Len.
pub fn isLengthName(name: []const u8) bool {
    var lower_buf: [128]u8 = undefined;
    if (name.len == 0 or name.len > lower_buf.len) return false;
    const lower = std.ascii.lowerString(&lower_buf, name);
    for ([_][]const u8{ "count", "cnt", "n", "length", "len", "size", "capacity" }) |w| {
        if (std.mem.eql(u8, lower, w)) return true;
    }
    for ([_][]const u8{ "num", "max" }) |p| {
        if (std.mem.startsWith(u8, lower, p) and name.len > p.len) return true;
    }
    for ([_][]const u8{ "Count", "Cnt", "Length", "Size", "Len", "Capacity" }) |sfx| {
        if (std.mem.endsWith(u8, name, sfx) and name.len > sfx.len) return true;
    }
    return false;
}

/// The `slice` entry a candidate would be: the data pointers next to an
/// integer parameter named like a length.
pub fn candidatesOf(gpa: Allocator, facts: *const Facts, target: Semantics.Target, params: []const Facts.Param) []const Semantics.Slice {
    var list: std.ArrayList(Semantics.Slice) = .empty;
    for (params, 0..) |len, i| {
        const is_range = isRange(facts, len.type);
        if (!is_range and (!isInteger(facts, len.type) or !isLengthName(len.name))) continue;
        // The data pointers right before the length, and right after it
        // (`CGFontGetGlyphAdvances(font, glyphs, count, advances)`).
        var start = i;
        while (start > 0 and element(facts, params[start - 1].type) != null) start -= 1;
        var end = i + 1;
        while (end < params.len and element(facts, params[end].type) != null) end += 1;
        if (start == i and end == i + 1) continue;
        var pointers: std.ArrayList([]const u8) = .empty;
        var any_void = false;
        var all_mutable = true;
        for (params[start..end]) |p| {
            if (std.mem.eql(u8, p.name, len.name)) continue;
            pointers.append(gpa, p.name) catch @panic("out of memory");
            const e = element(facts, p.type).?;
            if (isVoid(facts, e)) any_void = true;
            if (isConst(facts, e)) all_mutable = false;
        }
        var lower_buf: [128]u8 = undefined;
        const lower = std.ascii.lowerString(lower_buf[0..@min(len.name.len, lower_buf.len)], len.name[0..@min(len.name.len, lower_buf.len)]);
        const bytes = any_void or std.mem.indexOf(u8, lower, "byte") != null;
        const capacity = all_mutable and (std.mem.startsWith(u8, lower, "max") or std.mem.indexOf(u8, lower, "capacity") != null);
        list.append(gpa, .{
            .target = target,
            .pointers = pointers.items,
            .length = if (is_range) std.fmt.allocPrint(gpa, "{s}.length", .{len.name}) catch @panic("out of memory") else len.name,
            .unit = if (bytes) .bytes else .elements,
            .role = if (capacity) .capacity else .count,
        }) catch @panic("out of memory");
    }
    // `__counted_by(n)` and `__sized_by(n)` say it outright.
    for (params) |p| {
        const b = p.bounds orelse continue;
        const unit: Semantics.Unit = switch (b.kind) {
            .counted_by, .counted_by_or_null => .elements,
            .sized_by, .sized_by_or_null => .bytes,
            .ended_by => continue,
        };
        const len = findParam(params, b.expr) orelse continue;
        if (!isInteger(facts, len.type)) continue;
        for (list.items) |*c| {
            if (!std.mem.eql(u8, c.length, b.expr)) continue;
            if (!isListed(c.pointers, p.name)) {
                c.pointers = std.mem.concat(gpa, []const u8, &.{ c.pointers, &.{p.name} }) catch @panic("out of memory");
            }
            c.unit = unit;
            break;
        } else list.append(gpa, .{
            .target = target,
            .pointers = gpa.dupe([]const u8, &.{p.name}) catch @panic("out of memory"),
            .length = b.expr,
            .unit = unit,
        }) catch @panic("out of memory");
    }
    return list.items;
}

/// Writes a slice as a semantics entry line.
pub fn writeEntry(s: Semantics.Slice, w: *std.Io.Writer) !void {
    const opts: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };
    try std.json.Stringify.value(Semantics.Raw.Entry{
        .kind = "slice",
        .method = if (s.target == .method) s.target.method else null,
        .function = if (s.target == .function) s.target.function else null,
        .pointers = s.pointers,
        .length = s.length,
        .unit = @tagName(s.unit),
        .role = if (s.role == .count) null else @tagName(s.role),
    }, opts, w);
}

pub const ReviewOptions = struct {
    /// Only declarations in headers that belong to these frameworks.
    frameworks: []const []const u8,
    /// Leave out candidates that have a `slice` or `not_slice` entry.
    unreviewed: bool,
};

/// Prints the candidates as `slice` entries. A method that a superclass or
/// protocol also declares is listed only there, since an entry applies to
/// every declaration below it.
pub fn review(gpa: Allocator, facts: *const Facts, sem: *const Semantics, opts: ReviewOptions, w: *std.Io.Writer) !usize {
    // Every method's key, to find where else a selector is declared.
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    for (facts.decls) |*d| {
        const name = containerName(facts, d) orelse continue;
        for (d.methods) |m| try declared.put(gpa, Semantics.methodKey(gpa, m.class_method, name, m.selector), {});
    }
    var count: usize = 0;
    for (facts.decls) |*d| {
        const owner = ownerOf(facts, sem, d.loc.file);
        if (!isListed(opts.frameworks, owner)) continue;
        switch (d.kind) {
            .function => {
                if (d.variadic) continue;
                count += try printCandidates(gpa, facts, sem, opts, .{ .function = d.name }, d.params, owner, w);
            },
            .class, .category, .protocol => {
                const names = facts.ancestry(gpa, d);
                if (names.len == 0) continue;
                methods: for (d.methods) |*m| {
                    if (m.variadic) continue;
                    for (names[1..]) |n| {
                        if (declared.contains(Semantics.methodKey(gpa, m.class_method, n, m.selector))) continue :methods;
                    }
                    const key = Semantics.methodKey(gpa, m.class_method, names[0], m.selector);
                    count += try printCandidates(gpa, facts, sem, opts, .{ .method = key }, m.params, owner, w);
                }
            },
            else => {},
        }
    }
    return count;
}

/// The name methods of `d` are keyed by: the class for a category.
fn containerName(facts: *const Facts, d: *const Facts.Decl) ?[]const u8 {
    return switch (d.kind) {
        .class, .protocol => d.name,
        .category => if (facts.decl(d.super)) |c| c.name else null,
        else => null,
    };
}

fn printCandidates(gpa: Allocator, facts: *const Facts, sem: *const Semantics, opts: ReviewOptions, target: Semantics.Target, params: []const Facts.Param, owner: []const u8, w: *std.Io.Writer) !usize {
    var n: usize = 0;
    for (candidatesOf(gpa, facts, target, params)) |c| {
        if (opts.unreviewed and sem.reviewed(target.key(), c.length)) continue;
        if (opts.frameworks.len > 1) try w.print("{s}\t", .{owner});
        try writeEntry(c, w);
        try w.writeAll("\n");
        n += 1;
    }
    return n;
}

pub fn ownerOf(facts: *const Facts, sem: *const Semantics, file: u32) []const u8 {
    const f = facts.files[file];
    if (sem.headerOwner(f.name)) |o| return o;
    return if (f.framework.len > 0) f.framework else "System";
}

fn isListed(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

test isLengthName {
    for ([_][]const u8{ "count", "length", "len", "glyphCount", "maxLength", "numBytes", "bufferSize", "capacity" }) |n|
        try std.testing.expect(isLengthName(n));
    for ([_][]const u8{ "index", "options", "max", "num", "lengthy" }) |n|
        try std.testing.expect(!isLengthName(n));
}
