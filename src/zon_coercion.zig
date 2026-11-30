//! Comptime ZON coercion utilities
//!
//! Converts anonymous structs from .zon files to typed structs at comptime.
//! Handles nested struct coercion, tuple-to-slice conversion, and union coercion.
//!
//! Usage:
//!   const MyType = zon.buildStruct(TargetType, zon_data);
//!   const field_val = zon.coerceValue(FieldType, zon_value);

const std = @import("std");

/// Coerce a comptime ZON value to the expected field type.
/// Handles nested struct coercion and tuple-to-slice conversion.
pub fn coerceValue(comptime FieldType: type, comptime data_value: anytype) FieldType {
    const DataType = @TypeOf(data_value);
    const field_info = @typeInfo(FieldType);

    // Handle optional types - unwrap and coerce the child type
    if (field_info == .optional) {
        const ChildType = field_info.optional.child;
        // Check for null
        if (DataType == @TypeOf(null)) {
            return null;
        }
        // Coerce to the child type and wrap in optional
        return coerceValue(ChildType, data_value);
    }

    // Handle slice types
    if (field_info == .pointer) {
        const ptr_info = field_info.pointer;
        if (ptr_info.size == .slice) {
            const ChildType = ptr_info.child;
            const data_info = @typeInfo(DataType);

            // If data is a tuple, convert to slice
            if (data_info == .@"struct" and data_info.@"struct".is_tuple) {
                return tupleToSlice(ChildType, data_value);
            }
        }
    }

    // Handle fixed-size array coercion (tuple to array)
    if (field_info == .array) {
        const arr_info = field_info.array;
        const data_info = @typeInfo(DataType);
        if (data_info == .@"struct" and data_info.@"struct".is_tuple) {
            const tuple_len = data_info.@"struct".field_names.len;
            if (tuple_len != arr_info.len) {
                @compileError(std.fmt.comptimePrint(
                    "Array size mismatch: expected {d} elements, got {d}",
                    .{ arr_info.len, tuple_len },
                ));
            }
            var array: [arr_info.len]arr_info.child = undefined;
            inline for (0..arr_info.len) |i| {
                array[i] = coerceValue(arr_info.child, data_value[i]);
            }
            return array;
        }
    }

    // Handle tagged union coercion from anonymous struct
    // Example: .{ .box = .{ .width = 50, .height = 50 } } -> Shape union
    if (field_info == .@"union") {
        return coerceToUnion(FieldType, data_value);
    }

    // Handle nested struct coercion
    if (field_info == .@"struct" and @typeInfo(DataType) == .@"struct") {
        return buildStruct(FieldType, data_value);
    }

    // Direct assignment for compatible types
    return data_value;
}

/// Coerce a comptime value to a tagged union type.
/// Supports:
/// - Single-field anonymous struct: .{ .box = .{ .width = 50 } } -> Union.box
/// - Enum literal for void payloads: .idle -> State.idle
/// - Payload-matching struct: .{ .width = 50, .height = 50 } -> Container.explicit (if fields match)
fn coerceToUnion(comptime UnionType: type, comptime data_value: anytype) UnionType {
    const DataType = @TypeOf(data_value);
    const data_info = @typeInfo(DataType);
    const union_info = @typeInfo(UnionType).@"union";

    // Case 1: Enum literal for void payload variants
    // Example: .idle -> State.idle (where State = union(enum) { idle, running, ... })
    if (data_info == .enum_literal) {
        const tag_name = @tagName(data_value);

        inline for (union_info.field_names, union_info.field_types) |variant_name, VariantType| {
            if (comptime std.mem.eql(u8, variant_name, tag_name)) {
                // Verify the payload is void
                if (VariantType != void) {
                    @compileError("Cannot use enum literal for union variant '" ++ tag_name ++
                        "' with non-void payload. Use .{ ." ++ tag_name ++ " = ... } syntax instead.");
                }
                return @unionInit(UnionType, tag_name, {});
            }
        }
        @compileError("No union variant named '" ++ tag_name ++ "' in " ++ @typeName(UnionType));
    }

    // Case 2: Anonymous struct - could be variant selector or direct payload
    if (data_info == .@"struct") {
        const data_field_names = data_info.@"struct".field_names;

        // Case 2a: Single-field struct where field name matches a union variant
        // Example: .{ .box = .{ .width = 50, .height = 50 } } -> Shape.box
        if (data_field_names.len == 1) {
            const field_name = data_field_names[0];

            // Check if this field name matches a union variant
            inline for (union_info.field_names, union_info.field_types) |variant_name, VariantType| {
                if (comptime std.mem.eql(u8, variant_name, field_name)) {
                    // This is the variant selector pattern
                    const variant_value = @field(data_value, field_name);
                    const coerced_payload = coerceValue(VariantType, variant_value);
                    return @unionInit(UnionType, field_name, coerced_payload);
                }
            }
        }

        // Case 2b: Multi-field struct that matches a union variant's payload type
        // Example: .{ .width = 400, .height = 300 } -> Container.explicit
        inline for (union_info.field_names, union_info.field_types) |variant_name, VariantType| {
            const payload_info = @typeInfo(VariantType);
            if (payload_info == .@"struct") {
                // Check if data fields are compatible with this payload struct
                if (comptime structFieldsCompatible(DataType, VariantType)) {
                    const coerced_payload = buildStruct(VariantType, data_value);
                    return @unionInit(UnionType, variant_name, coerced_payload);
                }
            }
        }

        @compileError("Cannot coerce struct to union type " ++ @typeName(UnionType) ++
            ". Use .{ .variant_name = payload } syntax or ensure struct fields match a variant's payload.");
    }

    // Case 3: Direct assignment if types match
    if (DataType == UnionType) {
        return data_value;
    }

    @compileError("Cannot coerce " ++ @typeName(DataType) ++ " to union type " ++ @typeName(UnionType) ++
        ". Use .{ .variant_name = payload } or .variant_name (for void payloads).");
}

