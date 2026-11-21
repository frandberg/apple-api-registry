//! Semantics: hand-written knowledge about frameworks' APIs that their headers
//! don't express reliably. One JSON file per framework (`Metal.json`), in one
//! or more directories; see schema/semantics.md.
//!
//! `load` reads and checks the files on their own (shape, duplicates). Whether
//! the entries still hold for an SDK is checked by `apple-api validate`
//! against the facts.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Semantics = @This();

pub const format_version = 1;

pub const Kind = enum {
    /// The headers to import for a framework without `<Name/Name.h>`.
    umbrella,
    /// Headers whose declarations belong to the file's framework, not to the
    /// framework the header is in (`CoreFoundation/CFCGTypes.h` -> CoreGraphics).
    header_owner,
    /// A small enum packed into a range of bits of an options type.
    option_field,
    /// An options type that is really a plain enum.
    plain_enum,
    /// An options type a person checked: its multi-bit constants are masks
    /// or combinations of flags, so it is an ordinary set of flags.
    flags,
    /// Pointer parameters whose length is another parameter.
    slice,
    /// A candidate for `slice` that a person checked and rejected.
    not_slice,
};

/// A method (`-[NSData getBytes:length:]`, `+[Class sel]`; the class or
/// protocol that declares it) or a C function, by name.
pub const Target = union(enum) {
    method: []const u8,
    function: []const u8,

    pub fn key(t: Target) []const u8 {
        return switch (t) {
            inline else => |k| k,
        };
    }
};

/// What a slice's length counts.
pub const Unit = enum {
    /// Elements of the pointers' type.
    elements,
    /// Bytes.
    bytes,
};

/// How the callee uses the pointers.
pub const Role = enum {
    /// The callee reads (or writes) exactly `length` elements.
    count,
    /// The callee writes up to `length` elements into a buffer.
    capacity,
};

/// `pointers` point to `length` elements (or bytes) each, so a binding can
/// take one slice per pointer instead of a pointer and a length.
pub const Slice = struct {
    target: Target,
    /// Parameter names, as in the header.
    pointers: []const []const u8,
    length: []const u8,
    unit: Unit,
    role: Role = .count,
};

/// Why a pointer + length candidate isn't a slice.
pub const Reason = enum {
    /// The pointer is to one value.
    single_value,
    /// The integer isn't the pointer's length (an index, a flag, the size
    /// of something else).
    not_a_length,
    /// The length isn't in elements or bytes of the pointer (rows, bytes
    /// per row, ...).
    strided,
    /// The callee keeps the pointer after the call, so a borrowed slice
    /// would mislead.
    retained,
};

pub const NotSlice = struct {
    target: Target,
    length: []const u8,
    reason: Reason,
};

/// Where in the headers an entry can be checked: symbols declared in, or
/// spelled in, `header`.
pub const Evidence = struct {
    header: []const u8,
    symbols: []const []const u8,
};

/// A small enum packed into a range of bits of an `NS_OPTIONS` type, e.g. the
/// storage mode in bits 4-7 of `MTLResourceOptions`.
pub const OptionField = struct {
    /// The C name of the options type: "MTLResourceOptions".
    type: []const u8,
    /// The field's name, in snake case: "storage_mode".
    name: []const u8,
    /// Constants whose C name starts with `prefix` and ends with `suffix` are
    /// the field's values; the part in between names the value:
    /// "MTLResourceStorageMode" (`MTLResourceStorageModePrivate` -> "Private").
    prefix: []const u8,
    suffix: []const u8 = "",
    /// If not empty, only these constants (full C names) are values.
    only: []const []const u8 = &.{},
    /// Constants matching `prefix` and `suffix` that aren't values of the
    /// field, like `NSLayoutFormatDirectionMask`.
    skip: []const []const u8 = &.{},
    /// Take the values from the constants of this other C enum instead of
    /// the options type's own, e.g. "CGImageAlphaInfo" for the alpha field of
    /// `CGBitmapInfo`. `prefix`, `suffix`, `only` and `skip` apply to them.
    values_from: []const u8 = "",
    /// First bit of the field.
    shift: u6,
    /// Width of the field in bits.
    bits: u7,
};

