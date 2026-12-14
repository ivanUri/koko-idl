//! Deterministic semantic validation for the source-backed WebIDL AST.
//! This pass deliberately reports unsupported semantic combinations instead
//! of letting them leak into code generation.
const std = @import("std");
const ast = @import("ast.zig");

pub const Error = error{
    DuplicateInterface,
    DuplicateDefinition,
    DuplicateMember,
    DuplicateArgument,
    DuplicateDictionaryMember,
    InvalidNullableVoid,
    InvalidArgumentOrder,
    UnknownType,
    UnknownInheritance,
    InheritanceCycle,
    UnknownMixin,
    InvalidUnion,
    InvalidGenericArity,
    InvalidRecordKey,
    InvalidOverload,
    MissingPrimaryDefinition,
    InvalidDictionaryInheritanceCycle,
    TypedefCycle,
    InvalidMixinInheritance,
};

fn equal(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn builtin(name: []const u8) bool {
    const names = [_][]const u8{
        "any",            "boolean",            "byte",              "octet",              "short",       "unsigned short",      "long",         "unsigned long",
        "long long",      "unsigned long long", "float",             "unrestricted float", "double",      "unrestricted double", "DOMString",    "USVString",
        "ByteString",     "undefined",          "object",            "symbol",             "ArrayBuffer", "DataView",            "Int8Array",    "Int16Array",
        "Int32Array",     "Uint8Array",         "Uint8ClampedArray", "Uint16Array",        "Uint32Array", "Float32Array",        "Float64Array", "BigInt64Array",
        "BigUint64Array", "ArrayBufferView",    "BufferSource",      "sequence",           "FrozenArray", "ObservableArray",     "Promise",      "record",
    };
    for (names) |item| if (equal(name, item)) return true;
    return false;
}

fn typeExists(doc: ast.Document, name: []const u8) bool {
    if (builtin(name)) return true;
    for (doc.interfaces) |item| if (equal(item.name, name)) return true;
    for (doc.dictionaries) |item| if (equal(item.name, name)) return true;
    for (doc.enumerations) |item| if (equal(item.name, name)) return true;
    for (doc.typedefs) |item| if (equal(item.name, name)) return true;
    for (doc.callbacks) |item| if (equal(item.name, name)) return true;
    for (doc.namespaces) |item| if (equal(item.name, name)) return true;
    return false;
}

fn typeEquivalent(a: ast.Type, b: ast.Type) bool {
    if (!equal(a.name, b.name) or a.nullable != b.nullable or a.generic_args.len != b.generic_args.len or a.union_types.len != b.union_types.len) return false;
    for (a.generic_args, b.generic_args) |left, right| if (!typeEquivalent(left, right)) return false;
    for (a.union_types, b.union_types) |left, right| if (!typeEquivalent(left, right)) return false;
    return true;
}

fn validateType(doc: ast.Document, ty: ast.Type) Error!void {
    if (ty.nullable and equal(ty.name, "undefined")) return error.InvalidNullableVoid;
    if (ty.union_types.len != 0) {
        if (ty.union_types.len < 2) return error.InvalidUnion;
        for (ty.union_types, 0..) |item, i| {
            if (item.nullable) return error.InvalidUnion;
            try validateType(doc, item);
            for (ty.union_types[0..i]) |previous| if (typeEquivalent(previous, item)) return error.InvalidUnion;
        }
        return;
    }
    if (!typeExists(doc, ty.name)) return error.UnknownType;
    for (ty.generic_args) |arg| try validateType(doc, arg);
    if (equal(ty.name, "sequence") or equal(ty.name, "FrozenArray") or
        equal(ty.name, "ObservableArray") or equal(ty.name, "Promise"))
    {
        if (ty.generic_args.len != 1) return error.InvalidGenericArity;
    } else if (equal(ty.name, "record")) {
        if (ty.generic_args.len != 2) return error.InvalidGenericArity;
        if (!equal(ty.generic_args[0].name, "DOMString") and !equal(ty.generic_args[0].name, "USVString") and !equal(ty.generic_args[0].name, "ByteString")) return error.InvalidRecordKey;
    } else if (ty.generic_args.len != 0) return error.InvalidGenericArity;
}

fn minimumArguments(args: []const ast.Argument) usize {
    for (args, 0..) |arg, i| if (arg.optional or arg.variadic) return i;
    return args.len;
}

fn maximumArguments(args: []const ast.Argument) ?usize {
    for (args) |arg| if (arg.variadic) return null;
    return args.len;
}

/// Returns true when two overloads have an arity at which their conversion
/// prefixes are indistinguishable. This catches duplicate signatures and the
/// common optional-argument ambiguity without pretending to implement an
/// engine-specific conversion probe.
fn distinguishable(a: ast.Operation, b: ast.Operation) bool {
    const min = @max(minimumArguments(a.arguments), minimumArguments(b.arguments));
    const amax = maximumArguments(a.arguments) orelse min + 64;
    const bmax = maximumArguments(b.arguments) orelse min + 64;
    const max = @min(amax, bmax);
    if (min > max) return true;
    var arity = min;
    while (arity <= max) : (arity += 1) {
        var same_prefix = true;
        for (0..arity) |i| {
            if (!typeEquivalent(a.arguments[@min(i, a.arguments.len - 1)].ty, b.arguments[@min(i, b.arguments.len - 1)].ty)) {
                same_prefix = false;
                break;
            }
        }
        if (same_prefix) return false;
    }
    return true;
}

fn validateArguments(doc: ast.Document, args: []const ast.Argument) Error!void {
    var saw_optional = false;
    for (args, 0..) |arg, i| {
        try validateType(doc, arg.ty);
        if (arg.variadic and i + 1 != args.len) return error.InvalidArgumentOrder;
        if (arg.optional or arg.variadic) saw_optional = true;
        if (saw_optional and !arg.optional and !arg.variadic) return error.InvalidArgumentOrder;
        for (args[0..i]) |previous| if (equal(arg.name, previous.name)) return error.DuplicateArgument;
    }
}

fn validateMembers(doc: ast.Document, members: []const ast.Member) Error!void {
    for (members, 0..) |member, i| {
        switch (member) {
            .attribute => |attr| try validateType(doc, attr.ty),
            .operation => |op| {
                try validateType(doc, op.result);
                try validateArguments(doc, op.arguments);
            },
            .constant => |constant| try validateType(doc, constant.ty),
            .constructor => |constructor| try validateArguments(doc, constructor.arguments),
            .iterable => |item| {
                try validateType(doc, item.value);
                if (item.key) |key| try validateType(doc, key);
            },
            .maplike, .setlike => |ty| try validateType(doc, ty),
        }
        for (members[0..i]) |previous| {
            if (!equal(member.name(), previous.name())) continue;
            switch (member) {
                .operation => |operation| switch (previous) {
                    .operation => |old| if (!distinguishable(operation, old)) return error.InvalidOverload,
                    else => return error.DuplicateMember,
                },
                else => return error.DuplicateMember,
            }
        }
    }
}

fn interfaceIndex(doc: ast.Document, name: []const u8) ?usize {
    for (doc.interfaces, 0..) |item, i| if (equal(item.name, name)) return i;
    return null;
}

fn dictionaryIndex(doc: ast.Document, name: []const u8) ?usize {
    for (doc.dictionaries, 0..) |item, i| if (equal(item.name, name)) return i;
    return null;
}

fn hasDictionaryAncestor(doc: ast.Document, start: usize, target: []const u8, depth: usize) Error!bool {
    if (depth > doc.dictionaries.len) return error.InvalidDictionaryInheritanceCycle;
    const parent = doc.dictionaries[start].inheritance orelse return false;
    if (equal(parent, target)) return true;
    const parent_index = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
    return hasDictionaryAncestor(doc, parent_index, target, depth + 1);
}

fn typedefIndex(doc: ast.Document, name: []const u8) ?usize {
    for (doc.typedefs, 0..) |item, i| if (equal(item.name, name)) return i;
    return null;
}

fn typedefReaches(doc: ast.Document, ty: ast.Type, target: []const u8, depth: usize) Error!bool {
    if (depth > doc.typedefs.len + 1) return error.TypedefCycle;
    if (equal(ty.name, target)) return true;
    if (typedefIndex(doc, ty.name)) |index| return typedefReaches(doc, doc.typedefs[index].ty, target, depth + 1);
    for (ty.generic_args) |arg| if (try typedefReaches(doc, arg, target, depth + 1)) return true;
    for (ty.union_types) |member| if (try typedefReaches(doc, member, target, depth + 1)) return true;
    return false;
}

fn validatePartialGroups(doc: ast.Document) Error!void {
    for (doc.interfaces, 0..) |iface, i| {
        var primary = !iface.partial;
        for (doc.interfaces) |other| {
            if (equal(other.name, iface.name) and !other.partial) primary = true;
        }
        if (iface.partial and !primary) return error.MissingPrimaryDefinition;
        if (iface.mixin and iface.inheritance != null) return error.InvalidMixinInheritance;
        for (doc.interfaces[0..i]) |previous| {
            if (!equal(previous.name, iface.name)) continue;
            for (iface.members) |member| for (previous.members) |old| if (equal(member.name(), old.name())) {
                switch (member) {
                    .operation => |op| switch (old) {
                        .operation => |old_op| if (distinguishable(op, old_op)) continue,
                        else => {},
                    },
                    else => {},
                }
                return error.DuplicateMember;
            };
        }
    }
    for (doc.dictionaries, 0..) |dictionary, i| {
        var primary = !dictionary.partial;
        for (doc.dictionaries) |other| {
            if (equal(other.name, dictionary.name) and !other.partial) primary = true;
        }
        if (dictionary.partial and !primary) return error.MissingPrimaryDefinition;
        for (doc.dictionaries[0..i]) |previous| if (equal(previous.name, dictionary.name)) for (dictionary.members) |member| for (previous.members) |old| if (equal(member.name, old.name)) return error.DuplicateDictionaryMember;
    }
    for (doc.namespaces, 0..) |namespace, i| {
        var primary = !namespace.partial;
        for (doc.namespaces) |other| {
            if (equal(other.name, namespace.name) and !other.partial) primary = true;
        }
        if (namespace.partial and !primary) return error.MissingPrimaryDefinition;
        for (doc.namespaces[0..i]) |previous| if (equal(previous.name, namespace.name)) for (namespace.members) |member| for (previous.members) |old| if (equal(member.name(), old.name())) return error.DuplicateMember;
    }
}

fn hasAncestor(doc: ast.Document, start: usize, target: []const u8, depth: usize) Error!bool {
    if (depth > doc.interfaces.len) return error.InheritanceCycle;
    const parent = doc.interfaces[start].inheritance orelse return false;
    if (equal(parent, target)) return true;
    const parent_index = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
    return hasAncestor(doc, parent_index, target, depth + 1);
}

/// Validate all definitions and references without mutating ownership.
pub fn analyze(doc: ast.Document) Error!void {
    try validatePartialGroups(doc);
    for (doc.typedefs) |item| if (try typedefReaches(doc, item.ty, item.name, 0)) return error.TypedefCycle;
    for (doc.interfaces, 0..) |iface, i| {
        for (doc.interfaces[0..i]) |previous| {
            if (equal(iface.name, previous.name) and !iface.partial and !previous.partial) return error.DuplicateInterface;
        }
        try validateMembers(doc, iface.members);
        if (iface.inheritance) |parent| {
            const parent_index = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
            if (try hasAncestor(doc, parent_index, iface.name, 0)) return error.InheritanceCycle;
        }
    }
    for (doc.dictionaries, 0..) |dictionary, i| {
        for (doc.dictionaries[0..i]) |previous| if (equal(dictionary.name, previous.name) and !dictionary.partial and !previous.partial) return error.DuplicateDefinition;
        if (dictionary.inheritance) |parent| {
            const parent_index = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
            if (try hasDictionaryAncestor(doc, parent_index, dictionary.name, 0)) return error.InvalidDictionaryInheritanceCycle;
        }
        for (dictionary.members, 0..) |member, j| {
            try validateType(doc, member.ty);
            for (dictionary.members[0..j]) |previous| if (equal(member.name, previous.name)) return error.DuplicateDictionaryMember;
        }
    }
    for (doc.typedefs) |item| try validateType(doc, item.ty);
    for (doc.callbacks) |item| {
        try validateType(doc, item.result);
        try validateArguments(doc, item.arguments);
    }
    for (doc.namespaces) |item| try validateMembers(doc, item.members);
    for (doc.includes) |item| {
        if (interfaceIndex(doc, item.target) == null) return error.UnknownMixin;
        var found = false;
        for (doc.interfaces) |candidate| {
            if (candidate.mixin and equal(candidate.name, item.mixin)) {
                found = true;
                break;
            }
        }
        if (!found) return error.UnknownMixin;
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
    try std.testing.expectError(error.DuplicateMember, analyze(.{ .interfaces = &.{.{ .name = "A", .members = members }} }));
}

test "reject invalid references and nullable undefined" {
    const members: []const ast.Member = &.{
        .{ .operation = .{ .name = "f", .result = .{ .name = "undefined", .nullable = true }, .arguments = &.{} } },
    };
    try std.testing.expectError(error.InvalidNullableVoid, analyze(.{ .interfaces = &.{.{ .name = "A", .members = members }} }));
    const unknown: []const ast.Member = &.{
        .{ .attribute = .{ .name = "value", .ty = .{ .name = "Missing" }, .readonly = false } },
    };
    try std.testing.expectError(error.UnknownType, analyze(.{ .interfaces = &.{.{ .name = "A", .members = unknown }} }));
}

test "validate generic and union types" {
    const source = "interface X { (DOMString or long) value(sequence<long> values); };";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parser = @import("parser.zig");
    const doc = try parser.parseDocument(arena.allocator(), source);
    try analyze(doc);
}

test "validate generic arity" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const invalid = try parser.parseDocument(arena.allocator(), "interface X { sequence<long, long> bad(); }; ");
    try std.testing.expectError(error.InvalidGenericArity, analyze(invalid));
    const valid = try parser.parseDocument(arena.allocator(), "interface Y { Promise<long> ok(); record<DOMString, long> pair(); }; ");
    try analyze(valid);
}

test "reject ambiguous optional overloads and invalid records" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ambiguous = try parser.parseDocument(arena.allocator(), "interface X { undefined f(optional long value); undefined f(long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(ambiguous));
    const invalid_record = try parser.parseDocument(arena.allocator(), "interface X { undefined f(record<long, DOMString> value); }; ");
    try std.testing.expectError(error.InvalidRecordKey, analyze(invalid_record));
}

test "reject typedef and dictionary inheritance cycles" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const typedef_cycle = try parser.parseDocument(arena.allocator(), "typedef B A; typedef A B;");
    try std.testing.expectError(error.TypedefCycle, analyze(typedef_cycle));
    const dictionary_cycle = try parser.parseDocument(arena.allocator(), "dictionary A : B {}; dictionary B : A {};");
    try std.testing.expectError(error.InvalidDictionaryInheritanceCycle, analyze(dictionary_cycle));
}
