//! Canonical typed intermediate representation for the currently supported
//! native WebIDL subset. Names borrow the original source, arrays use the
//! caller's arena, and no browser runtime is needed.
const std = @import("std");
const ast = @import("ast.zig");
const semantic = @import("semantic.zig");

pub const Kind = enum {
    any,
    boolean,
    byte,
    octet,
    short,
    unsigned_short,
    long,
    unsigned_long,
    long_long,
    unsigned_long_long,
    float,
    unrestricted_float,
    double,
    unrestricted_double,
    bigint,
    dom_string,
    usv_string,
    byte_string,
    undefined,
    sequence,
    frozen_array,
    observable_array,
    promise,
    record,
    object,
    symbol,
    array_buffer,
    data_view,
    array_buffer_view,
    buffer_source,
    typed_array,
    named,
    union_type,
};

pub const Type = struct {
    kind: Kind,
    nullable: bool,
    name: []const u8 = "",
    /// The source spelling when a typedef was resolved. `name` remains the
    /// canonical target so consumers can emit a usable type, while this field
    /// keeps the alias distinction available to later binding passes.
    reference: ?[]const u8 = null,
    arguments: []const Type = &.{},
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    id: u64 = 0,
    span: ast.Span = .{},
};

pub const Parameter = struct {
    name: []const u8,
    ty: Type,
    optional: bool = false,
    variadic: bool = false,
    default_value: ?[]const u8 = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Attribute = struct {
    name: []const u8,
    ty: Type,
    readonly: bool,
    inherit: bool = false,
    static: bool = false,
    stringifier: bool = false,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Operation = struct {
    name: []const u8,
    result: Type,
    parameters: []const Parameter,
    static: bool = false,
    special: ?[]const u8 = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Constant = struct {
    name: []const u8,
    ty: Type,
    value: []const u8,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Constructor = struct {
    parameters: []const Parameter,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const DictionaryMember = struct {
    name: []const u8,
    ty: Type,
    required: bool,
    default_value: ?[]const u8 = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Dictionary = struct {
    name: []const u8,
    members: []const DictionaryMember,
    /// Stable identity for this declaration's structural metadata. A hand-built
    /// module may leave it at zero; parser-backed lowering always populates it.
    id: u64 = 0,
    inheritance: ?[]const u8 = null,
    partial: bool = false,
    /// Absolute position in the parser's top-level definition manifest.
    /// Null is retained for hand-built IR that has no source manifest.
    source_order: ?usize = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    /// Populated by `lower` for the primary declaration. It contains inherited
    /// members followed by all local partial declarations in source order.
    effective_members: []const DictionaryMember = &.{},
    /// Metadata from every declaration part, retained in source order for
    /// backends that emit one merged declaration.
    effective_extended_attributes: []const ast.ExtendedAttribute = &.{},
    source_spans: []const ast.Span = &.{},
    /// Absolute positions for every declaration part, including a partial
    /// declaration that precedes the primary declaration.
    source_orders: []const usize = &.{},
    materialized: bool = false,
};

pub const Enumeration = struct {
    name: []const u8,
    values: []const []const u8,
    id: u64 = 0,
    source_order: ?usize = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
};

pub const Typedef = struct { name: []const u8, ty: Type, id: u64 = 0, source_order: ?usize = null, extended_attributes: []const ast.ExtendedAttribute = &.{} };
pub const Callback = struct { name: []const u8, result: Type, parameters: []const Parameter, id: u64 = 0, constructor: bool = false, source_order: ?usize = null, extended_attributes: []const ast.ExtendedAttribute = &.{} };
pub const Include = struct { target: []const u8, mixin: []const u8, id: u64 = 0, source_order: ?usize = null };

pub const Iterable = struct {
    key: ?Type = null,
    value: Type,
    async: bool = false,
    parameters: []const Parameter = &.{},
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Maplike = struct {
    key: Type,
    value: Type,
    readonly: bool = false,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Setlike = struct {
    value: Type,
    readonly: bool = false,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    span: ast.Span = .{},
};

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,
    constant: Constant,
    constructor: Constructor,
    iterable: Iterable,
    maplike: Maplike,
    setlike: Setlike,
};

pub const Namespace = struct {
    name: []const u8,
    members: []const Member,
    id: u64 = 0,
    partial: bool = false,
    source_order: ?usize = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    /// Metadata from all partial namespace declarations in source order.
    effective_extended_attributes: []const ast.ExtendedAttribute = &.{},
    source_spans: []const ast.Span = &.{},
    /// Absolute positions for every declaration part in source order.
    source_orders: []const usize = &.{},
    /// The merged member surface of the primary declaration.
    effective_members: []const Member = &.{},
    materialized: bool = false,
};

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
    inheritance: ?[]const u8 = null,
    partial: bool = false,
    mixin: bool = false,
    callback: bool = false,
    /// Absolute position in the parser's top-level definition manifest.
    /// This survives kind-specific lowering arrays and makes source order
    /// auditable by every backend.
    source_order: ?usize = null,
    extended_attributes: []const ast.ExtendedAttribute = &.{},
    id: u64 = 0,
    span: ast.Span = .{},
    /// Populated by `lower` for the primary declaration. It contains inherited
    /// members, local partial members, and included mixin members in stable
    /// source order.
    effective_members: []const Member = &.{},
    /// Metadata from every declaration part, retained in source order for
    /// backends that emit one merged declaration.
    effective_extended_attributes: []const ast.ExtendedAttribute = &.{},
    source_spans: []const ast.Span = &.{},
    /// Absolute positions for every declaration part in source order.
    source_orders: []const usize = &.{},
    materialized: bool = false,
};

/// A top-level declaration in its source order. The kind-specific Module
/// arrays remain available for consumers that want them, while this sequence
/// retains relationships such as an include appearing between declarations.
pub const Definition = union(enum) {
    interface: Interface,
    dictionary: Dictionary,
    enumeration: Enumeration,
    typedef: Typedef,
    callback: Callback,
    namespace: Namespace,
    include: Include,
};

pub const Module = struct {
    interfaces: []const Interface,
    dictionaries: []const Dictionary = &.{},
    enumerations: []const Enumeration = &.{},
    typedefs: []const Typedef = &.{},
    callbacks: []const Callback = &.{},
    namespaces: []const Namespace = &.{},
    includes: []const Include = &.{},
    definitions: []const Definition = &.{},
};

pub const Error = semantic.Error || error{ OutOfMemory, UnsupportedType, InvalidDefinitionSequence, InvalidSourceSpan };

/// A small, deterministic content hash used for IR identities.
///
/// IDs are intentionally derived from the complete structural metadata that
/// identifies a type/declaration, not just its display name. In particular,
/// `Promise<long>` and `Promise<DOMString>`, nullable and non-nullable types,
/// and distinct unions must not collapse to one ID. Length-prefixing every
/// component keeps concatenation boundaries unambiguous while preserving the
/// existing u64 ID API.
const StableHasher = struct {
    value: u64 = 14695981039346656037,

    fn byte(self: *StableHasher, value: u8) void {
        self.value ^= value;
        self.value *%= 1099511628211;
    }

    fn integer(self: *StableHasher, value: u64) void {
        var remaining = value;
        for (0..8) |_| {
            self.byte(@truncate(remaining));
            remaining >>= 8;
        }
    }

    fn bytes(self: *StableHasher, value: []const u8) void {
        self.integer(@intCast(value.len));
        for (value) |item| self.byte(item);
    }

    fn boolean(self: *StableHasher, value: bool) void {
        self.byte(if (value) 1 else 0);
    }

    fn optionalBytes(self: *StableHasher, value: ?[]const u8) void {
        self.boolean(value != null);
        if (value) |item| self.bytes(item);
    }

    fn finish(self: StableHasher) u64 {
        return self.value;
    }
};

fn hashExtendedAttributes(hasher: *StableHasher, attributes: []const ast.ExtendedAttribute) void {
    hasher.integer(@intCast(attributes.len));
    for (attributes) |attribute| {
        hasher.bytes(attribute.name);
        hasher.optionalBytes(attribute.value);
        hasher.integer(@intCast(attribute.arguments.len));
        for (attribute.arguments) |argument| hasher.bytes(argument);
    }
}

fn hashType(hasher: *StableHasher, ty: ast.Type) void {
    hasher.bytes("type");
    hasher.bytes(ty.name);
    hasher.boolean(ty.nullable);
    hasher.integer(@intCast(ty.generic_args.len));
    for (ty.generic_args) |argument| hashType(hasher, argument);
    hasher.integer(@intCast(ty.union_types.len));
    for (ty.union_types) |member| hashType(hasher, member);
    hashExtendedAttributes(hasher, ty.extended_attributes);
}

fn stableTypeId(ty: ast.Type) u64 {
    var hasher = StableHasher{};
    hashType(&hasher, ty);
    return hasher.finish();
}

fn stableInterfaceId(iface: ast.Interface) u64 {
    var hasher = StableHasher{};
    hasher.bytes("interface");
    hasher.bytes(iface.name);
    hasher.optionalBytes(iface.inheritance);
    hasher.boolean(iface.partial);
    hasher.boolean(iface.mixin);
    hasher.boolean(iface.callback);
    hashExtendedAttributes(&hasher, iface.extended_attributes);
    return hasher.finish();
}

fn hashArguments(hasher: *StableHasher, arguments: []const ast.Argument) void {
    hasher.integer(@intCast(arguments.len));
    for (arguments) |argument| {
        hasher.bytes(argument.name);
        hashType(hasher, argument.ty);
        hasher.boolean(argument.optional);
        hasher.boolean(argument.variadic);
        hasher.optionalBytes(argument.default_value);
        hashExtendedAttributes(hasher, argument.extended_attributes);
    }
}

fn stableDictionaryId(dictionary: ast.Dictionary) u64 {
    var hasher = StableHasher{};
    hasher.bytes("dictionary");
    hasher.bytes(dictionary.name);
    hasher.optionalBytes(dictionary.inheritance);
    hasher.boolean(dictionary.partial);
    hashExtendedAttributes(&hasher, dictionary.extended_attributes);
    hasher.integer(@intCast(dictionary.members.len));
    for (dictionary.members) |member| {
        hasher.bytes(member.name);
        hashType(&hasher, member.ty);
        hasher.boolean(member.required);
        hasher.optionalBytes(member.default_value);
        hashExtendedAttributes(&hasher, member.extended_attributes);
    }
    return hasher.finish();
}

fn stableEnumerationId(enumeration: ast.Enum) u64 {
    var hasher = StableHasher{};
    hasher.bytes("enum");
    hasher.bytes(enumeration.name);
    hasher.integer(@intCast(enumeration.values.len));
    for (enumeration.values) |value| hasher.bytes(value);
    hashExtendedAttributes(&hasher, enumeration.extended_attributes);
    return hasher.finish();
}

fn stableTypedefId(item: ast.Typedef) u64 {
    var hasher = StableHasher{};
    hasher.bytes("typedef");
    hasher.bytes(item.name);
    hashType(&hasher, item.ty);
    hashExtendedAttributes(&hasher, item.extended_attributes);
    return hasher.finish();
}

fn stableCallbackId(item: ast.Callback) u64 {
    var hasher = StableHasher{};
    hasher.bytes("callback");
    hasher.bytes(item.name);
    hashType(&hasher, item.result);
    hashArguments(&hasher, item.arguments);
    hasher.boolean(item.constructor);
    hashExtendedAttributes(&hasher, item.extended_attributes);
    return hasher.finish();
}

fn stableNamespaceId(item: ast.Namespace) u64 {
    var hasher = StableHasher{};
    hasher.bytes("namespace");
    hasher.bytes(item.name);
    hasher.boolean(item.partial);
    hashExtendedAttributes(&hasher, item.extended_attributes);
    return hasher.finish();
}

fn stableIncludeId(item: ast.Include) u64 {
    var hasher = StableHasher{};
    hasher.bytes("include");
    hasher.bytes(item.target);
    hasher.bytes(item.mixin);
    return hasher.finish();
}

fn kindOf(name: []const u8) Kind {
    const names = .{
        .{ "any", Kind.any },
        .{ "boolean", Kind.boolean },
        .{ "byte", Kind.byte },
        .{ "octet", Kind.octet },
        .{ "short", Kind.short },
        .{ "unsigned short", Kind.unsigned_short },
        .{ "long", Kind.long },
        .{ "unsigned long", Kind.unsigned_long },
        .{ "long long", Kind.long_long },
        .{ "unsigned long long", Kind.unsigned_long_long },
        .{ "float", Kind.float },
        .{ "unrestricted float", Kind.unrestricted_float },
        .{ "double", Kind.double },
        .{ "unrestricted double", Kind.unrestricted_double },
        .{ "bigint", Kind.bigint },
        .{ "DOMString", Kind.dom_string },
        .{ "USVString", Kind.usv_string },
        .{ "ByteString", Kind.byte_string },
        .{ "undefined", Kind.undefined },
        .{ "sequence", Kind.sequence },
        .{ "FrozenArray", Kind.frozen_array },
        .{ "ObservableArray", Kind.observable_array },
        .{ "Promise", Kind.promise },
        .{ "record", Kind.record },
        .{ "object", Kind.object },
        .{ "symbol", Kind.symbol },
        .{ "ArrayBuffer", Kind.array_buffer },
        .{ "DataView", Kind.data_view },
        .{ "ArrayBufferView", Kind.array_buffer_view },
        .{ "BufferSource", Kind.buffer_source },
        .{ "Int8Array", Kind.typed_array },
        .{ "Int16Array", Kind.typed_array },
        .{ "Int32Array", Kind.typed_array },
        .{ "Uint8Array", Kind.typed_array },
        .{ "Uint8ClampedArray", Kind.typed_array },
        .{ "Uint16Array", Kind.typed_array },
        .{ "Uint32Array", Kind.typed_array },
        .{ "Float32Array", Kind.typed_array },
        .{ "Float64Array", Kind.typed_array },
        .{ "BigInt64Array", Kind.typed_array },
        .{ "BigUint64Array", Kind.typed_array },
        .{ "Float16Array", Kind.typed_array },
        .{ "SharedArrayBuffer", Kind.typed_array },
    };
    inline for (names) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return .named;
}

fn typedefIndex(typedefs: []const ast.Typedef, name: []const u8) ?usize {
    for (typedefs, 0..) |item, index| if (std.mem.eql(u8, item.name, name)) return index;
    return null;
}

fn lowerTypeResolved(
    allocator: std.mem.Allocator,
    ty: ast.Type,
    typedefs: []const ast.Typedef,
    resolving: []u8,
) Error!Type {
    if (ty.union_types.len != 0) {
        const members = try allocator.alloc(Type, ty.union_types.len);
        for (ty.union_types, 0..) |member, i| members[i] = try lowerTypeResolved(allocator, member, typedefs, resolving);
        return .{ .kind = .union_type, .nullable = ty.nullable, .name = ty.name, .arguments = members, .extended_attributes = ty.extended_attributes, .id = stableTypeId(ty), .span = ty.span };
    }
    const arguments = try allocator.alloc(Type, ty.generic_args.len);
    for (ty.generic_args, 0..) |arg, i| arguments[i] = try lowerTypeResolved(allocator, arg, typedefs, resolving);
    const kind = kindOf(ty.name);
    if (kind == .named) {
        if (typedefIndex(typedefs, ty.name)) |index| {
            if (resolving[index] != 0) return error.TypedefCycle;
            resolving[index] = 1;
            defer resolving[index] = 0;
            var resolved = try lowerTypeResolved(allocator, typedefs[index].ty, typedefs, resolving);
            resolved.nullable = resolved.nullable or ty.nullable;
            resolved.extended_attributes = ty.extended_attributes;
            resolved.reference = ty.name;
            resolved.id = stableTypeId(ty);
            resolved.span = ty.span;
            return resolved;
        }
    }
    return .{ .kind = kind, .nullable = ty.nullable, .name = ty.name, .arguments = arguments, .extended_attributes = ty.extended_attributes, .id = stableTypeId(ty), .span = ty.span };
}

/// Resolve typedefs with a path-local state vector. A depth limit is not
/// sufficient here: a long acyclic alias chain must be accepted, while a
/// cycle hidden below a generic or union must be rejected at the exact edge.
fn lowerType(allocator: std.mem.Allocator, ty: ast.Type, typedefs: []const ast.Typedef) Error!Type {
    const resolving = try allocator.alloc(u8, typedefs.len);
    defer allocator.free(resolving);
    @memset(resolving, 0);
    return lowerTypeResolved(allocator, ty, typedefs, resolving);
}

fn lowerParameters(allocator: std.mem.Allocator, arguments: []const ast.Argument, typedefs: []const ast.Typedef) Error![]const Parameter {
    const params = try allocator.alloc(Parameter, arguments.len);
    for (arguments, 0..) |arg, i| params[i] = .{
        .name = arg.name,
        .ty = try lowerType(allocator, arg.ty, typedefs),
        .optional = arg.optional,
        .variadic = arg.variadic,
        .default_value = arg.default_value,
        .extended_attributes = arg.extended_attributes,
        .span = arg.span,
    };
    return params;
}

fn lowerMember(allocator: std.mem.Allocator, member: ast.Member, typedefs: []const ast.Typedef) Error!Member {
    return switch (member) {
        .attribute => |attr| .{ .attribute = .{ .name = attr.name, .ty = try lowerType(allocator, attr.ty, typedefs), .readonly = attr.readonly, .inherit = attr.inherit, .static = attr.static, .stringifier = attr.stringifier, .extended_attributes = attr.extended_attributes, .span = attr.span } },
        .operation => |op| .{ .operation = .{ .name = op.name, .result = try lowerType(allocator, op.result, typedefs), .parameters = try lowerParameters(allocator, op.arguments, typedefs), .static = op.static, .special = op.special, .extended_attributes = op.extended_attributes, .span = op.span } },
        .constant => |constant| .{ .constant = .{ .name = constant.name, .ty = try lowerType(allocator, constant.ty, typedefs), .value = constant.value, .extended_attributes = constant.extended_attributes, .span = constant.span } },
        .constructor => |constructor| .{ .constructor = .{ .parameters = try lowerParameters(allocator, constructor.arguments, typedefs), .extended_attributes = constructor.extended_attributes, .span = constructor.span } },
        .iterable => |item| .{ .iterable = .{ .key = if (item.key) |key| try lowerType(allocator, key, typedefs) else null, .value = try lowerType(allocator, item.value, typedefs), .async = item.async, .parameters = try lowerParameters(allocator, item.arguments, typedefs), .extended_attributes = item.extended_attributes, .span = item.span } },
        .maplike => |item| .{ .maplike = .{ .key = try lowerType(allocator, item.key, typedefs), .value = try lowerType(allocator, item.value, typedefs), .readonly = item.readonly, .extended_attributes = item.extended_attributes, .span = item.span } },
        .setlike => |item| .{ .setlike = .{ .value = try lowerType(allocator, item.value, typedefs), .readonly = item.readonly, .extended_attributes = item.extended_attributes, .span = item.span } },
    };
}

fn interfaceIndex(interfaces: []const Interface, name: []const u8) ?usize {
    for (interfaces, 0..) |item, index| if (std.mem.eql(u8, item.name, name)) return index;
    return null;
}

fn primaryInterfaceIndex(interfaces: []const Interface, name: []const u8) ?usize {
    for (interfaces, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name) and !item.partial) return index;
    }
    return interfaceIndex(interfaces, name);
}

fn primaryDictionaryIndex(dictionaries: []const Dictionary, name: []const u8) ?usize {
    for (dictionaries, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name) and !item.partial) return index;
    }
    for (dictionaries, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name)) return index;
    }
    return null;
}

