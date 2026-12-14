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
    arguments: []const Type = &.{},
    id: u64 = 0,
};

pub const Parameter = struct {
    name: []const u8,
    ty: Type,
    optional: bool = false,
    variadic: bool = false,
    default_value: ?[]const u8 = null,
};

pub const Attribute = struct {
    name: []const u8,
    ty: Type,
    readonly: bool,
    static: bool = false,
};

pub const Operation = struct {
    name: []const u8,
    result: Type,
    parameters: []const Parameter,
    static: bool = false,
    special: ?[]const u8 = null,
};

pub const Constant = struct {
    name: []const u8,
    ty: Type,
    value: []const u8,
};

pub const Constructor = struct {
    parameters: []const Parameter,
};

pub const DictionaryMember = struct {
    name: []const u8,
    ty: Type,
    required: bool,
    default_value: ?[]const u8 = null,
};

pub const Dictionary = struct {
    name: []const u8,
    members: []const DictionaryMember,
    inheritance: ?[]const u8 = null,
    partial: bool = false,
};

pub const Enumeration = struct {
    name: []const u8,
    values: []const []const u8,
};

pub const Typedef = struct { name: []const u8, ty: Type };
pub const Callback = struct { name: []const u8, result: Type, parameters: []const Parameter };
pub const Include = struct { target: []const u8, mixin: []const u8 };

pub const Iterable = struct { key: ?Type = null, value: Type, async: bool = false };

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,
    constant: Constant,
    constructor: Constructor,
    iterable: Iterable,
    maplike: Type,
    setlike: Type,
};

pub const Namespace = struct { name: []const u8, members: []const Member };

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
    inheritance: ?[]const u8 = null,
    partial: bool = false,
    mixin: bool = false,
    id: u64 = 0,
};

pub const Module = struct {
    interfaces: []const Interface,
    dictionaries: []const Dictionary = &.{},
    enumerations: []const Enumeration = &.{},
    typedefs: []const Typedef = &.{},
    callbacks: []const Callback = &.{},
    namespaces: []const Namespace = &.{},
    includes: []const Include = &.{},
};

pub const Error = semantic.Error || error{ OutOfMemory, UnsupportedType };

fn stableId(namespace: []const u8, name: []const u8) u64 {
    var result: u64 = 14695981039346656037;
    for (namespace) |byte| {
        result ^= byte;
        result *%= 1099511628211;
    }
    result ^= 0xff;
    for (name) |byte| {
        result ^= byte;
        result *%= 1099511628211;
    }
    return result;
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
    };
    inline for (names) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return .named;
}

fn lowerType(allocator: std.mem.Allocator, ty: ast.Type) Error!Type {
    if (ty.union_types.len != 0) {
        const members = try allocator.alloc(Type, ty.union_types.len);
        for (ty.union_types, 0..) |member, i| members[i] = try lowerType(allocator, member);
        return .{ .kind = .union_type, .nullable = ty.nullable, .name = ty.name, .arguments = members, .id = stableId("union", ty.name) };
    }
    const arguments = try allocator.alloc(Type, ty.generic_args.len);
    for (ty.generic_args, 0..) |arg, i| arguments[i] = try lowerType(allocator, arg);
    const kind = kindOf(ty.name);
    return .{ .kind = kind, .nullable = ty.nullable, .name = ty.name, .arguments = arguments, .id = stableId(@tagName(kind), ty.name) };
}

fn lowerParameters(allocator: std.mem.Allocator, arguments: []const ast.Argument) Error![]const Parameter {
    const params = try allocator.alloc(Parameter, arguments.len);
    for (arguments, 0..) |arg, i| params[i] = .{
        .name = arg.name,
        .ty = try lowerType(allocator, arg.ty),
        .optional = arg.optional,
        .variadic = arg.variadic,
        .default_value = arg.default_value,
    };
    return params;
}

