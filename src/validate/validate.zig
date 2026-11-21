//! `apple-api validate`: checks that every semantics entry still holds for
//! the facts of an SDK. Each entry's keys must resolve, its type must belong
//! to the entry's framework, its evidence must be in the headers, the
//! entry must still be needed, and each kind's own rules must hold.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Facts = @import("facts").Facts;
const TK = @import("facts").kinds.TypeKind;
const Semantics = @import("semantics").Semantics;
const Code = Semantics.Code;
const slices = @import("../review/slices.zig");
const options = @import("../review/options.zig");

pub const Options = struct {
    /// SDK root, for reading header text.
    sdk: []const u8,
    /// Extra directories with frameworks (`--framework-dir`).
    framework_dirs: []const []const u8 = &.{},
};

const Validator = struct {
    gpa: Allocator,
    io: std.Io,
    facts: *const Facts,
    sem: *const Semantics,
    opts: Options,
    diags: *Semantics.Diagnostics,
    /// Include name -> index into `facts.files`.
    file_by_name: std.StringHashMapUnmanaged(u32) = .empty,
    /// "<file index>:<symbol>" for every declaration, enum constant and
    /// selector declared in a file.
    declared: std.StringHashMapUnmanaged(void) = .empty,
    /// Enums and typedefs by name.
    by_name: std.StringHashMapUnmanaged(std.ArrayList(*const Facts.Decl)) = .empty,
    /// Header text by file index, read on demand.
    text: std.AutoHashMapUnmanaged(u32, ?[]const u8) = .empty,

    fn oom() noreturn {
        @panic("out of memory");
    }

    fn report(v: *Validator, e: Semantics.Entry, code: Code, comptime fmt: []const u8, args: anytype) void {
        v.diags.add(v.sem.files.items[e.file].path, e.index, code, fmt, args);
    }

    fn index(v: *Validator) void {
        for (v.facts.files, 0..) |f, i| v.file_by_name.put(v.gpa, f.name, @intCast(i)) catch oom();
        for ([_][]const Facts.Decl{ v.facts.decls, v.facts.nested }) |list| for (list) |*d| {
            const files = [_]?Facts.Loc{ d.loc, d.def_loc };
            for (files) |loc_| {
                const loc = loc_ orelse continue;
                if (d.name.len > 0) v.declare(loc.file, d.name);
                for (d.constants) |c| v.declare(loc.file, c.name);
                for (d.methods) |m| v.declare(loc.file, m.selector);
            }
            if (d.name.len > 0 and (d.kind == .@"enum" or d.kind == .typedef)) {
                const gop = v.by_name.getOrPut(v.gpa, d.name) catch oom();
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                gop.value_ptr.append(v.gpa, d) catch oom();
            }
        };
    }

    fn declare(v: *Validator, file: u32, symbol: []const u8) void {
        v.declared.put(v.gpa, std.fmt.allocPrint(v.gpa, "{d}:{s}", .{ file, symbol }) catch oom(), {}) catch oom();
    }

    /// The framework a header's declarations belong to.
    fn owner(v: *Validator, file: u32) []const u8 {
        const f = v.facts.files[file];
        if (v.sem.headerOwner(f.name)) |o| return o;
        return if (f.framework.len > 0) f.framework else "System";
    }

    /// The enum a C type name refers to: the enum's own name, or a typedef
    /// of it (`typedef NS_OPTIONS(...)`, `typedef enum {...} name`).
    fn resolveEnum(v: *Validator, name: []const u8) ?*const Facts.Decl {
        const candidates = v.by_name.get(name) orelse return null;
        for (candidates.items) |d| if (d.kind == .@"enum" and d.defined) return d;
        for (candidates.items) |d| {
            if (d.kind != .typedef) continue;
            var n: Facts.Nullability = .invalid;
            const u = v.facts.desugar(d.underlying, &n);
            if (v.facts.ty(u).kind != TK.@"enum") continue;
            const e = v.facts.decl(v.facts.ty(u).decl) orelse continue;
            if (e.defined) return e;
        }
        return null;
    }

    fn checkHeader(v: *Validator, e: Semantics.Entry, header: []const u8) ?u32 {
        return v.file_by_name.get(header) orelse {
            v.report(e, .unknown_header, "{s} isn't among the parsed headers", .{header});
            return null;
        };
    }

    fn checkEvidence(v: *Validator, e: Semantics.Entry) void {
        for (e.evidence) |ev| {
            const file = v.checkHeader(e, ev.header) orelse continue;
            for (ev.symbols) |sym| {
                const key = std.fmt.allocPrint(v.gpa, "{d}:{s}", .{ file, sym }) catch oom();
                if (v.declared.contains(key)) continue;
                if (v.headerText(file)) |text| if (hasIdentifier(text, sym)) continue;
                v.report(e, .unknown_symbol, "{s} isn't declared or spelled in {s}", .{ sym, ev.header });
            }
        }
    }

    fn headerText(v: *Validator, file: u32) ?[]const u8 {
        const gop = v.text.getOrPut(v.gpa, file) catch oom();
        if (gop.found_existing) return gop.value_ptr.*;
        gop.value_ptr.* = null;
        const f = v.facts.files[file];
        const path = v.headerPath(f) orelse return null;
        gop.value_ptr.* = std.Io.Dir.cwd().readFileAlloc(v.io, path, v.gpa, .limited(64 << 20)) catch null;
        return gop.value_ptr.*;
    }

    /// Finds a header on disk from its include name, the way clang would.
    fn headerPath(v: *Validator, f: Facts.File) ?[]const u8 {
        if (std.fs.path.isAbsolute(f.name)) return f.name;
        const gpa = v.gpa;
        if (f.framework.len > 0 and std.mem.startsWith(u8, f.name, f.framework) and
            f.name.len > f.framework.len and f.name[f.framework.len] == '/')
        {
            const rest = f.name[f.framework.len + 1 ..];
            const bundle = std.fmt.allocPrint(gpa, "{s}.framework", .{f.framework}) catch oom();
            const sdk_frameworks = std.fs.path.join(gpa, &.{ v.opts.sdk, "System/Library/Frameworks" }) catch oom();
            var roots: std.ArrayList([]const u8) = .empty;
            roots.appendSlice(gpa, v.opts.framework_dirs) catch oom();
            roots.append(gpa, sdk_frameworks) catch oom();
            for (roots.items) |root| {
                const p = std.fs.path.join(gpa, &.{ root, bundle, "Headers", rest }) catch oom();
                if (v.exists(p)) return p;
            }
            // Subframeworks: CoreServices.framework/Frameworks/CarbonCore.framework.
            var dir = std.Io.Dir.cwd().openDir(v.io, sdk_frameworks, .{ .iterate = true }) catch return null;
            defer dir.close(v.io);
            var it = dir.iterate();
            while (it.next(v.io) catch null) |entry| {
                const p = std.fs.path.join(gpa, &.{ sdk_frameworks, entry.name, "Frameworks", bundle, "Headers", rest }) catch oom();
                if (v.exists(p)) return p;
            }
            return null;
        }
        const p = std.fs.path.join(gpa, &.{ v.opts.sdk, "usr/include", f.name }) catch oom();
        return if (v.exists(p)) p else null;
    }

    fn exists(v: *Validator, path: []const u8) bool {
        std.Io.Dir.cwd().access(v.io, path, .{}) catch return false;
        return true;
    }

    /// The enum named by an entry's `type`, which must belong to the entry's
    /// framework.
    fn ownEnum(v: *Validator, e: Semantics.Entry, name: []const u8) ?*const Facts.Decl {
        const d = v.resolveEnum(name) orelse {
            v.report(e, .unknown_type, "{s} isn't an enum in the parsed headers", .{name});
            return null;
        };
        const framework = v.sem.files.items[e.file].framework;
        const o = v.owner(d.loc.file);
        if (!std.mem.eql(u8, o, framework)) {
            v.report(e, .wrong_owner, "{s} is declared in {s}, which belongs to {s}", .{ name, v.facts.files[d.loc.file].name, o });
            return null;
        }
        return d;
    }

    fn checkEntry(v: *Validator, e: Semantics.Entry) void {
        v.checkEvidence(e);
        const framework = v.sem.files.items[e.file].framework;
        switch (e.data) {
            .umbrella => |hs| {
                for (hs) |h| _ = v.checkHeader(e, h);
                const default = std.fmt.allocPrint(v.gpa, "{s}/{s}.h", .{ framework, framework }) catch oom();
                if (hs.len == 1 and std.mem.eql(u8, hs[0], default))
                    v.report(e, .not_needed, "{s} is what gets imported without an entry", .{default});
            },
            .header_owner => |hs| for (hs) |h| {
                const file = v.checkHeader(e, h) orelse continue;
                const raw = v.facts.files[file].framework;
                if (std.mem.eql(u8, if (raw.len > 0) raw else "System", framework))
                    v.report(e, .not_needed, "{s} is already in {s}", .{ h, framework });
            },
            .plain_enum => |name| {
                const d = v.ownEnum(e, name) orelse return;
                if (!d.flag_enum) v.report(e, .not_needed, "{s} isn't declared as an options type", .{name});
            },
            .flags => |name| {
                const d = v.ownEnum(e, name) orelse return;
                if (!d.flag_enum) {
                    v.report(e, .not_needed, "{s} isn't declared as an options type", .{name});
                } else if (options.reasons(v.gpa, v.facts, d) == null) {
                    v.report(e, .not_needed, "every constant of {s} is a single bit", .{name});
                }
            },
            .option_field => |f| v.checkOptionField(e, f),
            .slice => |sl| v.checkSlice(e, sl),
            .not_slice => |ns| _ = v.checkLength(e, ns.target, ns.length),
        }
    }

    /// Resolves a pointer + length entry's target and checks its length
    /// parameter.
    fn checkLength(v: *Validator, e: Semantics.Entry, target: Semantics.Target, length: []const u8) ?slices.Target {
        const t = slices.resolve(v.facts, target) orelse {
            v.report(e, .unknown_target, "{s} isn't a {t} in the parsed headers", .{ target.key(), target });
            return null;
        };
        const framework = v.sem.files.items[e.file].framework;
        const o = v.owner(t.decl.loc.file);
        if (!std.mem.eql(u8, o, framework)) {
            v.report(e, .wrong_owner, "{s} is declared in {s}, which belongs to {s}", .{ target.key(), v.facts.files[t.decl.loc.file].name, o });
            return null;
        }
        const lt = slices.lengthType(v.facts, t.params, length) orelse {
            v.report(e, .unknown_param, "{s} has no parameter {s}", .{ target.key(), length });
            return null;
        };
        if (!slices.isInteger(v.facts, lt)) v.report(e, .not_integer, "{s} isn't an integer", .{length});
        if (std.mem.indexOfScalar(u8, length, '.')) |dot| {
            const p = slices.findParam(t.params, length[0..dot]).?;
            if (!slices.isRange(v.facts, p.type) or !std.mem.eql(u8, length[dot + 1 ..], "length"))
                v.report(e, .not_integer, "{s}: only the length of a range (a struct of location and length) can be a slice's length", .{length});
        }
        return t;
    }

    fn checkSlice(v: *Validator, e: Semantics.Entry, sl: Semantics.Slice) void {
        const t = v.checkLength(e, sl.target, sl.length) orelse return;
        for (sl.pointers) |name| {
            const p = slices.findParam(t.params, name) orelse {
                v.report(e, .unknown_param, "{s} has no parameter {s}", .{ sl.target.key(), name });
                continue;
            };
            const elem = slices.element(v.facts, p.type) orelse {
                v.report(e, .not_pointer, "{s} isn't a pointer to data", .{name});
                continue;
            };
            if (sl.unit == .elements and slices.isVoid(v.facts, elem))
                v.report(e, .void_elements, "{s} points to void, so the length must be in bytes", .{name});
            if (sl.role == .capacity and slices.isConst(v.facts, elem))
                v.report(e, .const_capacity, "{s} is const, so the callee can't fill it", .{name});
        }
    }

    fn constants(v: *Validator, d: *const Facts.Decl) []const Facts.EnumConstant {
        var list: std.ArrayList(Facts.EnumConstant) = .empty;
        for (d.constants) |c| {
            if (c.avail.state != .not_available) list.append(v.gpa, c) catch oom();
        }
        return list.items;
    }

    fn checkOptionField(v: *Validator, e: Semantics.Entry, f: Semantics.OptionField) void {
        const d = v.ownEnum(e, f.type) orelse return;
        if (!d.flag_enum) v.report(e, .not_needed, "{s} isn't declared as an options type", .{f.type});
        const size = v.facts.ty(d.int_type).size * 8;
        const width: u7 = if (size == 8 or size == 16 or size == 32 or size == 64) @intCast(size) else 64;
        if (@as(u7, f.shift) + f.bits > width) {
            v.report(e, .bits_range, "bits {d}..{d} don't fit in {s}, which has {d}", .{ f.shift, @as(u7, f.shift) + f.bits, f.type, width });
            return;
        }
        const fmask = lowBits(f.bits) << f.shift;

        // Fields of the same type can't overlap; report it on the later one.
        for (v.sem.entries.items) |o| {
            if (o.file == e.file and o.index == e.index) break;
            const of = switch (o.data) {
                .option_field => |x| x,
                else => continue,
            };
            if (!std.mem.eql(u8, of.type, f.type)) continue;
            if ((lowBits(of.bits) << of.shift) & fmask != 0)
                v.report(e, .overlap, "{s}.{s} overlaps {s}.{s}", .{ f.type, f.name, of.type, of.name });
        }

        var values = v.constants(d);
        if (f.values_from.len > 0) {
            const src = v.resolveEnum(f.values_from) orelse {
                v.report(e, .unknown_values_from, "{s} isn't an enum in the parsed headers", .{f.values_from});
                return;
            };
            values = v.constants(src);
        }
        for ([_][]const []const u8{ f.only, f.skip }, [_][]const u8{ "only", "skip" }) |list, field| {
            for (list) |n| {
                for (values) |c| {
                    if (std.mem.eql(u8, c.name, n)) break;
                } else v.report(e, .unknown_constant, "\"{s}\" lists {s}, which isn't a constant of {s}", .{ field, n, if (f.values_from.len > 0) f.values_from else f.type });
            }
        }
        const mask = lowBits(width);
        var matched: usize = 0;
        for (values) |c| {
            if (!matches(f, c.name)) continue;
            matched += 1;
            const value: u64 = @truncate(@as(u128, @bitCast(c.value)));
            if (value & mask & ~fmask != 0)
                v.report(e, .value_outside_field, "{s} = 0x{x} has bits outside the field (0x{x})", .{ c.name, value & mask, fmask });
        }
        if (matched == 0) v.report(e, .no_match, "no constant matches \"{s}...{s}\"", .{ f.prefix, f.suffix });
    }
};