fn appendInterfaceMembers(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(Member),
    interfaces: []Interface,
    includes: []const Include,
    index: usize,
    states: []u8,
    declaration_order: []const ast.Definition,
) Error!void {
    if (states[index] == 1) return error.InheritanceCycle;
    if (states[index] == 2) {
        try out.appendSlice(allocator, interfaces[index].effective_members);
        return;
    }
    states[index] = 1;
    const name = interfaces[index].name;
    const primary = primaryInterfaceIndex(interfaces, name) orelse return error.UnknownInheritance;

    if (interfaces[primary].inheritance) |parent_name| {
        const parent = interfaceIndex(interfaces, parent_name) orelse return error.UnknownInheritance;
        const parent_primary = primaryInterfaceIndex(interfaces, interfaces[parent].name) orelse return error.UnknownInheritance;
        try appendInterfaceMembers(allocator, out, interfaces, includes, parent_primary, states, declaration_order);
    }

    if (declaration_order.len != 0) {
        var interface_occurrence: usize = 0;
        for (declaration_order) |definition| switch (definition) {
            .interface => |part| {
                if (!std.mem.eql(u8, part.name, name)) continue;
                const part_index = interfacePartIndex(interfaces, name, interface_occurrence) orelse return error.UnknownInheritance;
                try out.appendSlice(allocator, interfaces[part_index].members);
                interface_occurrence += 1;
            },
            .include => |include| {
                if (interfaces[primary].mixin or !std.mem.eql(u8, include.target, name)) continue;
                const mixin = primaryInterfaceIndex(interfaces, include.mixin) orelse return error.UnknownMixin;
                if (!interfaces[mixin].mixin) return error.InvalidIncludesTarget;
                for (interfaces) |part| {
                    if (std.mem.eql(u8, part.name, include.mixin)) try out.appendSlice(allocator, part.members);
                }
            },
            else => {},
        };
    } else {
        for (interfaces) |part| {
            if (std.mem.eql(u8, part.name, name)) try out.appendSlice(allocator, part.members);
        }
        if (!interfaces[primary].mixin) {
            for (includes) |include| {
                if (!std.mem.eql(u8, include.target, name)) continue;
                const mixin = primaryInterfaceIndex(interfaces, include.mixin) orelse return error.UnknownMixin;
                if (!interfaces[mixin].mixin) return error.InvalidIncludesTarget;
                for (interfaces) |part| {
                    if (std.mem.eql(u8, part.name, include.mixin)) try out.appendSlice(allocator, part.members);
                }
            }
        }
    }

    interfaces[primary].effective_members = try out.toOwnedSlice(allocator);
    interfaces[primary].materialized = true;
    states[primary] = 2;
}