fn lowerMember(allocator: std.mem.Allocator, member: ast.Member) Error!Member {
    return switch (member) {
        .attribute => |attr| .{ .attribute = .{ .name = attr.name, .ty = try lowerType(allocator, attr.ty), .readonly = attr.readonly, .static = attr.static } },
        .operation => |op| .{ .operation = .{ .name = op.name, .result = try lowerType(allocator, op.result), .parameters = try lowerParameters(allocator, op.arguments), .static = op.static, .special = op.special } },
        .constant => |constant| .{ .constant = .{ .name = constant.name, .ty = try lowerType(allocator, constant.ty), .value = constant.value } },
        .constructor => |constructor| .{ .constructor = .{ .parameters = try lowerParameters(allocator, constructor.arguments) } },
        .iterable => |item| .{ .iterable = .{ .key = if (item.key) |key| try lowerType(allocator, key) else null, .value = try lowerType(allocator, item.value), .async = item.async } },
        .maplike => |ty| .{ .maplike = try lowerType(allocator, ty) },
        .setlike => |ty| .{ .setlike = try lowerType(allocator, ty) },
    };
}

/// Use an arena allocator and retain source bytes while this IR is live.
/// The semantic analyzer runs before lowering; unsupported types are rejected.
pub fn lower(allocator: std.mem.Allocator, doc: ast.Document) Error!Module {
    try semantic.analyze(doc);
    const interfaces = try allocator.alloc(Interface, doc.interfaces.len);
    for (doc.interfaces, 0..) |iface, i| {
        const members = try allocator.alloc(Member, iface.members.len);
        for (iface.members, 0..) |member, j| {
            members[j] = try lowerMember(allocator, member);
        }
        interfaces[i] = .{ .name = iface.name, .members = members, .inheritance = iface.inheritance, .partial = iface.partial, .mixin = iface.mixin, .id = stableId("interface", iface.name) };
    }
    const dictionaries = try allocator.alloc(Dictionary, doc.dictionaries.len);
    for (doc.dictionaries, 0..) |dictionary, i| {
        const members = try allocator.alloc(DictionaryMember, dictionary.members.len);
        for (dictionary.members, 0..) |member, j| members[j] = .{
            .name = member.name,
            .ty = try lowerType(allocator, member.ty),
            .required = member.required,
            .default_value = member.default_value,
        };
        dictionaries[i] = .{ .name = dictionary.name, .members = members, .inheritance = dictionary.inheritance, .partial = dictionary.partial };
    }
    const enumerations = try allocator.alloc(Enumeration, doc.enumerations.len);
    for (doc.enumerations, 0..) |enumeration, i| enumerations[i] = .{ .name = enumeration.name, .values = enumeration.values };
    const typedefs = try allocator.alloc(Typedef, doc.typedefs.len);
    for (doc.typedefs, 0..) |item, i| typedefs[i] = .{ .name = item.name, .ty = try lowerType(allocator, item.ty) };
    const callbacks = try allocator.alloc(Callback, doc.callbacks.len);
    for (doc.callbacks, 0..) |item, i| callbacks[i] = .{ .name = item.name, .result = try lowerType(allocator, item.result), .parameters = try lowerParameters(allocator, item.arguments) };
    const namespaces = try allocator.alloc(Namespace, doc.namespaces.len);
    for (doc.namespaces, 0..) |item, i| {
        const members = try allocator.alloc(Member, item.members.len);
        for (item.members, 0..) |member, j| members[j] = try lowerMember(allocator, member);
        namespaces[i] = .{ .name = item.name, .members = members };
    }
    const includes = try allocator.alloc(Include, doc.includes.len);
    for (doc.includes, 0..) |item, i| includes[i] = .{ .target = item.target, .mixin = item.mixin };
    return .{ .interfaces = interfaces, .dictionaries = dictionaries, .enumerations = enumerations, .typedefs = typedefs, .callbacks = callbacks, .namespaces = namespaces, .includes = includes };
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
    try std.testing.expect(std.mem.indexOf(u8, json, "\"operation\"") != null);
}

test "lower dictionary defaults into IR" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "dictionary Options { long count = 1; }; ");
    const module = try lower(arena.allocator(), doc);
    try std.testing.expectEqualStrings("1", module.dictionaries[0].members[0].default_value.?);
}