/// Same rule as consumers use: the constants that are values of field `f`.
pub fn matches(f: Semantics.OptionField, c_name: []const u8) bool {
    if (c_name.len < f.prefix.len + f.suffix.len) return false;
    if (!std.mem.startsWith(u8, c_name, f.prefix) or !std.mem.endsWith(u8, c_name, f.suffix)) return false;
    if (f.only.len > 0 and !isListed(f.only, c_name)) return false;
    return !isListed(f.skip, c_name);
}

fn isListed(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn lowBits(n: usize) u64 {
    return if (n >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(n)) - 1;
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Whether `ident` appears in `text` as a whole identifier.
fn hasIdentifier(text: []const u8, ident: []const u8) bool {
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, text, start, ident)) |i| {
        const end = i + ident.len;
        if ((i == 0 or !isIdentChar(text[i - 1])) and (end == text.len or !isIdentChar(text[end]))) return true;
        start = i + 1;
    }
    return false;
}

pub fn validate(gpa: Allocator, io: std.Io, facts: *const Facts, sem: *const Semantics, opts: Options, diags: *Semantics.Diagnostics) void {
    var v: Validator = .{ .gpa = gpa, .io = io, .facts = facts, .sem = sem, .opts = opts, .diags = diags };
    v.index();
    for (sem.entries.items) |e| v.checkEntry(e);
}

/// What to extract to validate `sem`: every framework with a semantics file,
/// and for `System` the headers its evidence names.
pub fn targets(gpa: Allocator, sem: *const Semantics) !struct { frameworks: []const []const u8, headers: []const []const u8 } {
    var frameworks: std.ArrayList([]const u8) = .empty;
    var headers: std.ArrayList([]const u8) = .empty;
    for (sem.files.items) |f| {
        if (std.mem.eql(u8, f.framework, "System")) continue;
        if (!isListed(frameworks.items, f.framework)) try frameworks.append(gpa, f.framework);
    }
    for (sem.entries.items) |e| {
        if (!std.mem.eql(u8, sem.files.items[e.file].framework, "System")) continue;
        for (e.evidence) |ev| if (!isListed(headers.items, ev.header)) try headers.append(gpa, ev.header);
    }
    return .{ .frameworks = frameworks.items, .headers = headers.items };
}

test hasIdentifier {
    try std.testing.expect(hasIdentifier("#define FooShift 4\n", "FooShift"));
    try std.testing.expect(!hasIdentifier("#define FooShifted 4\n", "FooShift"));
    try std.testing.expect(!hasIdentifier("kFooShift", "FooShift"));
}