fn interfacePartIndex(interfaces: []const Interface, name: []const u8, occurrence: usize) ?usize {
    var seen: usize = 0;
    for (interfaces, 0..) |item, index| {
        if (!std.mem.eql(u8, item.name, name)) continue;
        if (seen == occurrence) return index;
        seen += 1;
    }
    return null;
}

fn materializeInterfaces(allocator: std.mem.Allocator, interfaces: []Interface, includes: []const Include, declaration_order: []const ast.Definition) Error!void {
    const states = try allocator.alloc(u8, interfaces.len);
    @memset(states, 0);
    defer allocator.free(states);

    for (interfaces, 0..) |item, index| {
        if (item.partial) continue;
        var members: std.ArrayList(Member) = .empty;
        try appendInterfaceMembers(allocator, &members, interfaces, includes, index, states, declaration_order);
    }
}

fn appendDictionaryMembers(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(DictionaryMember),
    dictionaries: []Dictionary,
    index: usize,
    states: []u8,
    declaration_order: []const ast.Definition,
) Error!void {
    if (states[index] == 1) return error.InvalidDictionaryInheritanceCycle;
    if (states[index] == 2) {
        try out.appendSlice(allocator, dictionaries[index].effective_members);
        return;
    }
    states[index] = 1;
    const name = dictionaries[index].name;
    const primary = primaryDictionaryIndex(dictionaries, name) orelse return error.UnknownInheritance;
    if (dictionaries[primary].inheritance) |parent_name| {
        const parent = primaryDictionaryIndex(dictionaries, parent_name) orelse return error.UnknownInheritance;
        try appendDictionaryMembers(allocator, out, dictionaries, parent, states, declaration_order);
    }
    if (declaration_order.len != 0) {
        var occurrence: usize = 0;
        for (declaration_order) |definition| switch (definition) {
            .dictionary => |part| {
                if (!std.mem.eql(u8, part.name, name)) continue;
                const part_index = dictionaryPartIndex(dictionaries, name, occurrence) orelse return error.UnknownInheritance;
                try out.appendSlice(allocator, dictionaries[part_index].members);
                occurrence += 1;
            },
            else => {},
        };
    } else {
        for (dictionaries) |part| {
            if (std.mem.eql(u8, part.name, name)) try out.appendSlice(allocator, part.members);
        }
    }
    dictionaries[primary].effective_members = try out.toOwnedSlice(allocator);
    dictionaries[primary].materialized = true;
    states[primary] = 2;
}