pub const Entry = struct {
    /// Index into `files`.
    file: u32,
    /// Position in the file's `entries`, from 0.
    index: u32,
    evidence: []const Evidence = &.{},
    data: Data,

    pub const Data = union(Kind) {
        umbrella: []const []const u8,
        header_owner: []const []const u8,
        option_field: OptionField,
        plain_enum: []const u8,
        flags: []const u8,
        slice: Slice,
        not_slice: NotSlice,
    };

    pub fn kind(e: *const Entry) Kind {
        return e.data;
    }
};

pub const File = struct {
    path: []const u8,
    framework: []const u8,
};

files: std.ArrayList(File) = .empty,
entries: std.ArrayList(Entry) = .empty,

// ---------------------------------------------------------------------------
// The JSON form

/// A semantics file as written. Field order is the canonical key order.
pub const Raw = struct {
    @"$schema": ?[]const u8 = null,
    format: u32,
    framework: []const u8,
    entries: []const Raw.Entry,

    pub const Entry = struct {
        kind: []const u8,
        method: ?[]const u8 = null,
        function: ?[]const u8 = null,
        type: ?[]const u8 = null,
        name: ?[]const u8 = null,
        headers: ?[]const []const u8 = null,
        prefix: ?[]const u8 = null,
        suffix: ?[]const u8 = null,
        only: ?[]const []const u8 = null,
        skip: ?[]const []const u8 = null,
        values_from: ?[]const u8 = null,
        shift: ?u32 = null,
        bits: ?u32 = null,
        pointers: ?[]const []const u8 = null,
        length: ?[]const u8 = null,
        unit: ?[]const u8 = null,
        role: ?[]const u8 = null,
        reason: ?[]const u8 = null,
        evidence: ?[]const Evidence = null,
    };
};

// ---------------------------------------------------------------------------
// Diagnostics

/// What is wrong with an entry. Stable: tests and tools match on these.
pub const Code = enum {
    // Found by `load`.
    json,
    format,
    framework_name,
    unsupported_kind,
    missing_field,
    extra_field,
    bad_value,
    missing_evidence,
    duplicate,
    conflict,
    // Found by `apple-api validate`, against the facts.
    unknown_header,
    unknown_type,
    unknown_symbol,
    unknown_constant,
    unknown_values_from,
    wrong_owner,
    not_needed,
    bits_range,
    overlap,
    value_outside_field,
    no_match,
    unknown_target,
    unknown_param,
    not_pointer,
    not_integer,
    void_elements,
    const_capacity,
};

pub const Diagnostics = struct {
    gpa: Allocator,
    messages: std.ArrayList(Message) = .empty,

    pub const Message = struct {
        path: []const u8,
        /// Index into the file's `entries`, if the problem is with one entry.
        entry: ?u32,
        code: Code,
        text: []const u8,
    };

    pub fn add(d: *Diagnostics, path: []const u8, entry: ?u32, code: Code, comptime fmt: []const u8, args: anytype) void {
        const text = std.fmt.allocPrint(d.gpa, fmt, args) catch @panic("out of memory");
        d.messages.append(d.gpa, .{ .path = path, .entry = entry, .code = code, .text = text }) catch @panic("out of memory");
    }

    /// `path: entries[3]: no_match: ...`, one per line.
    pub fn print(d: *const Diagnostics) void {
        for (d.messages.items) |m| {
            if (m.entry) |i| {
                std.debug.print("{s}: entries[{d}]: {t}: {s}\n", .{ m.path, i, m.code, m.text });
            } else {
                std.debug.print("{s}: {t}: {s}\n", .{ m.path, m.code, m.text });
            }
        }
    }
};

// ---------------------------------------------------------------------------
// Loading

