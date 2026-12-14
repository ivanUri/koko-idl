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
};

pub const Type = struct {
    kind: Kind,
    nullable: bool,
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

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,
};

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
};

pub const Module = struct {
    interfaces: []const Interface,
};

pub const Error = semantic.Error || error{ OutOfMemory, UnsupportedType };

fn kindOf(name: []const u8) error{UnsupportedType}!Kind {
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
    };
    inline for (names) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return error.UnsupportedType;
}

fn lowerType(ty: ast.Type) error{UnsupportedType}!Type {
    return .{ .kind = try kindOf(ty.name), .nullable = ty.nullable };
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
                    .ty = try lowerType(attr.ty),
                    .readonly = attr.readonly,
                } },
                .operation => |op| blk: {
                    const params = try allocator.alloc(Parameter, op.arguments.len);
                    for (op.arguments, 0..) |arg, k| {
                        params[k] = .{ .name = arg.name, .ty = try lowerType(arg.ty) };
                    }
                    break :blk .{ .operation = .{
                        .name = op.name,
                        .result = try lowerType(op.result),
                        .parameters = params,
                    } };
                },
            };
        }
        interfaces[i] = .{ .name = iface.name, .members = members };
    }
    return .{ .interfaces = interfaces };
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