fn dictionaryPartIndex(dictionaries: []const Dictionary, name: []const u8, occurrence: usize) ?usize {
    var seen: usize = 0;
    for (dictionaries, 0..) |item, index| {
        if (!std.mem.eql(u8, item.name, name)) continue;
        if (seen == occurrence) return index;
        seen += 1;
    }
    return null;
}

fn materializeDictionaries(allocator: std.mem.Allocator, dictionaries: []Dictionary, declaration_order: []const ast.Definition) Error!void {
    const states = try allocator.alloc(u8, dictionaries.len);
    @memset(states, 0);
    defer allocator.free(states);
    for (dictionaries, 0..) |item, index| {
        if (item.partial) continue;
        var members: std.ArrayList(DictionaryMember) = .empty;
        try appendDictionaryMembers(allocator, &members, dictionaries, index, states, declaration_order);
    }
}

fn namespacePartIndex(namespaces: []const Namespace, name: []const u8, occurrence: usize) ?usize {
    var seen: usize = 0;
    for (namespaces, 0..) |item, index| {
        if (!std.mem.eql(u8, item.name, name)) continue;
        if (seen == occurrence) return index;
        seen += 1;
    }
    return null;
}

fn materializeNamespaces(allocator: std.mem.Allocator, namespaces: []Namespace, declaration_order: []const ast.Definition) Error!void {
    for (namespaces, 0..) |item, index| {
        if (item.partial) continue;
        var members: std.ArrayList(Member) = .empty;
        if (declaration_order.len != 0) {
            var occurrence: usize = 0;
            for (declaration_order) |definition| switch (definition) {
                .namespace => |part| {
                    if (!std.mem.eql(u8, part.name, item.name)) continue;
                    const part_index = namespacePartIndex(namespaces, item.name, occurrence) orelse return error.UnknownInheritance;
                    try members.appendSlice(allocator, namespaces[part_index].members);
                    occurrence += 1;
                },
                else => {},
            };
        } else {
            for (namespaces) |part| {
                if (std.mem.eql(u8, part.name, item.name)) try members.appendSlice(allocator, part.members);
            }
        }
        namespaces[index].effective_members = try members.toOwnedSlice(allocator);
        namespaces[index].materialized = true;
    }
}

const DeclarationMetadata = struct {
    extended_attributes: []const ast.ExtendedAttribute,
    spans: []const ast.Span,
    source_orders: []const usize,
};

fn collectInterfaceMetadata(allocator: std.mem.Allocator, declarations: []const ast.Interface, name: []const u8, declaration_order: []const ast.Definition) Error!DeclarationMetadata {
    var attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    errdefer attributes.deinit(allocator);
    var spans: std.ArrayList(ast.Span) = .empty;
    errdefer spans.deinit(allocator);
    var orders: std.ArrayList(usize) = .empty;
    errdefer orders.deinit(allocator);
    var kind_index: usize = 0;
    for (declaration_order, 0..) |definition, source_order| switch (definition) {
        .interface => |declaration| {
            defer kind_index += 1;
            if (!std.mem.eql(u8, declaration.name, name)) continue;
            const item = declarations[kind_index];
            if (!std.mem.eql(u8, item.name, name)) return error.InvalidDefinitionSequence;
            try attributes.appendSlice(allocator, item.extended_attributes);
            try spans.append(allocator, item.span);
            try orders.append(allocator, source_order);
        },
        else => {},
    };
    if (declaration_order.len == 0) {
        for (declarations) |declaration| {
            if (!std.mem.eql(u8, declaration.name, name)) continue;
            try attributes.appendSlice(allocator, declaration.extended_attributes);
            try spans.append(allocator, declaration.span);
        }
    }
    const owned_attributes = try attributes.toOwnedSlice(allocator);
    errdefer allocator.free(owned_attributes);
    const owned_spans = try spans.toOwnedSlice(allocator);
    errdefer allocator.free(owned_spans);
    const owned_orders = try orders.toOwnedSlice(allocator);
    return .{
        .extended_attributes = owned_attributes,
        .spans = owned_spans,
        .source_orders = owned_orders,
    };
}

fn collectDictionaryMetadata(allocator: std.mem.Allocator, declarations: []const ast.Dictionary, name: []const u8, declaration_order: []const ast.Definition) Error!DeclarationMetadata {
    var attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    errdefer attributes.deinit(allocator);
    var orders: std.ArrayList(usize) = .empty;
    errdefer orders.deinit(allocator);
    var kind_index: usize = 0;
    for (declaration_order, 0..) |definition, source_order| switch (definition) {
        .dictionary => |declaration| {
            defer kind_index += 1;
            if (!std.mem.eql(u8, declaration.name, name)) continue;
            const item = declarations[kind_index];
            if (!std.mem.eql(u8, item.name, name)) return error.InvalidDefinitionSequence;
            try attributes.appendSlice(allocator, item.extended_attributes);
            try orders.append(allocator, source_order);
        },
        else => {},
    };
    if (declaration_order.len == 0) {
        for (declarations) |declaration| {
            if (std.mem.eql(u8, declaration.name, name)) {
                try attributes.appendSlice(allocator, declaration.extended_attributes);
            }
        }
    }
    const owned_attributes = try attributes.toOwnedSlice(allocator);
    errdefer allocator.free(owned_attributes);
    const owned_orders = try orders.toOwnedSlice(allocator);
    return .{ .extended_attributes = owned_attributes, .spans = &.{}, .source_orders = owned_orders };
}

fn collectNamespaceMetadata(allocator: std.mem.Allocator, declarations: []const ast.Namespace, name: []const u8, declaration_order: []const ast.Definition) Error!DeclarationMetadata {
    var attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    errdefer attributes.deinit(allocator);
    var orders: std.ArrayList(usize) = .empty;
    errdefer orders.deinit(allocator);
    var kind_index: usize = 0;
    for (declaration_order, 0..) |definition, source_order| switch (definition) {
        .namespace => |declaration| {
            defer kind_index += 1;
            if (!std.mem.eql(u8, declaration.name, name)) continue;
            const item = declarations[kind_index];
            if (!std.mem.eql(u8, item.name, name)) return error.InvalidDefinitionSequence;
            try attributes.appendSlice(allocator, item.extended_attributes);
            try orders.append(allocator, source_order);
        },
        else => {},
    };
    if (declaration_order.len == 0) {
        for (declarations) |declaration| {
            if (std.mem.eql(u8, declaration.name, name)) {
                try attributes.appendSlice(allocator, declaration.extended_attributes);
            }
        }
    }
    const owned_attributes = try attributes.toOwnedSlice(allocator);
    errdefer allocator.free(owned_attributes);
    const owned_orders = try orders.toOwnedSlice(allocator);
    return .{ .extended_attributes = owned_attributes, .spans = &.{}, .source_orders = owned_orders };
}

/// The parser keeps both typed declaration arrays and a source-order manifest.
/// Lowering by kind counters is only sound when those two views are exact
/// copies. Validate the relationship before allocating the canonical graph so
/// a hand-built or stale AST cannot silently attach one declaration's source
/// metadata to another declaration.
fn validateDefinitionSequence(doc: ast.Document) Error!void {
    if (doc.definitions.len == 0) return;
    const expected = doc.interfaces.len + doc.dictionaries.len + doc.enumerations.len +
        doc.typedefs.len + doc.callbacks.len + doc.namespaces.len + doc.includes.len;
    if (doc.definitions.len != expected) return error.InvalidDefinitionSequence;

    var interface_index: usize = 0;
    var dictionary_index: usize = 0;
    var enumeration_index: usize = 0;
    var typedef_index: usize = 0;
    var callback_index: usize = 0;
    var namespace_index: usize = 0;
    var include_index: usize = 0;
    for (doc.definitions) |definition| switch (definition) {
        .interface => |item| {
            if (interface_index >= doc.interfaces.len or !std.meta.eql(item, doc.interfaces[interface_index])) return error.InvalidDefinitionSequence;
            interface_index += 1;
        },
        .dictionary => |item| {
            if (dictionary_index >= doc.dictionaries.len or !std.meta.eql(item, doc.dictionaries[dictionary_index])) return error.InvalidDefinitionSequence;
            dictionary_index += 1;
        },
        .enumeration => |item| {
            if (enumeration_index >= doc.enumerations.len or !std.meta.eql(item, doc.enumerations[enumeration_index])) return error.InvalidDefinitionSequence;
            enumeration_index += 1;
        },
        .typedef => |item| {
            if (typedef_index >= doc.typedefs.len or !std.meta.eql(item, doc.typedefs[typedef_index])) return error.InvalidDefinitionSequence;
            typedef_index += 1;
        },
        .callback => |item| {
            if (callback_index >= doc.callbacks.len or !std.meta.eql(item, doc.callbacks[callback_index])) return error.InvalidDefinitionSequence;
            callback_index += 1;
        },
        .namespace => |item| {
            if (namespace_index >= doc.namespaces.len or !std.meta.eql(item, doc.namespaces[namespace_index])) return error.InvalidDefinitionSequence;
            namespace_index += 1;
        },
        .include => |item| {
            if (include_index >= doc.includes.len or !std.meta.eql(item, doc.includes[include_index])) return error.InvalidDefinitionSequence;
            include_index += 1;
        },
    };
}