/// Loads every `*.json` file in `dirs`, in order and sorted by name within a
/// directory. Problems are added to `diags`; entries with problems are left
/// out.
pub fn load(gpa: Allocator, io: std.Io, dirs: []const []const u8, diags: *Diagnostics) !Semantics {
    var s: Semantics = .{};
    for (dirs) |dir_path| {
        var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
        defer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind == .directory or !std.mem.endsWith(u8, entry.name, ".json")) continue;
            try names.append(gpa, try gpa.dupe(u8, entry.name));
        }
        std.mem.sort([]const u8, names.items, {}, lessThan);
        for (names.items) |name| {
            const path = try std.fs.path.join(gpa, &.{ dir_path, name });
            const bytes = try dir.readFileAlloc(io, name, gpa, .limited(16 << 20));
            const raw = parse(gpa, path, bytes, diags) orelse continue;
            s.add(gpa, path, raw, diags);
        }
    }
    s.checkDuplicates(gpa, diags);
    return s;
}

/// `load`, printing any problems and failing on them, and checking that
/// every entry is of a kind the caller supports.
pub fn loadStrict(gpa: Allocator, io: std.Io, dirs: []const []const u8, supported: []const Kind) !Semantics {
    var diags: Diagnostics = .{ .gpa = gpa };
    const s = try load(gpa, io, dirs, &diags);
    for (s.entries.items) |e| {
        if (std.mem.indexOfScalar(Kind, supported, e.kind()) == null)
            diags.add(s.files.items[e.file].path, e.index, .unsupported_kind, "this tool doesn't support kind {t}", .{e.kind()});
    }
    if (diags.messages.items.len > 0) {
        diags.print();
        return error.InvalidSemantics;
    }
    return s;
}

/// Parses one file. Returns null (and adds to `diags`) if it isn't valid JSON
/// of the right shape.
pub fn parse(gpa: Allocator, path: []const u8, bytes: []const u8, diags: *Diagnostics) ?Raw {
    var scanner = std.json.Scanner.initCompleteInput(gpa, bytes);
    var jd: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&jd);
    const raw = std.json.parseFromTokenSourceLeaky(Raw, gpa, &scanner, .{ .allocate = .alloc_always }) catch |err| {
        diags.add(path, null, .json, "line {d}, column {d}: {t}", .{ jd.getLine(), jd.getColumn(), err });
        return null;
    };
    if (raw.format != format_version) {
        diags.add(path, null, .format, "format {d} isn't supported (expected {d})", .{ raw.format, format_version });
        return null;
    }
    return raw;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const Field = std.meta.FieldEnum(Raw.Entry);

/// The fields each kind requires and allows, besides `kind`.
fn fieldsOf(kind: Kind) struct { required: []const Field, optional: []const Field } {
    return switch (kind) {
        .umbrella, .header_owner => .{ .required = &.{.headers}, .optional = &.{.evidence} },
        .option_field => .{
            .required = &.{ .type, .name, .prefix, .shift, .bits, .evidence },
            .optional = &.{ .suffix, .only, .skip, .values_from },
        },
        .plain_enum => .{ .required = &.{ .type, .evidence }, .optional = &.{} },
        // The constants are the evidence.
        .flags => .{ .required = &.{.type}, .optional = &.{.evidence} },
        // The declaration itself is the evidence; `method` or `function` is
        // checked in `checkValues`.
        .slice => .{ .required = &.{ .pointers, .length, .unit }, .optional = &.{ .method, .function, .role, .evidence } },
        .not_slice => .{ .required = &.{ .length, .reason }, .optional = &.{ .method, .function, .evidence } },
    };
}

fn isSet(e: Raw.Entry, field: Field) bool {
    switch (field) {
        inline else => |f| {
            if (f == .kind) return true;
            return @field(e, @tagName(f)) != null;
        },
    }
}

