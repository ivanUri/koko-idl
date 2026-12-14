//! Canonical typed intermediate representation for the currently supported
//! native WebIDL subset. Names borrow the original source, arrays use the
//! caller's arena, and no browser runtime is needed.
const std = @import("std");
const ast = @import("ast.zig");
const semantic = @import("semantic.zig");

pub const Kind = enum {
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
    double,
    dom_string,
    usv_string,
    byte_string,
    undefined,
    sequence,
    frozen_array,
    observable_array,
    promise,
    record,
    named,
    union_type,
};

pub const Type = struct {
    kind: Kind,
    nullable: bool,
    name: []const u8 = "",
    arguments: []const Type = &.{},
};

pub const Parameter = struct {
    name: []const u8,
    ty: Type,
};

pub const Attribute = struct {
    name: []const u8,
    ty: Type,
    readonly: bool,
};

pub const Operation = struct {
    name: []const u8,
    result: Type,
    parameters: []const Parameter,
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
};

pub const Dictionary = struct {
    name: []const u8,
    members: []const DictionaryMember,
};

pub const Enumeration = struct {
    name: []const u8,
    values: []const []const u8,
};

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,
    constant: Constant,
    constructor: Constructor,
};

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
};

pub const Module = struct {
    interfaces: []const Interface,
    dictionaries: []const Dictionary = &.{},
    enumerations: []const Enumeration = &.{},
};

pub const Error = semantic.Error || error{ OutOfMemory, UnsupportedType };

fn kindOf(name: []const u8) Kind {
    const names = .{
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
        .{ "double", Kind.double },
        .{ "DOMString", Kind.dom_string },
        .{ "USVString", Kind.usv_string },
        .{ "ByteString", Kind.byte_string },
        .{ "undefined", Kind.undefined },
        .{ "sequence", Kind.sequence },
        .{ "FrozenArray", Kind.frozen_array },
        .{ "ObservableArray", Kind.observable_array },
        .{ "Promise", Kind.promise },
        .{ "record", Kind.record },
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
        return .{ .kind = .union_type, .nullable = ty.nullable, .name = ty.name, .arguments = members };
    }
    const arguments = try allocator.alloc(Type, ty.generic_args.len);
    for (ty.generic_args, 0..) |arg, i| arguments[i] = try lowerType(allocator, arg);
    return .{ .kind = kindOf(ty.name), .nullable = ty.nullable, .name = ty.name, .arguments = arguments };
}

/// Use an arena allocator and retain source bytes while this IR is live.
/// The semantic analyzer runs before lowering; unsupported types are rejected.
pub fn lower(allocator: std.mem.Allocator, doc: ast.Document) Error!Module {
    try semantic.analyze(doc);
    const interfaces = try allocator.alloc(Interface, doc.interfaces.len);
    for (doc.interfaces, 0..) |iface, i| {
        const members = try allocator.alloc(Member, iface.members.len);
        for (iface.members, 0..) |member, j| {
            members[j] = switch (member) {
                .attribute => |attr| .{ .attribute = .{
                    .name = attr.name,
                    .ty = try lowerType(allocator, attr.ty),
                    .readonly = attr.readonly,
                } },
                .operation => |op| blk: {
                    const params = try allocator.alloc(Parameter, op.arguments.len);
                    for (op.arguments, 0..) |arg, k| {
                        params[k] = .{ .name = arg.name, .ty = try lowerType(allocator, arg.ty) };
                    }
                    break :blk .{ .operation = .{
                        .name = op.name,
                        .result = try lowerType(allocator, op.result),
                        .parameters = params,
                    } };
                },
                .constant => |constant| .{ .constant = .{ .name = constant.name, .ty = try lowerType(allocator, constant.ty), .value = constant.value } },
                .constructor => |constructor| blk: {
                    const params = try allocator.alloc(Parameter, constructor.arguments.len);
                    for (constructor.arguments, 0..) |arg, k| params[k] = .{ .name = arg.name, .ty = try lowerType(allocator, arg.ty) };
                    break :blk .{ .constructor = .{ .parameters = params } };
                },
                .iterable, .maplike, .setlike => return error.UnsupportedType,
            };
        }
        interfaces[i] = .{ .name = iface.name, .members = members };
    }
    const dictionaries = try allocator.alloc(Dictionary, doc.dictionaries.len);
    for (doc.dictionaries, 0..) |dictionary, i| {
        const members = try allocator.alloc(DictionaryMember, dictionary.members.len);
        for (dictionary.members, 0..) |member, j| members[j] = .{ .name = member.name, .ty = try lowerType(allocator, member.ty), .required = member.required };
        dictionaries[i] = .{ .name = dictionary.name, .members = members };
    }
    const enumerations = try allocator.alloc(Enumeration, doc.enumerations.len);
    for (doc.enumerations, 0..) |enumeration, i| enumerations[i] = .{ .name = enumeration.name, .values = enumeration.values };
    return .{ .interfaces = interfaces, .dictionaries = dictionaries, .enumerations = enumerations };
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