fn validateSpan(span: ast.Span) Error!void {
    // Source locations are retained by the lowered graph and consumed by
    // diagnostics. Reject impossible metadata before any canonical nodes are
    // allocated so a malformed hand-built AST cannot poison later passes.
    // Some parser productions currently provide a start-only span and retain
    // `end == 0` as the compatibility sentinel. Validate ordering whenever an
    // end offset is actually present.
    if (span.end != 0 and span.end < span.start) return error.InvalidSourceSpan;
    // Zero is the intentional sentinel for nodes without parser-backed
    // coordinates (for example hand-built AST fixtures). Once an offset is
    // present, line and column must be populated as well.
    if ((span.start != 0 or span.end != 0) and (span.line == 0 or span.column == 0)) return error.InvalidSourceSpan;
}

fn validateExtendedAttributeSpans(attributes: []const ast.ExtendedAttribute) Error!void {
    for (attributes) |attribute| try validateSpan(attribute.span);
}

fn validateTypeSpans(ty: ast.Type) Error!void {
    try validateSpan(ty.span);
    try validateExtendedAttributeSpans(ty.extended_attributes);
    for (ty.generic_args) |argument| try validateTypeSpans(argument);
    for (ty.union_types) |member| try validateTypeSpans(member);
}

fn validateArgumentSpans(argument: ast.Argument) Error!void {
    try validateSpan(argument.span);
    try validateTypeSpans(argument.ty);
    try validateExtendedAttributeSpans(argument.extended_attributes);
}

fn validateMemberSpans(member: ast.Member) Error!void {
    switch (member) {
        .attribute => |item| {
            try validateSpan(item.span);
            try validateTypeSpans(item.ty);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .operation => |item| {
            try validateSpan(item.span);
            try validateTypeSpans(item.result);
            try validateExtendedAttributeSpans(item.extended_attributes);
            for (item.arguments) |argument| try validateArgumentSpans(argument);
        },
        .constant => |item| {
            try validateSpan(item.span);
            try validateTypeSpans(item.ty);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .constructor => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
            for (item.arguments) |argument| try validateArgumentSpans(argument);
        },
        .iterable => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
            if (item.key) |key| try validateTypeSpans(key);
            try validateTypeSpans(item.value);
            for (item.arguments) |argument| try validateArgumentSpans(argument);
        },
        .maplike => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
            try validateTypeSpans(item.key);
            try validateTypeSpans(item.value);
        },
        .setlike => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
            try validateTypeSpans(item.value);
        },
    }
}

fn validateSourceMetadata(doc: ast.Document) Error!void {
    for (doc.interfaces) |item| {
        try validateSpan(item.span);
        try validateExtendedAttributeSpans(item.extended_attributes);
        for (item.members) |member| try validateMemberSpans(member);
    }
    for (doc.dictionaries) |item| {
        try validateSpan(item.span);
        try validateExtendedAttributeSpans(item.extended_attributes);
        for (item.members) |member| {
            try validateSpan(member.span);
            try validateTypeSpans(member.ty);
            try validateExtendedAttributeSpans(member.extended_attributes);
        }
    }
    for (doc.enumerations) |item| try validateExtendedAttributeSpans(item.extended_attributes);
    for (doc.typedefs) |item| {
        try validateSpan(item.span);
        try validateTypeSpans(item.ty);
        try validateExtendedAttributeSpans(item.extended_attributes);
    }
    for (doc.callbacks) |item| {
        try validateSpan(item.span);
        try validateTypeSpans(item.result);
        try validateExtendedAttributeSpans(item.extended_attributes);
        for (item.arguments) |argument| try validateArgumentSpans(argument);
    }
    for (doc.namespaces) |item| {
        try validateSpan(item.span);
        try validateExtendedAttributeSpans(item.extended_attributes);
        for (item.members) |member| try validateMemberSpans(member);
    }
    for (doc.includes) |item| try validateSpan(item.span);
}