fn add(s: *Semantics, gpa: Allocator, path: []const u8, raw: Raw, diags: *Diagnostics) void {
    const stem = std.fs.path.stem(path);
    if (!std.mem.eql(u8, stem, raw.framework))
        diags.add(path, null, .framework_name, "framework is \"{s}\", but the file is named {s}", .{ raw.framework, std.fs.path.basename(path) });
    const file: u32 = @intCast(s.files.items.len);
    s.files.append(gpa, .{ .path = path, .framework = raw.framework }) catch @panic("out of memory");

    for (raw.entries, 0..) |e, i_| {
        const i: u32 = @intCast(i_);
        const kind = std.meta.stringToEnum(Kind, e.kind) orelse {
            diags.add(path, i, .unsupported_kind, "unknown kind \"{s}\"", .{e.kind});
            continue;
        };
        const spec = fieldsOf(kind);
        var ok = true;
        for (spec.required) |f| {
            if (isSet(e, f)) continue;
            diags.add(path, i, if (f == .evidence) .missing_evidence else .missing_field, "{t} needs \"{t}\"", .{ kind, f });
            ok = false;
        }
        inline for (comptime std.enums.values(Field)) |f| {
            if (f != .kind and isSet(e, f) and
                std.mem.indexOfScalar(Field, spec.required, f) == null and
                std.mem.indexOfScalar(Field, spec.optional, f) == null)
            {
                diags.add(path, i, .extra_field, "{t} doesn't take \"{t}\"", .{ kind, f });
                ok = false;
            }
        }
        if (!ok) continue;
        if (kind == .slice or kind == .not_slice) {
            if ((e.method == null) == (e.function == null)) {
                diags.add(path, i, .missing_field, "{t} needs one of \"method\" and \"function\"", .{kind});
                continue;
            }
        }
        if (!checkValues(path, i, e, diags)) continue;
        const target: Target = if (e.method) |m| .{ .method = m } else if (e.function) |f| .{ .function = f } else .{ .function = "" };

        const data: Entry.Data = switch (kind) {
            .umbrella => .{ .umbrella = e.headers.? },
            .header_owner => .{ .header_owner = e.headers.? },
            .plain_enum => .{ .plain_enum = e.type.? },
            .flags => .{ .flags = e.type.? },
            .slice => .{ .slice = .{
                .target = target,
                .pointers = e.pointers.?,
                .length = e.length.?,
                .unit = std.meta.stringToEnum(Unit, e.unit.?).?,
                .role = if (e.role) |r| std.meta.stringToEnum(Role, r).? else .count,
            } },
            .not_slice => .{ .not_slice = .{
                .target = target,
                .length = e.length.?,
                .reason = std.meta.stringToEnum(Reason, e.reason.?).?,
            } },
            .option_field => .{ .option_field = .{
                .type = e.type.?,
                .name = e.name.?,
                .prefix = e.prefix.?,
                .suffix = e.suffix orelse "",
                .only = e.only orelse &.{},
                .skip = e.skip orelse &.{},
                .values_from = e.values_from orelse "",
                .shift = @intCast(e.shift.?),
                .bits = @intCast(e.bits.?),
            } },
        };
        s.entries.append(gpa, .{ .file = file, .index = i, .evidence = e.evidence orelse &.{}, .data = data }) catch @panic("out of memory");
    }
}

/// Checks the values that can be checked without the facts.
fn checkValues(path: []const u8, i: u32, e: Raw.Entry, diags: *Diagnostics) bool {
    const n = diags.messages.items.len;
    if (e.headers) |hs| {
        if (hs.len == 0) diags.add(path, i, .bad_value, "\"headers\" is empty", .{});
        for (hs) |h| if (h.len == 0) diags.add(path, i, .bad_value, "empty header name", .{});
    }
    if (e.evidence) |ev| {
        if (ev.len == 0) diags.add(path, i, .missing_evidence, "\"evidence\" is empty", .{});
        for (ev) |x| {
            if (x.header.len == 0) diags.add(path, i, .bad_value, "evidence with an empty header name", .{});
            if (x.symbols.len == 0) diags.add(path, i, .missing_evidence, "evidence for {s} lists no symbols", .{x.header});
        }
    }
    if (e.method) |m| if (!isMethodKey(m))
        diags.add(path, i, .bad_value, "\"{s}\" isn't a method: write -[Class selector] or +[Class selector]", .{m});
    if (e.pointers) |ps| {
        if (ps.len == 0) diags.add(path, i, .bad_value, "\"pointers\" is empty", .{});
        for (ps, 0..) |p, k| {
            if (e.length != null and std.mem.eql(u8, p, e.length.?)) diags.add(path, i, .bad_value, "{s} is both a pointer and the length", .{p});
            for (ps[0..k]) |q| if (std.mem.eql(u8, p, q)) diags.add(path, i, .bad_value, "{s} is listed twice", .{p});
        }
    }
    inline for (.{ .{ "unit", Unit }, .{ "role", Role }, .{ "reason", Reason } }) |f| {
        if (@field(e, f[0])) |v| if (std.meta.stringToEnum(f[1], v) == null)
            diags.add(path, i, .bad_value, "\"" ++ f[0] ++ "\" is {s}; expected one of {s}", .{ v, comptime enumNames(f[1]) });
    }
    inline for (.{ "type", "name", "prefix", "values_from", "function", "length" }) |f| {
        if (@field(e, f)) |v| if (v.len == 0) diags.add(path, i, .bad_value, "\"" ++ f ++ "\" is empty", .{});
    }
    if (e.shift != null and e.bits != null) {
        const shift = e.shift.?;
        const bits = e.bits.?;
        if (bits == 0 or shift >= 64 or shift + bits > 64)
            diags.add(path, i, .bad_value, "bits {d}..{d} aren't within 0..64", .{ shift, shift + bits });
    }
    return diags.messages.items.len == n;
}

