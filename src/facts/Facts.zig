//! Everything the bindings are generated from, as extracted from the SDK
//! headers by libclang: declarations in translation-unit order and a table of
//! types that mirrors libclang's type graph (sugar included).
//!
//! Type and declaration fields hold the results of the libclang queries the
//! generator needs, so the generator never talks to libclang itself.

const std = @import("std");

const Facts = @This();

/// Index into `types`. 0 is the invalid type (what libclang returns when a
/// query doesn't apply).
pub const TypeRef = u32;
pub const invalid_type: TypeRef = 0;

pub const Nullability = enum(c_int) { nonnull = 0, nullable = 1, unspecified = 2, invalid = 3, nullable_result = 4, _ };

pub const Type = struct {
    /// libclang's CXTypeKind.
    kind: c_int,
    spelling: []const u8 = "",
    canonical: TypeRef = invalid_type,
    is_const: bool = false,
    is_volatile: bool = false,
    is_restrict: bool = false,
    /// `clang_Type_getSizeOf` / `getAlignOf`; negative values are libclang's error codes.
    size: i64 = -1,
    alignment: i64 = -1,
    /// Attributed and unexposed (macro-qualified) types: the attribute's
    /// nullability and the type it applies to.
    nullability: Nullability = .invalid,
    modified: TypeRef = invalid_type,
    /// Elaborated types (`struct S`): the named type.
    named: TypeRef = invalid_type,
    pointee: TypeRef = invalid_type,
    /// Typedefs: the typedef's name and the underlying type of its declaration.
    typedef_name: []const u8 = "",
    underlying: TypeRef = invalid_type,
    /// Key (USR) of the declaration, for typedefs, records, enums, ObjC
    /// interfaces and type parameters. Empty if there is none.
    decl: []const u8 = "",
    /// ObjC object types (`id<P>`, `NSArray<T> *`'s pointee).
    base: TypeRef = invalid_type,
    protocols: []const []const u8 = &.{},
    type_args: []const TypeRef = &.{},
    /// Arrays, vectors and complex types.
    element: TypeRef = invalid_type,
    count: i64 = -1,
    /// Function types.
    result: TypeRef = invalid_type,
    params: []const TypeRef = &.{},
    variadic: bool = false,
    /// `_Atomic(T)`.
    value: TypeRef = invalid_type,
};

pub const Kind = enum { class, category, protocol, record, @"enum", typedef, function, variable };

pub const Version = struct {
    major: i32 = -1,
    minor: i32 = -1,
    subminor: i32 = -1,
};

pub const Platform = struct {
    name: []const u8,
    introduced: Version = .{},
    deprecated: Version = .{},
    obsoleted: Version = .{},
    unavailable: bool = false,
};

pub const Availability = struct {
    pub const State = enum(c_int) { available = 0, deprecated = 1, not_available = 2, not_accessible = 3, _ };
    state: State = .available,
    /// In libclang's order.
    platforms: []const Platform = &.{},
    always_deprecated: bool = false,
    always_unavailable: bool = false,
};

pub const Loc = struct {
    /// Index into `files`.
    file: u32,
    line: u32,
    column: u32,
};

/// A `-fbounds-safety` annotation on a pointer parameter, as written:
/// `__counted_by(count)`. The SDK's macros expand to nothing in normal
/// builds, so these come from the source text.
pub const Bounds = struct {
    pub const Which = enum { counted_by, sized_by, counted_by_or_null, sized_by_or_null, ended_by };
    kind: Which,
    /// The macro's argument: usually another parameter's name.
    expr: []const u8,
};

pub const Param = struct {
    name: []const u8,
    type: TypeRef,
    bounds: ?Bounds = null,
};

/// Attribute cursor kinds on a declaration (CXCursorKind, 400...), in order.
pub const Attr = c_int;

pub const Method = struct {
    selector: []const u8,
    class_method: bool = false,
    optional: bool = false,
    line: u32 = 0,
    result: TypeRef = invalid_type,
    params: []const Param = &.{},
    variadic: bool = false,
    attrs: []const Attr = &.{},
    /// The Swift error convention when the header sets it: "none" for
    /// `NS_SWIFT_NOTHROW`, else the argument of `swift_error(...)`. Recorded
    /// for methods whose last parameter is a pointer to an object pointer.
    swift_error: []const u8 = "",
    avail: Availability = .{},
};

pub const Field = struct {
    name: []const u8,
    type: TypeRef,
    bitfield: bool = false,
};

pub const EnumConstant = struct {
    name: []const u8,
    /// Exact value: signed for enums with a signed integer type, else unsigned.
    value: i128,
    line: u32 = 0,
    avail: Availability = .{},
};

pub const Storage = enum { none, @"extern", static, other };

pub const Decl = struct {
    kind: Kind,
    /// Unique key: the USR, or for declarations without one `anon:<file>:<line>:<col>`.
    usr: []const u8,
    /// Spelling; empty for anonymous records and enums.
    name: []const u8 = "",
    anonymous: bool = false,
    /// Where the declaration was first seen. Its data comes from the
    /// definition, if there is one.
    loc: Loc,
    def_loc: ?Loc = null,
    /// Records and enums: whether a definition exists.
    defined: bool = true,
    avail: Availability = .{},

    // Classes, categories and protocols.
    /// Class: the superclass. Category: the extended class. (Keys.)
    super: []const u8 = "",
    protocols: []const []const u8 = &.{},
    methods: []const Method = &.{},

    // Records.
    is_union: bool = false,
    /// The declaration's type: records (size/alignment), typedefs, variables.
    type: TypeRef = invalid_type,
    fields: []const Field = &.{},

    // Enums.
    int_type: TypeRef = invalid_type,
    flag_enum: bool = false,
    constants: []const EnumConstant = &.{},

    // Typedefs.
    underlying: TypeRef = invalid_type,

    // Functions.
    result: TypeRef = invalid_type,
    params: []const Param = &.{},
    variadic: bool = false,
    is_inline: bool = false,
    /// The linker symbol, if it isn't the C name with a leading underscore.
    mangled: []const u8 = "",

    // Variables.
    storage: Storage = .none,
    /// Static variables whose initializer evaluates to an integer.
    value: ?i128 = null,
};