/// Use an arena allocator and retain source bytes while this IR is live.
/// The semantic analyzer runs before lowering; unsupported types are rejected.
pub fn lower(allocator: std.mem.Allocator, doc: ast.Document) Error!Module {
    try semantic.analyze(doc);
    try validateSourceMetadata(doc);
    try validateDefinitionSequence(doc);
    const interfaces = try allocator.alloc(Interface, doc.interfaces.len);
    for (doc.interfaces, 0..) |iface, i| {
        const members = try allocator.alloc(Member, iface.members.len);
        for (iface.members, 0..) |member, j| {
            members[j] = try lowerMember(allocator, member, doc.typedefs);
        }
        interfaces[i] = .{ .name = iface.name, .members = members, .inheritance = iface.inheritance, .partial = iface.partial, .mixin = iface.mixin, .callback = iface.callback, .extended_attributes = iface.extended_attributes, .id = stableInterfaceId(iface), .span = iface.span };
    }
    const dictionaries = try allocator.alloc(Dictionary, doc.dictionaries.len);
    for (doc.dictionaries, 0..) |dictionary, i| {
        const members = try allocator.alloc(DictionaryMember, dictionary.members.len);
        for (dictionary.members, 0..) |member, j| members[j] = .{
            .name = member.name,
            .ty = try lowerType(allocator, member.ty, doc.typedefs),
            .required = member.required,
            .default_value = member.default_value,
            .extended_attributes = member.extended_attributes,
            .span = member.span,
        };
        dictionaries[i] = .{ .name = dictionary.name, .members = members, .id = stableDictionaryId(dictionary), .inheritance = dictionary.inheritance, .partial = dictionary.partial, .extended_attributes = dictionary.extended_attributes };
    }
    const enumerations = try allocator.alloc(Enumeration, doc.enumerations.len);
    for (doc.enumerations, 0..) |enumeration, i| enumerations[i] = .{ .name = enumeration.name, .values = enumeration.values, .id = stableEnumerationId(enumeration), .extended_attributes = enumeration.extended_attributes };
    const typedefs = try allocator.alloc(Typedef, doc.typedefs.len);
    for (doc.typedefs, 0..) |item, i| typedefs[i] = .{ .name = item.name, .ty = try lowerType(allocator, item.ty, doc.typedefs), .id = stableTypedefId(item), .extended_attributes = item.extended_attributes };
    const callbacks = try allocator.alloc(Callback, doc.callbacks.len);
    for (doc.callbacks, 0..) |item, i| callbacks[i] = .{ .name = item.name, .result = try lowerType(allocator, item.result, doc.typedefs), .parameters = try lowerParameters(allocator, item.arguments, doc.typedefs), .id = stableCallbackId(item), .constructor = item.constructor, .extended_attributes = item.extended_attributes };
    const namespaces = try allocator.alloc(Namespace, doc.namespaces.len);
    for (doc.namespaces, 0..) |item, i| {
        const members = try allocator.alloc(Member, item.members.len);
        for (item.members, 0..) |member, j| members[j] = try lowerMember(allocator, member, doc.typedefs);
        namespaces[i] = .{ .name = item.name, .members = members, .id = stableNamespaceId(item), .partial = item.partial, .extended_attributes = item.extended_attributes };
    }
    const includes = try allocator.alloc(Include, doc.includes.len);
    for (doc.includes, 0..) |item, i| includes[i] = .{ .target = item.target, .mixin = item.mixin, .id = stableIncludeId(item) };

    // The parser's top-level manifest is authoritative. Preserve its absolute
    // positions on every lowered node so consumers cannot accidentally infer
    // source order from the kind-specific storage arrays.
    if (doc.definitions.len != 0) {
        var interface_index: usize = 0;
        var dictionary_index: usize = 0;
        var enumeration_index: usize = 0;
        var typedef_index: usize = 0;
        var callback_index: usize = 0;
        var namespace_index: usize = 0;
        var include_index: usize = 0;
        for (doc.definitions, 0..) |definition, source_order| switch (definition) {
            .interface => {
                interfaces[interface_index].source_order = source_order;
                interface_index += 1;
            },
            .dictionary => {
                dictionaries[dictionary_index].source_order = source_order;
                dictionary_index += 1;
            },
            .enumeration => {
                enumerations[enumeration_index].source_order = source_order;
                enumeration_index += 1;
            },
            .typedef => {
                typedefs[typedef_index].source_order = source_order;
                typedef_index += 1;
            },
            .callback => {
                callbacks[callback_index].source_order = source_order;
                callback_index += 1;
            },
            .namespace => {
                namespaces[namespace_index].source_order = source_order;
                namespace_index += 1;
            },
            .include => {
                includes[include_index].source_order = source_order;
                include_index += 1;
            },
        };
    }

    try materializeInterfaces(allocator, interfaces, includes, doc.definitions);
    try materializeDictionaries(allocator, dictionaries, doc.definitions);
    try materializeNamespaces(allocator, namespaces, doc.definitions);

    // A backend emits one declaration for a group of partial declarations.
    // Keep the complete metadata set attached to that primary IR node instead
    // of silently dropping attributes from later parts.
    for (interfaces) |*item| {
        if (item.partial) continue;
        const metadata = try collectInterfaceMetadata(allocator, doc.interfaces, item.name, doc.definitions);
        item.effective_extended_attributes = metadata.extended_attributes;
        item.source_spans = metadata.spans;
        item.source_orders = metadata.source_orders;
    }
    for (dictionaries) |*item| {
        if (item.partial) continue;
        const metadata = try collectDictionaryMetadata(allocator, doc.dictionaries, item.name, doc.definitions);
        item.effective_extended_attributes = metadata.extended_attributes;
        item.source_spans = metadata.spans;
        item.source_orders = metadata.source_orders;
    }
    for (namespaces, 0..) |*item, index| {
        if (item.partial) continue;
        var already_primary = false;
        for (namespaces[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, item.name) and !previous.partial) {
                already_primary = true;
                break;
            }
        }
        if (already_primary) continue;
        const metadata = try collectNamespaceMetadata(allocator, doc.namespaces, item.name, doc.definitions);
        item.effective_extended_attributes = metadata.extended_attributes;
        item.source_spans = metadata.spans;
        item.source_orders = metadata.source_orders;
    }

    const definition_count = if (doc.definitions.len != 0)
        doc.definitions.len
    else
        interfaces.len + dictionaries.len + enumerations.len + typedefs.len + callbacks.len + namespaces.len + includes.len;
    const definitions = try allocator.alloc(Definition, definition_count);
    if (doc.definitions.len != 0) {
        var interface_index: usize = 0;
        var dictionary_index: usize = 0;
        var enumeration_index: usize = 0;
        var typedef_index: usize = 0;
        var callback_index: usize = 0;
        var namespace_index: usize = 0;
        var include_index: usize = 0;
        for (doc.definitions, 0..) |definition, i| {
            definitions[i] = switch (definition) {
                .interface => .{ .interface = interfaces[interface_index] },
                .dictionary => .{ .dictionary = dictionaries[dictionary_index] },
                .enumeration => .{ .enumeration = enumerations[enumeration_index] },
                .typedef => .{ .typedef = typedefs[typedef_index] },
                .callback => .{ .callback = callbacks[callback_index] },
                .namespace => .{ .namespace = namespaces[namespace_index] },
                .include => .{ .include = includes[include_index] },
            };
            switch (definition) {
                .interface => interface_index += 1,
                .dictionary => dictionary_index += 1,
                .enumeration => enumeration_index += 1,
                .typedef => typedef_index += 1,
                .callback => callback_index += 1,
                .namespace => namespace_index += 1,
                .include => include_index += 1,
            }
        }
    } else {
        var i: usize = 0;
        for (interfaces) |item| {
            definitions[i] = .{ .interface = item };
            i += 1;
        }
        for (dictionaries) |item| {
            definitions[i] = .{ .dictionary = item };
            i += 1;
        }
        for (enumerations) |item| {
            definitions[i] = .{ .enumeration = item };
            i += 1;
        }
        for (typedefs) |item| {
            definitions[i] = .{ .typedef = item };
            i += 1;
        }
        for (callbacks) |item| {
            definitions[i] = .{ .callback = item };
            i += 1;
        }
        for (namespaces) |item| {
            definitions[i] = .{ .namespace = item };
            i += 1;
        }
        for (includes) |item| {
            definitions[i] = .{ .include = item };
            i += 1;
        }
    }
    return .{ .interfaces = interfaces, .dictionaries = dictionaries, .enumerations = enumerations, .typedefs = typedefs, .callbacks = callbacks, .namespaces = namespaces, .includes = includes, .definitions = definitions };
}

fn jsonString(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) !void {
    try out.append(allocator, '"');
    for (value) |byte| switch (byte) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        else => try out.append(allocator, byte),
    };
    try out.append(allocator, '"');
}

fn jsonType(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ty: Type) !void {
    try out.appendSlice(allocator, "{\"kind\":");
    try jsonString(out, allocator, @tagName(ty.kind));
    try out.appendSlice(allocator, ",\"name\":");
    try jsonString(out, allocator, ty.name);
    try out.appendSlice(allocator, ",\"nullable\":");
    try out.appendSlice(allocator, if (ty.nullable) "true}" else "false}");
}

/// Serialize the complete validated IR in declaration order. Zig's JSON
/// serializer follows the public struct field order, so this representation is
/// deterministic while retaining metadata that declaration-only backends need.
/// Caller owns the returned buffer.
pub fn toJson(allocator: std.mem.Allocator, module: Module) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, module, .{});
}

test "lower primitive signatures into typed IR" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "interface X { long add(long a, long b); };");
    const result = try lower(arena.allocator(), doc);
    try std.testing.expectEqual(@as(usize, 1), result.interfaces.len);
    try std.testing.expectEqual(Kind.long, result.interfaces[0].members[0].operation.result.kind);
    try std.testing.expectEqual(Kind.long, result.interfaces[0].members[0].operation.parameters[1].ty.kind);
}

test "lower bigint as a first-class canonical primitive" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface Values { bigint echo(bigint value); attribute bigint current; };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const members = module.interfaces[0].members;
    try std.testing.expectEqual(Kind.bigint, members[0].operation.result.kind);
    try std.testing.expectEqual(Kind.bigint, members[0].operation.parameters[0].ty.kind);
    try std.testing.expectEqual(Kind.bigint, members[1].attribute.ty.kind);

    const json = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"bigint\"") != null);
}

test "serialize IR deterministically" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "enum E { \"a\" }; interface X { long f(); };");
    const module = try lower(arena.allocator(), doc);
    const json = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(json);
    const second = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(json, second);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"interfaces\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"enumerations\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"definitions\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"operation\"") != null);
}

test "lower preserves mixed declaration order, inheritance, and includes" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source =
        "interface Child : Parent {}; " ++
        "enum Color { \"red\" }; " ++
        "interface Parent {}; " ++
        "interface mixin Extras { attribute DOMString label; }; " ++
        "Child includes Extras; " ++
        "dictionary Base {}; " ++
        "dictionary Options : Base { long count; }; " ++
        "typedef long Number; " ++
        "callback Done = undefined(); " ++
        "namespace Util { undefined ping(); };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));

    try std.testing.expectEqual(@as(usize, 10), module.definitions.len);
    try std.testing.expectEqualStrings("Child", module.definitions[0].interface.name);
    try std.testing.expectEqualStrings("Parent", module.definitions[2].interface.name);
    try std.testing.expectEqualStrings("Extras", module.definitions[3].interface.name);
    try std.testing.expectEqualStrings("Parent", module.definitions[0].interface.inheritance.?);
    try std.testing.expectEqualStrings("Child", module.definitions[4].include.target);
    try std.testing.expectEqualStrings("Extras", module.definitions[4].include.mixin);
    try std.testing.expectEqualStrings("Base", module.definitions[6].dictionary.inheritance.?);
    try std.testing.expectEqualStrings("Util", module.definitions[9].namespace.name);
    try std.testing.expectEqual(@as(?usize, 0), module.definitions[0].interface.source_order);
    try std.testing.expectEqual(@as(?usize, 4), module.definitions[4].include.source_order);
    try std.testing.expectEqual(@as(?usize, 9), module.definitions[9].namespace.source_order);
    try std.testing.expectEqual(@as(?usize, 6), module.dictionaries[1].source_order);

    const json = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(json);
    const definitions_start = std.mem.indexOf(u8, json, "\"definitions\"").?;
    const ordered_json = json[definitions_start..];
    const child_position = std.mem.indexOf(u8, ordered_json, "{\"interface\"").?;
    const color_position = std.mem.indexOf(u8, ordered_json, "{\"enumeration\"").?;
    const include_position = std.mem.indexOf(u8, ordered_json, "{\"include\"").?;
    try std.testing.expect(child_position < color_position);
    try std.testing.expect(color_position < include_position);

    const repeated = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(repeated);
    try std.testing.expectEqualStrings(json, repeated);
}