fn enumNames(comptime E: type) []const u8 {
    var s: []const u8 = "";
    for (std.meta.fieldNames(E), 0..) |n, i| s = s ++ (if (i == 0) "" else ", ") ++ n;
    return s;
}

/// `-[Class selector]` or `+[Class selector]`.
pub fn isMethodKey(k: []const u8) bool {
    if (k.len < 6 or (k[0] != '-' and k[0] != '+') or k[1] != '[' or k[k.len - 1] != ']') return false;
    const space = std.mem.indexOfScalar(u8, k, ' ') orelse return false;
    return space > 2 and space < k.len - 2;
}

/// Splits `-[Class selector]` into its parts.
pub fn parseMethodKey(k: []const u8) struct { class_method: bool, container: []const u8, selector: []const u8 } {
    const space = std.mem.indexOfScalar(u8, k, ' ').?;
    return .{ .class_method = k[0] == '+', .container = k[2..space], .selector = k[space + 1 .. k.len - 1] };
}

/// The key of a method: `-[NSData getBytes:length:]`.
pub fn methodKey(gpa: Allocator, class_method: bool, container: []const u8, selector: []const u8) []const u8 {
    return std.fmt.allocPrint(gpa, "{s}[{s} {s}]", .{ if (class_method) "+" else "-", container, selector }) catch @panic("out of memory");
}

/// The keys an entry claims; two entries of the same kind can't share one.
fn keys(gpa: Allocator, s: *const Semantics, e: Entry) []const []const u8 {
    return switch (e.data) {
        .umbrella => gpa.dupe([]const u8, &.{s.files.items[e.file].framework}) catch @panic("out of memory"),
        .header_owner => |hs| hs,
        .option_field => |f| gpa.dupe([]const u8, &.{std.fmt.allocPrint(gpa, "{s}.{s}", .{ f.type, f.name }) catch @panic("out of memory")}) catch @panic("out of memory"),
        .plain_enum, .flags => |t| gpa.dupe([]const u8, &.{t}) catch @panic("out of memory"),
        .slice => |sl| gpa.dupe([]const u8, &.{std.fmt.allocPrint(gpa, "{s} {s}", .{ sl.target.key(), sl.length }) catch @panic("out of memory")}) catch @panic("out of memory"),
        .not_slice => |n| gpa.dupe([]const u8, &.{std.fmt.allocPrint(gpa, "{s} {s}", .{ n.target.key(), n.length }) catch @panic("out of memory")}) catch @panic("out of memory"),
    };
}

/// Entries that share keys across kinds: a candidate is either a slice or
/// not.
fn keyKind(k: Kind) Kind {
    return if (k == .not_slice) .slice else k;
}

