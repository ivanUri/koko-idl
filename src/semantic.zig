//! Initial semantic validation pass. Not yet a full WebIDL resolver.
const std = @import("std");
const ast = @import("ast.zig");

pub const Error = error{ DuplicateInterface, DuplicateMember, DuplicateArgument, InvalidNullableVoid };

fn equal(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn validateType(ty: ast.Type) Error!void {
    if (ty.nullable and equal(ty.name, "undefined")) return error.InvalidNullableVoid;
}

fn sameSignature(a: ast.Operation, b: ast.Operation) bool {
    if (a.arguments.len != b.arguments.len) return false;
    for (a.arguments, b.arguments) |left, right| {
        if (!equal(left.ty.name, right.ty.name) or left.ty.nullable != right.ty.nullable) return false;
    }
    return true;
}

/// Validates a source-backed AST without changing its lifetime or ownership.
/// WebIDL overloads with different argument type sequences are preserved.
pub fn analyze(doc: ast.Document) Error!void {
    for (doc.interfaces, 0..) |iface, i| {
        for (doc.interfaces[0..i]) |previous| {
            if (equal(iface.name, previous.name)) return error.DuplicateInterface;
        }
        for (iface.members, 0..) |member, j| {
            const name = member.name();
            switch (member) {
                .attribute => |attr| try validateType(attr.ty),
                .operation => |op| {
                    try validateType(op.result);
                    for (op.arguments, 0..) |arg, arg_index| {
                        try validateType(arg.ty);
                        for (op.arguments[0..arg_index]) |prev_arg| {
                            if (equal(arg.name, prev_arg.name)) return error.DuplicateArgument;
                        }
                    }
                },
            }
            for (iface.members[0..j]) |previous| {
                if (!equal(name, previous.name())) continue;
                switch (member) {
                    .attribute => return error.DuplicateMember,
                    .operation => |op| switch (previous) {
                        .attribute => return error.DuplicateMember,
                        .operation => |prev_op| if (sameSignature(op, prev_op)) return error.DuplicateMember,
                    },
                }
            }
        }
    }
}

test "detect duplicate interfaces and duplicate members" {
    const no_members: []const ast.Member = &.{};
    try std.testing.expectError(error.DuplicateInterface, analyze(.{ .interfaces = &.{
        .{ .name = "A", .members = no_members },
        .{ .name = "A", .members = no_members },
    } }));
    const members: []const ast.Member = &.{
        .{ .attribute = .{ .name = "count", .ty = .{ .name = "long" }, .readonly = false } },
        .{ .attribute = .{ .name = "count", .ty = .{ .name = "long" }, .readonly = true } },
    };
    try std.testing.expectError(error.DuplicateMember, analyze(.{ .interfaces = &.{
        .{ .name = "A", .members = members },
    } }));
}

test "reject nullable undefined" {
    const members: []const ast.Member = &.{
        .{ .operation = .{ .name = "f", .result = .{ .name = "undefined", .nullable = true }, .arguments = &.{} } },
    };
    try std.testing.expectError(error.InvalidNullableVoid, analyze(.{ .interfaces = &.{
        .{ .name = "A", .members = members },
    } }));
}