/// Check if all fields in DataType exist in TargetType (for struct compatibility)
fn structFieldsCompatible(comptime DataType: type, comptime TargetType: type) bool {
    const data_field_names = @typeInfo(DataType).@"struct".field_names;

    // All data fields must exist in target
    for (data_field_names) |name| {
        if (!@hasField(TargetType, name)) return false;
    }

    return data_field_names.len > 0;
}

/// Build a struct from comptime anonymous struct data.
/// Recursively coerces nested fields.
/// Raises compile error for missing required fields (fields without defaults).
pub fn buildStruct(comptime StructType: type, comptime data: anytype) StructType {
    return buildStructWithContext(StructType, data, "struct");
}

/// Build a struct with a custom context string for error messages.
fn buildStructWithContext(comptime StructType: type, comptime data: anytype, comptime context: []const u8) StructType {
    const info = @typeInfo(StructType).@"struct";
    var result: StructType = undefined;

    inline for (info.field_names, info.field_types, info.field_attrs) |name, FieldType, attrs| {
        if (@hasField(@TypeOf(data), name)) {
            const data_value = @field(data, name);
            @field(result, name) = coerceValue(FieldType, data_value);
        } else if (attrs.defaultValue(FieldType)) |default_value| {
            @field(result, name) = default_value;
        } else {
            @compileError("Missing required field '" ++ name ++ "' for " ++ context ++ " '" ++ @typeName(StructType) ++ "'");
        }
    }

    return result;
}

/// Convert a tuple to a slice at comptime.
/// Recursively coerces each element.
pub fn tupleToSlice(comptime ChildType: type, comptime tuple: anytype) []const ChildType {
    const tuple_info = @typeInfo(@TypeOf(tuple)).@"struct";
    const len = tuple_info.field_names.len;

    const array = comptime blk: {
        var arr: [len]ChildType = undefined;
        for (0..len) |i| {
            arr[i] = coerceValue(ChildType, tuple[i]);
        }
        break :blk arr;
    };

    return &array;
}

/// Merge two comptime structs, with overrides taking precedence.
/// Returns a new anonymous struct with all fields from base, plus any
/// fields from overrides (which override base values).
///
/// Example:
///   base = .{ .x = 10, .y = 20, .color = .red }
///   overrides = .{ .color = .blue }
///   result = .{ .x = 10, .y = 20, .color = .blue }
pub fn mergeStructs(comptime base: anytype, comptime overrides: anytype) MergedStructType(@TypeOf(base), @TypeOf(overrides)) {
    const BaseType = @TypeOf(base);
    const OverridesType = @TypeOf(overrides);

    var result: MergedStructType(BaseType, OverridesType) = undefined;

    // Copy all fields from base
    inline for (@typeInfo(BaseType).@"struct".field_names) |name| {
        if (@hasField(OverridesType, name)) {
            @field(result, name) = @field(overrides, name);
        } else {
            @field(result, name) = @field(base, name);
        }
    }

    // Add fields that exist only in overrides (not in base)
    inline for (@typeInfo(OverridesType).@"struct".field_names) |name| {
        if (!@hasField(BaseType, name)) {
            @field(result, name) = @field(overrides, name);
        }
    }

    return result;
}

/// Compute the merged struct type from two struct types.
fn MergedStructType(comptime BaseType: type, comptime OverridesType: type) type {
    const base = @typeInfo(BaseType).@"struct";
    const over = @typeInfo(OverridesType).@"struct";

    comptime var field_count = base.field_names.len;
    inline for (over.field_names) |name| {
        if (!@hasField(BaseType, name)) {
            field_count += 1;
        }
    }

    comptime var field_names: [field_count][]const u8 = undefined;
    comptime var field_types: [field_count]type = undefined;
    comptime var field_attrs: [field_count]std.lang.Type.Struct.FieldAttributes = undefined;
    comptime var i = 0;

    // Base fields keep their position; an override replaces the type.
    inline for (base.field_names, base.field_types) |name, BaseFieldType| {
        const FieldType = if (@hasField(OverridesType, name)) @FieldType(OverridesType, name) else BaseFieldType;
        field_names[i] = name;
        field_types[i] = FieldType;
        field_attrs[i] = .{ .@"align" = @alignOf(FieldType) };
        i += 1;
    }

    inline for (over.field_names, over.field_types) |name, FieldType| {
        if (!@hasField(BaseType, name)) {
            field_names[i] = name;
            field_types[i] = FieldType;
            field_attrs[i] = .{ .@"align" = @alignOf(FieldType) };
            i += 1;
        }
    }

    return @Struct(.auto, null, &field_names, &field_types, &field_attrs);
}

/// Check if a struct type has any fields
pub fn hasFields(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => |info| info.field_names.len > 0,
        .@"union" => |info| info.field_names.len > 0,
        .@"enum" => |info| info.field_names.len > 0,
        .error_set => |info| if (info.error_names) |names| names.len > 0 else false,
        else => @compileError("Expected struct, union, error set or enum type, found '" ++ @typeName(T) ++ "'"),
    };
}