fn checkDuplicates(s: *const Semantics, gpa: Allocator, diags: *Diagnostics) void {
    var seen: std.StringHashMapUnmanaged(Entry) = .empty;
    for (s.entries.items) |e| {
        for (keys(gpa, s, e)) |k| {
            const full = std.fmt.allocPrint(gpa, "{t} {s}", .{ keyKind(e.kind()), k }) catch @panic("out of memory");
            const gop = seen.getOrPut(gpa, full) catch @panic("out of memory");
            if (gop.found_existing) {
                const first = gop.value_ptr.*;
                diags.add(s.files.items[e.file].path, e.index, .duplicate, "{t} {s} is already in {s}, entries[{d}] ({t})", .{ e.kind(), k, s.files.items[first.file].path, first.index, first.kind() });
            } else gop.value_ptr.* = e;
        }
    }
    // An options type has fields, is a plain enum, or is ordinary flags:
    // one of the three.
    var verdict: std.StringHashMapUnmanaged(Entry) = .empty;
    for (s.entries.items) |e| {
        const t = switch (e.data) {
            .option_field => |f| f.type,
            .plain_enum, .flags => |t| t,
            else => continue,
        };
        const gop = verdict.getOrPut(gpa, t) catch @panic("out of memory");
        if (!gop.found_existing) {
            gop.value_ptr.* = e;
        } else if (gop.value_ptr.kind() != e.kind()) {
            const p = gop.value_ptr.*;
            diags.add(s.files.items[e.file].path, e.index, .conflict, "{s} is {t} here, but {t} in {s}, entries[{d}]", .{ t, e.kind(), p.kind(), s.files.items[p.file].path, p.index });
        }
    }
}

// ---------------------------------------------------------------------------
// Lookups

/// The headers to import for `framework`, if it has an `umbrella` entry.
pub fn umbrella(s: *const Semantics, framework: []const u8) ?[]const []const u8 {
    for (s.entries.items) |e| switch (e.data) {
        .umbrella => |hs| if (std.mem.eql(u8, s.files.items[e.file].framework, framework)) return hs,
        else => {},
    };
    return null;
}

/// The framework that owns the header with include name `header`, if a
/// `header_owner` entry says.
pub fn headerOwner(s: *const Semantics, header: []const u8) ?[]const u8 {
    for (s.entries.items) |e| switch (e.data) {
        .header_owner => |hs| for (hs) |h| {
            if (std.mem.eql(u8, h, header)) return s.files.items[e.file].framework;
        },
        else => {},
    };
    return null;
}

/// The bit fields of options type `c_name`, in file order.
pub fn optionFields(s: *const Semantics, gpa: Allocator, c_name: []const u8) []const OptionField {
    var list: std.ArrayList(OptionField) = .empty;
    for (s.entries.items) |e| switch (e.data) {
        .option_field => |f| if (std.mem.eql(u8, f.type, c_name)) list.append(gpa, f) catch @panic("out of memory"),
        else => {},
    };
    return list.items;
}

/// The slices of a method or function, by key (`-[NSData getBytes:length:]`
/// or `CGPathAddLines`).
pub fn slices(s: *const Semantics, gpa: Allocator, key: []const u8) []const Slice {
    var list: std.ArrayList(Slice) = .empty;
    for (s.entries.items) |e| switch (e.data) {
        .slice => |sl| if (std.mem.eql(u8, sl.target.key(), key)) list.append(gpa, sl) catch @panic("out of memory"),
        else => {},
    };
    return list.items;
}

/// Whether there is a `slice` or `not_slice` entry for this length
/// parameter of this method or function.
pub fn reviewed(s: *const Semantics, key: []const u8, length: []const u8) bool {
    for (s.entries.items) |e| {
        const t: Target, const l = switch (e.data) {
            .slice => |x| .{ x.target, x.length },
            .not_slice => |x| .{ x.target, x.length },
            else => continue,
        };
        if (std.mem.eql(u8, t.key(), key) and std.mem.eql(u8, l, length)) return true;
    }
    return false;
}

pub fn isPlainEnum(s: *const Semantics, c_name: []const u8) bool {
    for (s.entries.items) |e| switch (e.data) {
        .plain_enum => |t| if (std.mem.eql(u8, t, c_name)) return true,
        else => {},
    };
    return false;
}

// ---------------------------------------------------------------------------
// Canonical formatting