pub const File = struct {
    /// Include-style name: `AppKit/NSWindow.h`, `objc/NSObject.h`, or an
    /// absolute path for headers outside the SDK and frameworks.
    name: []const u8,
    /// The innermost `X.framework` the header is in, or empty.
    framework: []const u8 = "",
};

pub const Header = struct {
    format: u32 = 1,
    clang: []const u8 = "",
    sdk: []const u8 = "",
    target: []const u8 = "",
    api_notes: bool = true,
    requested: []const []const u8 = &.{},
    imports: []const []const u8 = &.{},
};

header: Header = .{},
files: []const File = &.{},
/// Top-level declarations in translation-unit order.
decls: []const Decl = &.{},
/// Records and enums referenced from types that aren't top-level declarations
/// (nested and anonymous ones), sorted by key.
nested: []const Decl = &.{},
/// `types[0]` is the invalid type.
types: []const Type = &.{},

/// Key -> declaration, over `decls` and `nested`.
by_key: std.StringHashMapUnmanaged(*const Decl) = .empty,
/// Class key -> its categories, in declaration order.
categories: std.StringHashMapUnmanaged(std.ArrayList(*const Decl)) = .empty,

pub fn index(f: *Facts, gpa: std.mem.Allocator) !void {
    f.by_key = .empty;
    f.categories = .empty;
    for (f.decls) |*d| try f.by_key.put(gpa, d.usr, d);
    for (f.nested) |*d| try f.by_key.put(gpa, d.usr, d);
    for (f.decls) |*d| {
        if (d.kind != .category or d.super.len == 0) continue;
        const gop = try f.categories.getOrPut(gpa, d.super);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(gpa, d);
    }
}

/// The categories of the class with key `class`.
pub fn categoriesOf(f: *const Facts, class: []const u8) []const *const Decl {
    return if (f.categories.get(class)) |list| list.items else &.{};
}

pub fn ty(f: *const Facts, r: TypeRef) *const Type {
    return &f.types[r];
}

pub fn decl(f: *const Facts, key: []const u8) ?*const Decl {
    if (key.len == 0) return null;
    return f.by_key.get(key);
}

/// Looks through attributed, macro-qualified and elaborated sugar, returning
/// the first (outermost) nullability found.
pub fn desugar(f: *const Facts, r_in: TypeRef, nullability: *Nullability) TypeRef {
    const TK = @import("kinds.zig").TypeKind;
    var r = r_in;
    while (true) {
        const t = f.ty(r);
        switch (t.kind) {
            TK.attributed => {
                if (nullability.* == .invalid and t.nullability != .invalid) nullability.* = t.nullability;
                r = t.modified;
            },
            TK.elaborated => r = t.named,
            TK.unexposed => {
                if (t.modified == invalid_type) return r;
                if (nullability.* == .invalid and t.nullability != .invalid) nullability.* = t.nullability;
                r = t.modified;
            },
            else => return r,
        }
    }
}

/// The names a method declared in `container` can be looked up by, most
/// specific first: the container (for a category, its class), its
/// superclasses, and every protocol any of them adopts or extends. Semantics
/// keyed on one of these names (`-[NSData getBytes:length:]`) apply to the
/// method wherever it is declared or inherited.
pub fn ancestry(f: *const Facts, gpa: std.mem.Allocator, container: *const Decl) []const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var protocols: std.ArrayList(*const Decl) = .empty;
    var c: ?*const Decl = if (container.kind == .category) f.decl(container.super) else container;
    var guard: usize = 0;
    while (c) |d| : (c = if (d.kind == .class) f.decl(d.super) else null) {
        guard += 1;
        if (guard > 64) break;
        appendName(gpa, &names, d.name);
        if (d.kind == .protocol) protocols.append(gpa, d) catch @panic("out of memory");
        for (d.protocols) |p| if (f.decl(p)) |pd| protocols.append(gpa, pd) catch @panic("out of memory");
        if (d.kind == .class) for (f.categoriesOf(d.usr)) |cat| {
            for (cat.protocols) |p| if (f.decl(p)) |pd| protocols.append(gpa, pd) catch @panic("out of memory");
        };
    }
    // Breadth first through the protocols' own protocols.
    var i: usize = 0;
    while (i < protocols.items.len and i < 256) : (i += 1) {
        const p = protocols.items[i];
        appendName(gpa, &names, p.name);
        for (p.protocols) |k| if (f.decl(k)) |pd| protocols.append(gpa, pd) catch @panic("out of memory");
    }
    return names.items;
}

fn appendName(gpa: std.mem.Allocator, names: *std.ArrayList([]const u8), name: []const u8) void {
    if (name.len == 0) return;
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    names.append(gpa, name) catch @panic("out of memory");
}
