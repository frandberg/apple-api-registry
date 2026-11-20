//! libclang's numeric kinds (CXCursorKind, CXTypeKind). The facts store them
//! by these names; values are libclang's.

/// Cursor kinds (CXCursorKind). Values verified against libclang 18.
pub const CursorKind = struct {
    pub const struct_decl = 2;
    pub const union_decl = 3;
    pub const enum_decl = 5;
    pub const field_decl = 6;
    pub const enum_constant_decl = 7;
    pub const function_decl = 8;
    pub const var_decl = 9;
    pub const parm_decl = 10;
    pub const objc_interface_decl = 11;
    pub const objc_category_decl = 12;
    pub const objc_protocol_decl = 13;
    pub const objc_property_decl = 14;
    pub const objc_instance_method_decl = 16;
    pub const objc_class_method_decl = 17;
    pub const typedef_decl = 20;
    pub const objc_super_class_ref = 40;
    pub const objc_protocol_ref = 41;
    pub const objc_class_ref = 42;
    pub const type_ref = 43;
    pub const ns_returns_retained = 420;
    pub const ns_returns_not_retained = 421;
    pub const flag_enum = 437;
};

/// Type kinds (CXTypeKind). Values verified against libclang 18.
pub const TypeKind = struct {
    pub const invalid = 0;
    pub const unexposed = 1;
    pub const void_type = 2;
    pub const bool_type = 3;
    pub const char_u = 4;
    pub const uchar = 5;
    pub const char16 = 6;
    pub const char32 = 7;
    pub const ushort = 8;
    pub const uint = 9;
    pub const ulong = 10;
    pub const ulonglong = 11;
    pub const uint128 = 12;
    pub const char_s = 13;
    pub const schar = 14;
    pub const wchar = 15;
    pub const short = 16;
    pub const int = 17;
    pub const long = 18;
    pub const longlong = 19;
    pub const int128 = 20;
    pub const float = 21;
    pub const double = 22;
    pub const longdouble = 23;
    pub const objc_id = 27;
    pub const objc_class = 28;
    pub const objc_sel = 29;
    pub const half = 31;
    pub const float16 = 32;
    pub const complex = 100;
    pub const pointer = 101;
    pub const block_pointer = 102;
    pub const record = 105;
    pub const @"enum" = 106;
    pub const typedef = 107;
    pub const objc_interface = 108;
    pub const objc_object_pointer = 109;
    pub const function_no_proto = 110;
    pub const function_proto = 111;
    pub const constant_array = 112;
    pub const vector = 113;
    pub const incomplete_array = 114;
    pub const elaborated = 119;
    pub const objc_object = 161;
    pub const objc_type_param = 162;
    pub const attributed = 163;
    pub const variable_array = 115;
    pub const dependent_sized_array = 116;
    pub const ext_vector = 176;
    pub const atomic = 177;
};