/// Writes `raw` in the canonical form: the file's fields on the first line,
/// then one entry per line, keys in a fixed order, empty optional fields
/// left out.
pub fn write(raw: Raw, w: *std.Io.Writer) !void {
    const opts: std.json.Stringify.Options = .{ .emit_null_optional_fields = false };
    try w.writeAll("{");
    if (raw.@"$schema") |schema| {
        try w.writeAll("\"$schema\":");
        try std.json.Stringify.encodeJsonString(schema, .{}, w);
        try w.writeAll(",");
    }
    try w.print("\"format\":{d},\"framework\":", .{raw.format});
    try std.json.Stringify.encodeJsonString(raw.framework, .{}, w);
    try w.writeAll(",\"entries\":[");
    for (raw.entries, 0..) |e, i| {
        try w.writeAll(if (i == 0) "\n" else ",\n");
        try std.json.Stringify.value(normalize(e), opts, w);
    }
    try w.writeAll(if (raw.entries.len == 0) "]}\n" else "\n]}\n");
}

/// Leaves out optional fields that hold their default.
fn normalize(e: Raw.Entry) Raw.Entry {
    var n = e;
    if (n.suffix) |v| if (v.len == 0) {
        n.suffix = null;
    };
    if (n.values_from) |v| if (v.len == 0) {
        n.values_from = null;
    };
    if (n.only) |v| if (v.len == 0) {
        n.only = null;
    };
    if (n.skip) |v| if (v.len == 0) {
        n.skip = null;
    };
    return n;
}

test "load and look up" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diags: Diagnostics = .{ .gpa = a };
    var s: Semantics = .{};
    const bytes =
        \\{"format":1,"framework":"Metal","entries":[
        \\{"kind":"option_field","type":"MTLResourceOptions","name":"storage_mode","prefix":"MTLResourceStorageMode","shift":4,"bits":4,"evidence":[{"header":"Metal/MTLResource.h","symbols":["MTLResourceStorageModeShift"]}]},
        \\{"kind":"plain_enum","type":"MTLThing","evidence":[{"header":"Metal/MTLThing.h","symbols":["MTLThing"]}]},
        \\{"kind":"plain_enum","type":"MTLThing","evidence":[{"header":"Metal/MTLThing.h","symbols":["MTLThing"]}]},
        \\{"kind":"plain_enum","type":"MTLOther","prefix":"x","evidence":[{"header":"Metal/MTLThing.h","symbols":["MTLThing"]}]},
        \\{"kind":"rename"}
        \\]}
    ;
    s.add(a, "semantics/Metal.json", parse(a, "semantics/Metal.json", bytes, &diags).?, &diags);
    s.checkDuplicates(a, &diags);
    try std.testing.expect(s.isPlainEnum("MTLThing"));
    try std.testing.expectEqual(@as(usize, 1), s.optionFields(a, "MTLResourceOptions").len);
    const codes = [_]Code{ .extra_field, .unsupported_kind, .duplicate };
    try std.testing.expectEqual(codes.len, diags.messages.items.len);
    for (codes, diags.messages.items) |c, m| try std.testing.expectEqual(c, m.code);

    var out: std.Io.Writer.Allocating = .init(a);
    const messy =
        \\{ "format": 1, "framework": "Metal", "entries": [
        \\  { "bits": 4, "shift": 4, "kind": "option_field", "suffix": "", "name": "storage_mode",
        \\    "type": "MTLResourceOptions", "prefix": "MTLResourceStorageMode", "skip": [],
        \\    "evidence": [ { "header": "Metal/MTLResource.h", "symbols": [ "MTLResourceStorageModeShift" ] } ] } ] }
    ;
    try write(parse(a, "x.json", messy, &diags).?, &out.writer);
    try std.testing.expectEqualStrings(
        \\{"format":1,"framework":"Metal","entries":[
        \\{"kind":"option_field","type":"MTLResourceOptions","name":"storage_mode","prefix":"MTLResourceStorageMode","shift":4,"bits":4,"evidence":[{"header":"Metal/MTLResource.h","symbols":["MTLResourceStorageModeShift"]}]}
        \\]}
        \\
    , out.written());
}