test "materialize inheritance includes and dictionary members without losing source metadata" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "interface Parent { long parent(); }; " ++
        "interface mixin Extra { attribute DOMString label; }; " ++
        "interface Child : Parent { long child(); }; Child includes Extra; " ++
        "dictionary Base { long base; }; dictionary Options : Base { DOMString name; };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));

    const child = module.interfaces[2];
    try std.testing.expect(child.materialized);
    try std.testing.expectEqual(@as(usize, 3), child.effective_members.len);
    try std.testing.expectEqualStrings("parent", child.effective_members[0].operation.name);
    try std.testing.expectEqualStrings("child", child.effective_members[1].operation.name);
    try std.testing.expectEqualStrings("label", child.effective_members[2].attribute.name);
    try std.testing.expect(child.effective_members[0].operation.result.span.start < child.effective_members[1].operation.result.span.start);

    const options = module.dictionaries[1];
    try std.testing.expect(options.materialized);
    try std.testing.expectEqual(@as(usize, 2), options.effective_members.len);
    try std.testing.expectEqualStrings("base", options.effective_members[0].name);
    try std.testing.expectEqualStrings("name", options.effective_members[1].name);
}

test "lower propagates colliding declaration names" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const doc = try parser.parseDocument(arena.allocator(), "interface Same {}; dictionary Same {}; ");
    try std.testing.expectError(error.DuplicateDefinition, lower(arena.allocator(), doc));
}

test "lower rejects a stale source definition manifest before graph materialization" {
    const interfaces = [_]ast.Interface{.{ .name = "Actual", .members = &.{} }};
    const definitions = [_]ast.Definition{.{ .interface = .{ .name = "Stale", .members = &.{} } }};
    const doc = ast.Document{
        .interfaces = &interfaces,
        .definitions = &definitions,
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, lower(std.testing.allocator, doc));
}

test "lower dictionary defaults into IR" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "dictionary Options { long count = 1; }; ");
    const module = try lower(arena.allocator(), doc);
    try std.testing.expectEqualStrings("1", module.dictionaries[0].members[0].default_value.?);
}

test "stable type IDs include generic, nullable, union, and attribute metadata" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source =
        "interface Types { " ++
        "readonly attribute Promise<long> longPromise; " ++
        "readonly attribute Promise<DOMString> stringPromise; " ++
        "attribute long nullableLong; " ++
        "attribute long? nullableLongValue; " ++
        "attribute (long or DOMString) firstUnion; " ++
        "attribute (boolean or DOMString) secondUnion; " ++
        "attribute ArrayBufferView plainView; " ++
        "attribute [AllowShared] ArrayBufferView sharedView; " ++
        "};";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const members = module.interfaces[0].members;

    const long_promise = members[0].attribute.ty.id;
    const string_promise = members[1].attribute.ty.id;
    const non_nullable = members[2].attribute.ty.id;
    const nullable = members[3].attribute.ty.id;
    const first_union = members[4].attribute.ty.id;
    const second_union = members[5].attribute.ty.id;
    const unqualified_view = members[6].attribute.ty.id;
    const shared_view = members[7].attribute.ty.id;

    try std.testing.expect(long_promise != string_promise);
    try std.testing.expect(non_nullable != nullable);
    try std.testing.expect(first_union != second_union);
    try std.testing.expect(unqualified_view != shared_view);

    const repeated = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    for (members, repeated.interfaces[0].members) |left, right| switch (left) {
        .attribute => |attribute| try std.testing.expectEqual(attribute.ty.id, right.attribute.ty.id),
        else => unreachable,
    };
    try std.testing.expectEqual(module.interfaces[0].id, repeated.interfaces[0].id);
}

test "stable interface IDs include declaration metadata" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plain = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface X {};"));
    const inherited = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface Base {}; interface X : Base {};"));
    try std.testing.expect(plain.interfaces[0].id != inherited.interfaces[1].id);
}

test "stable IDs cover every lowered top-level declaration kind" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "interface mixin Extra {}; interface Host {}; Host includes Extra; " ++
        "dictionary Options {}; enum State { \"on\" }; typedef long Count; " ++
        "callback Done = undefined(); namespace Tools {};";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));

    try std.testing.expect(module.interfaces[0].id != 0);
    try std.testing.expect(module.interfaces[1].id != 0);
    try std.testing.expect(module.dictionaries[0].id != 0);
    try std.testing.expect(module.enumerations[0].id != 0);
    try std.testing.expect(module.typedefs[0].id != 0);
    try std.testing.expect(module.callbacks[0].id != 0);
    try std.testing.expect(module.namespaces[0].id != 0);
    try std.testing.expect(module.includes[0].id != 0);

    var changed_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer changed_arena.deinit();
    const changed = try lower(changed_arena.allocator(), try parser.parseDocument(
        changed_arena.allocator(),
        "interface mixin Extra {}; interface Host {}; Host includes Extra; " ++
            "dictionary Options {}; enum State { \"off\" }; typedef long Count; " ++
            "callback Done = undefined(); namespace Tools {};",
    ));
    try std.testing.expect(module.enumerations[0].id != changed.enumerations[0].id);
}

test "lower and serialize source spans deterministically" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source = "interface Box {\n  attribute sequence<long> values;\n};";
    const doc = try parser.parseDocument(arena.allocator(), source);
    const module = try lower(arena.allocator(), doc);
    const attribute = module.interfaces[0].members[0].attribute;
    const type_start = std.mem.indexOf(u8, source, "sequence").?;
    const argument_start = std.mem.indexOf(u8, source, "long").?;

    try std.testing.expectEqual(type_start, attribute.ty.span.start);
    try std.testing.expectEqual(@as(usize, 2), attribute.ty.span.line);
    try std.testing.expectEqual(@as(usize, 13), attribute.ty.span.column);
    try std.testing.expectEqual(argument_start, attribute.ty.arguments[0].span.start);

    const json = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(json);
    const repeated = try toJson(std.testing.allocator, module);
    defer std.testing.allocator.free(repeated);
    try std.testing.expectEqualStrings(json, repeated);
    const span_fragment = try std.fmt.allocPrint(std.testing.allocator, "\"span\":{{\"start\":{d}", .{type_start});
    defer std.testing.allocator.free(span_fragment);
    try std.testing.expect(std.mem.indexOf(u8, json, span_fragment) != null);
}

test "resolve typedef chains and generic references into canonical IR kinds" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const doc = try parser.parseDocument(
        arena.allocator(),
        "typedef sequence<long> Numbers; typedef Numbers Alias; " ++
            "typedef Promise<DOMString> Pending; interface X { attribute Alias values; Pending load(); };",
    );
    const module = try lower(arena.allocator(), doc);
    const members = module.interfaces[0].members;
    try std.testing.expectEqual(Kind.sequence, members[0].attribute.ty.kind);
    try std.testing.expectEqual(Kind.long, members[0].attribute.ty.arguments[0].kind);
    try std.testing.expectEqual(Kind.promise, members[1].operation.result.kind);
    try std.testing.expectEqual(Kind.dom_string, members[1].operation.result.arguments[0].kind);
    try std.testing.expectEqual(@as(usize, 1), module.typedefs[1].ty.arguments.len);
    try std.testing.expectEqualStrings("Alias", members[0].attribute.ty.reference.?);
}

test "materialize includes and partials in top-level source order" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source =
        "interface mixin Extra { long from_mixin(); }; " ++
        "interface Host { long first(); }; " ++
        "Host includes Extra; " ++
        "partial interface Host { long last(); };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const members = module.interfaces[1].effective_members;
    try std.testing.expectEqual(@as(usize, 3), members.len);
    try std.testing.expectEqualStrings("first", members[0].operation.name);
    try std.testing.expectEqualStrings("from_mixin", members[1].operation.name);
    try std.testing.expectEqualStrings("last", members[2].operation.name);
}

test "materialize retains every interface declaration span" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface X { long first(); }; partial interface X { long second(); };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const primary = module.interfaces[0];
    try std.testing.expectEqual(@as(usize, 2), primary.source_spans.len);
    try std.testing.expectEqual(@as(usize, 2), primary.effective_members.len);
}

test "lower preserves callback constructor and typedef reference distinctions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const module = try lower(arena.allocator(), try parser.parseDocument(
        arena.allocator(),
        "typedef DOMString Alias; callback constructor Maker = Alias (Alias value);",
    ));
    try std.testing.expect(module.callbacks[0].constructor);
    try std.testing.expectEqualStrings("Alias", module.callbacks[0].result.reference.?);
    try std.testing.expectEqualStrings("Alias", module.callbacks[0].parameters[0].ty.reference.?);
}

test "lower retains callbacks, namespaces, and declaration order after resolution" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source =
        "typedef DOMString Name; namespace Tools { Name ping(Name value); }; " ++
        "callback Handler = undefined(Name value); interface Host { Handler register(Handler value); };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    try std.testing.expectEqual(@as(usize, 4), module.definitions.len);
    try std.testing.expectEqualStrings("Name", module.definitions[0].typedef.name);
    try std.testing.expectEqualStrings("Tools", module.definitions[1].namespace.name);
    try std.testing.expectEqualStrings("Handler", module.definitions[2].callback.name);
    try std.testing.expectEqualStrings("Host", module.definitions[3].interface.name);
    try std.testing.expectEqual(Kind.dom_string, module.namespaces[0].members[0].operation.result.kind);
    try std.testing.expectEqual(Kind.named, module.interfaces[0].members[0].operation.result.kind);
}

test "materialize partial namespaces and dictionaries in source order" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const source =
        "namespace Tools { undefined first(); }; " ++
        "dictionary Options { long first; }; " ++
        "partial namespace Tools { undefined second(); }; " ++
        "dictionary Other {}; " ++
        "partial dictionary Options { long second; };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));

    try std.testing.expect(module.namespaces[0].materialized);
    try std.testing.expectEqual(@as(usize, 2), module.namespaces[0].effective_members.len);
    try std.testing.expectEqualStrings("first", module.namespaces[0].effective_members[0].operation.name);
    try std.testing.expectEqualStrings("second", module.namespaces[0].effective_members[1].operation.name);

    try std.testing.expect(module.dictionaries[0].materialized);
    try std.testing.expectEqual(@as(usize, 2), module.dictionaries[0].effective_members.len);
    try std.testing.expectEqualStrings("first", module.dictionaries[0].effective_members[0].name);
    try std.testing.expectEqualStrings("second", module.dictionaries[0].effective_members[1].name);
}

test "retain absolute source orders for every merged declaration part" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "[Exposed=Window] partial interface X { long before(); }; " ++
        "enum E { \"value\" }; " ++
        "[SecureContext] interface X { long after(); }; " ++
        "partial dictionary Options { long first; }; " ++
        "dictionary Options { long second; }; " ++
        "partial namespace Tools { undefined one(); }; " ++
        "namespace Tools { undefined two(); };";
    const module = try lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));

    const primary_interface = module.interfaces[1];
    try std.testing.expectEqualSlices(usize, &[_]usize{ 0, 2 }, primary_interface.source_orders);
    try std.testing.expectEqual(@as(usize, 2), primary_interface.source_order.?);
    try std.testing.expectEqualStrings("Exposed", primary_interface.effective_extended_attributes[0].name);
    try std.testing.expectEqualStrings("SecureContext", primary_interface.effective_extended_attributes[1].name);

    try std.testing.expectEqualSlices(usize, &[_]usize{ 3, 4 }, module.dictionaries[1].source_orders);
    try std.testing.expectEqualSlices(usize, &[_]usize{ 5, 6 }, module.namespaces[1].source_orders);
}

test "reject impossible source spans before lowering the graph" {
    const interfaces = [_]ast.Interface{.{
        .name = "Broken",
        .members = &.{},
        .span = .{ .start = 8, .end = 7, .line = 1, .column = 9 },
    }};
    const doc = ast.Document{ .interfaces = &interfaces };
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, doc));
}

test "reject impossible top-level declaration spans before canonical lowering" {
    const broken = ast.Span{ .start = 8, .end = 7, .line = 1, .column = 1 };

    const dictionaries = [_]ast.Dictionary{.{ .name = "Options", .members = &.{}, .span = broken }};
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, .{ .dictionaries = &dictionaries }));

    const typedefs = [_]ast.Typedef{.{ .name = "Count", .ty = .{ .name = "long" }, .span = broken }};
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, .{ .typedefs = &typedefs }));

    const callbacks = [_]ast.Callback{.{ .name = "Done", .result = .{ .name = "undefined" }, .arguments = &.{}, .span = broken }};
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, .{ .callbacks = &callbacks }));

    const namespaces = [_]ast.Namespace{.{ .name = "Tools", .members = &.{}, .span = broken }};
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, .{ .namespaces = &namespaces }));

    const interfaces = [_]ast.Interface{
        .{ .name = "Host", .members = &.{} },
        .{ .name = "Extra", .members = &.{}, .mixin = true },
    };
    const includes = [_]ast.Include{.{ .target = "Host", .mixin = "Extra", .span = broken }};
    try std.testing.expectError(error.InvalidSourceSpan, lower(std.testing.allocator, .{ .interfaces = &interfaces, .includes = &includes }));
}

test "lowerType releases typedef resolution state" {
    const typedefs = [_]ast.Typedef{.{
        .name = "Alias",
        .ty = .{ .name = "long" },
    }};
    const lowered = try lowerType(std.testing.allocator, .{ .name = "Alias" }, &typedefs);
    try std.testing.expectEqual(Kind.long, lowered.kind);
    try std.testing.expectEqualStrings("Alias", lowered.reference.?);
}

fn metadataCollectionFailureScenario(allocator: std.mem.Allocator) !void {
    const attributes = [_]ast.ExtendedAttribute{.{ .name = "Exposed", .value = "Window" }};
    const interface = ast.Interface{
        .name = "Host",
        .members = &.{},
        .extended_attributes = &attributes,
        .span = .{ .start = 1, .end = 10, .line = 1, .column = 1 },
    };
    const interfaces = [_]ast.Interface{interface};
    const interface_definitions = [_]ast.Definition{.{ .interface = interface }};
    const interface_metadata = try collectInterfaceMetadata(allocator, &interfaces, "Host", &interface_definitions);
    defer allocator.free(interface_metadata.extended_attributes);
    defer allocator.free(interface_metadata.spans);
    defer allocator.free(interface_metadata.source_orders);

    const dictionary = ast.Dictionary{ .name = "Options", .members = &.{}, .extended_attributes = &attributes };
    const dictionaries = [_]ast.Dictionary{dictionary};
    const dictionary_definitions = [_]ast.Definition{.{ .dictionary = dictionary }};
    const dictionary_metadata = try collectDictionaryMetadata(allocator, &dictionaries, "Options", &dictionary_definitions);
    defer allocator.free(dictionary_metadata.extended_attributes);
    defer allocator.free(dictionary_metadata.source_orders);

    const namespace = ast.Namespace{ .name = "Tools", .members = &.{}, .extended_attributes = &attributes };
    const namespaces = [_]ast.Namespace{namespace};
    const namespace_definitions = [_]ast.Definition{.{ .namespace = namespace }};
    const namespace_metadata = try collectNamespaceMetadata(allocator, &namespaces, "Tools", &namespace_definitions);
    defer allocator.free(namespace_metadata.extended_attributes);
    defer allocator.free(namespace_metadata.source_orders);
}

test "metadata collection releases transferred slices on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, metadataCollectionFailureScenario, .{});
}
