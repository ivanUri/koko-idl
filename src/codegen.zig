//! Initial Zig declaration backend for a strict subset of WebIDL.
//! This generates *type contracts*, not V8 or executable runtime bindings.
const std = @import("std");
const ast = @import("ast.zig");
const ir = @import("ir.zig");

pub const Error = ir.Error || error{ OutOfMemory, UnsupportedType, UnsupportedOverload };

fn emit(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) error{OutOfMemory}!void {
    try out.appendSlice(allocator, value);
}

fn isIdentifierSyntax(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name[1..]) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    }
    return true;
}

fn isZigKeyword(name: []const u8) bool {
    const keywords = .{
        "addrspace", "align",     "allowzero",   "and",            "anyframe", "anytype",     "asm",
        "async",     "await",     "break",       "callconv",       "catch",    "comptime",    "const",
        "continue",  "defer",     "else",        "enum",           "errdefer", "error",       "export",
        "extern",    "fn",        "for",         "if",             "inline",   "linksection", "noalias",
        "noinline",  "nosuspend", "opaque",      "or",             "orelse",   "packed",      "pub",
        "resume",    "return",    "struct",      "suspend",        "switch",   "test",        "threadlocal",
        "try",       "union",     "unreachable", "usingnamespace", "var",      "volatile",    "while",
    };
    inline for (keywords) |keyword| {
        if (std.mem.eql(u8, name, keyword)) return true;
    }
    return false;
}

fn emitIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) error{OutOfMemory}!void {
    if (isIdentifierSyntax(value) and !isZigKeyword(value)) {
        try emit(out, allocator, value);
    } else {
        // Names are scanner-validated and cannot contain quote characters.
        try emit(out, allocator, "@\"");
        try emit(out, allocator, value);
        try emit(out, allocator, "\"");
    }
}

fn emitAttributeIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, prefix: []const u8, name: []const u8) error{OutOfMemory}!void {
    const quoted = !isIdentifierSyntax(name);
    if (quoted) try emit(out, allocator, "@\"");
    try emit(out, allocator, prefix);
    try emit(out, allocator, name);
    if (quoted) try emit(out, allocator, "\"");
}

fn emitStringLiteral(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) error{OutOfMemory}!void {
    try emit(out, allocator, value);
}

fn emitEnum(out: *std.ArrayList(u8), allocator: std.mem.Allocator, enumeration: ir.Enumeration) error{OutOfMemory}!void {
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, enumeration.name);
    try emit(out, allocator, " = enum { ");
    for (enumeration.values, 0..) |value, i| {
        if (i != 0) try emit(out, allocator, ", ");
        const name = if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value[1 .. value.len - 1] else value;
        if (isIdentifierSyntax(name) and !isZigKeyword(name)) try emit(out, allocator, name) else try emit(out, allocator, "value_");
        if (!(isIdentifierSyntax(name) and !isZigKeyword(name))) {
            var buffer: [20]u8 = undefined;
            const suffix = std.fmt.bufPrint(&buffer, "{d}", .{i}) catch return error.OutOfMemory;
            try emit(out, allocator, suffix);
        }
    }
    try emit(out, allocator, " };\n");
}

fn emitDictionary(out: *std.ArrayList(u8), allocator: std.mem.Allocator, dictionary: ir.Dictionary) Error!void {
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, dictionary.name);
    try emit(out, allocator, " = struct {\n");
    for (dictionary.members) |member| {
        try emit(out, allocator, "    ");
        try emitIdentifier(out, allocator, member.name);
        try emit(out, allocator, ": ");
        try emitType(out, allocator, member.ty);
        try emit(out, allocator, ",\n");
    }
    try emit(out, allocator, "};\n");
}

fn emitType(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ty: ir.Type) Error!void {
    if (ty.nullable) try emit(out, allocator, "?");
    switch (ty.kind) {
        .named => {
            try emitIdentifier(out, allocator, ty.name);
            return;
        },
        .sequence, .frozen_array, .observable_array => {
            if (ty.arguments.len != 1) return error.UnsupportedType;
            try emit(out, allocator, "[]const ");
            try emitType(out, allocator, ty.arguments[0]);
            return;
        },
        .promise, .record, .union_type => {
            // Runtime-owned values cross the generated contract through an
            // explicit opaque adapter handle; the compiler core stays engine-neutral.
            try emit(out, allocator, "*anyopaque");
            return;
        },
        .any, .object, .symbol, .array_buffer, .data_view, .array_buffer_view, .buffer_source, .typed_array => {
            try emit(out, allocator, "*anyopaque");
            return;
        },
        else => {},
    }
    const name = switch (ty.kind) {
        .boolean => "bool",
        .byte => "i8",
        .octet => "u8",
        .short => "i16",
        .unsigned_short => "u16",
        .long => "i32",
        .unsigned_long => "u32",
        .long_long => "i64",
        .unsigned_long_long => "u64",
        .float => "f32",
        .unrestricted_float => "f32",
        .double => "f64",
        .unrestricted_double => "f64",
        .undefined => "void",
        .dom_string, .usv_string, .byte_string => "[]const u8",
        else => return error.UnsupportedType,
    };
    try emit(out, allocator, name);
}

fn operationOrdinal(members: []const ir.Member, index: usize, name: []const u8) usize {
    var ordinal: usize = 0;
    for (members[0..index]) |member| switch (member) {
        .operation => |op| {
            if (std.mem.eql(u8, name, op.name)) ordinal += 1;
        },
        else => {},
    };
    return ordinal;
}

fn emitOperationIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8, ordinal: usize) Error!void {
    if (ordinal == 0) return emitIdentifier(out, allocator, name);
    var suffix: [32]u8 = undefined;
    const suffix_text = std.fmt.bufPrint(&suffix, "_overload_{d}", .{ordinal}) catch return error.OutOfMemory;
    if (isIdentifierSyntax(name) and !isZigKeyword(name)) {
        try emit(out, allocator, name);
        try emit(out, allocator, suffix_text);
    } else {
        try emit(out, allocator, "@\"");
        try emit(out, allocator, name);
        try emit(out, allocator, suffix_text);
        try emit(out, allocator, "\"");
    }
}

fn emitNamespace(out: *std.ArrayList(u8), allocator: std.mem.Allocator, namespace: ir.Namespace) Error!void {
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, namespace.name);
    try emit(out, allocator, " = struct {\n");
    for (namespace.members, 0..) |member, index| switch (member) {
        .attribute => |attr| {
            try emit(out, allocator, "    pub const get_");
            try emitIdentifier(out, allocator, attr.name);
            try emit(out, allocator, " = *const fn () ");
            try emitType(out, allocator, attr.ty);
            try emit(out, allocator, ";\n");
            if (!attr.readonly) {
                try emit(out, allocator, "    pub const set_");
                try emitIdentifier(out, allocator, attr.name);
                try emit(out, allocator, " = *const fn (value: ");
                try emitType(out, allocator, attr.ty);
                try emit(out, allocator, ") void;\n");
            }
        },
        .operation => |op| {
            try emit(out, allocator, "    pub const ");
            try emitOperationIdentifier(out, allocator, op.name, operationOrdinal(namespace.members, index, op.name));
            try emit(out, allocator, " = *const fn (");
            for (op.parameters, 0..) |parameter, i| {
                if (i != 0) try emit(out, allocator, ", ");
                try emitIdentifier(out, allocator, parameter.name);
                try emit(out, allocator, ": ");
                try emitType(out, allocator, parameter.ty);
            }
            try emit(out, allocator, ") ");
            try emitType(out, allocator, op.result);
            try emit(out, allocator, ";\n");
        },
        .constant => |constant| {
            try emit(out, allocator, "    pub const ");
            try emitIdentifier(out, allocator, constant.name);
            try emit(out, allocator, ": ");
            try emitType(out, allocator, constant.ty);
            try emit(out, allocator, " = ");
            try emitStringLiteral(out, allocator, constant.value);
            try emit(out, allocator, ";\n");
        },
        .constructor => return error.UnsupportedType,
        .iterable => |item| {
            try emit(out, allocator, "    pub const iterator = *const fn () *anyopaque;\n");
            if (item.async) try emit(out, allocator, "    pub const async_iterator = *const fn () *anyopaque;\n");
        },
        .maplike => try emit(out, allocator, "    pub const maplike = *const fn () *anyopaque;\n"),
        .setlike => try emit(out, allocator, "    pub const setlike = *const fn () *anyopaque;\n"),
    };
    try emit(out, allocator, "};\n");
}

/// Output owns its buffer. Caller must release it with allocator.free().
/// The emitted ABI is an initial native *contract*, not an actual JS conversion.
pub fn generate(allocator: std.mem.Allocator, doc: ast.Document) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    return generateIR(allocator, try ir.lower(arena.allocator(), doc));
}

/// Generate declarations from a validated, lowered module.
pub fn generateIR(allocator: std.mem.Allocator, doc: ir.Module) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try emit(&out, allocator, "//! Generated by koko-idl. Native contract only; no runtime conversion.\n");
    for (doc.enumerations) |enumeration| try emitEnum(&out, allocator, enumeration);
    for (doc.dictionaries, 0..) |dictionary, dictionary_index| {
        var first = true;
        for (doc.dictionaries[0..dictionary_index]) |previous| {
            if (std.mem.eql(u8, previous.name, dictionary.name)) {
                first = false;
                break;
            }
        }
        if (!first) continue;
        var merged_members: std.ArrayList(ir.DictionaryMember) = .empty;
        defer merged_members.deinit(allocator);
        for (doc.dictionaries) |part| if (std.mem.eql(u8, part.name, dictionary.name)) try merged_members.appendSlice(allocator, part.members);
        var merged_dictionary = dictionary;
        merged_dictionary.members = merged_members.items;
        try emitDictionary(&out, allocator, merged_dictionary);
    }
    for (doc.interfaces, 0..) |iface, interface_index| {
        var first = true;
        for (doc.interfaces[0..interface_index]) |previous| {
            if (std.mem.eql(u8, previous.name, iface.name)) {
                first = false;
                break;
            }
        }
        if (!first) continue;
        var merged_members: std.ArrayList(ir.Member) = .empty;
        defer merged_members.deinit(allocator);
        for (doc.interfaces) |part| if (std.mem.eql(u8, part.name, iface.name)) try merged_members.appendSlice(allocator, part.members);
        try emit(&out, allocator, "pub const ");
        try emitIdentifier(&out, allocator, iface.name);
        try emit(&out, allocator, " = struct {\n");
        for (merged_members.items, 0..) |member, member_index| {
            switch (member) {
                .attribute => |attr| {
                    try emit(&out, allocator, "    pub const ");
                    try emitAttributeIdentifier(&out, allocator, "get_", attr.name);
                    try emit(&out, allocator, " = *const fn () ");
                    try emitType(&out, allocator, attr.ty);
                    try emit(&out, allocator, ";\n");
                    if (!attr.readonly) {
                        try emit(&out, allocator, "    pub const ");
                        try emitAttributeIdentifier(&out, allocator, "set_", attr.name);
                        try emit(&out, allocator, " = *const fn (value: ");
                        try emitType(&out, allocator, attr.ty);
                        try emit(&out, allocator, ") void;\n");
                    }
                },
                .operation => |op| {
                    try emit(&out, allocator, "    pub const ");
                    try emitOperationIdentifier(&out, allocator, op.name, operationOrdinal(merged_members.items, member_index, op.name));
                    try emit(&out, allocator, " = *const fn (");
                    for (op.parameters, 0..) |arg, i| {
                        if (i != 0) try emit(&out, allocator, ", ");
                        try emitIdentifier(&out, allocator, arg.name);
                        try emit(&out, allocator, ": ");
                        if (arg.ty.kind == .undefined) return error.UnsupportedType;
                        try emitType(&out, allocator, arg.ty);
                    }
                    try emit(&out, allocator, ") ");
                    try emitType(&out, allocator, op.result);
                    try emit(&out, allocator, ";\n");
                },
                .constant => |constant| {
                    try emit(&out, allocator, "    pub const ");
                    try emitIdentifier(&out, allocator, constant.name);
                    try emit(&out, allocator, ": ");
                    try emitType(&out, allocator, constant.ty);
                    try emit(&out, allocator, " = ");
                    try emitStringLiteral(&out, allocator, constant.value);
                    try emit(&out, allocator, ";\n");
                },
                .constructor => |constructor| {
                    try emit(&out, allocator, "    pub const init = *const fn (");
                    for (constructor.parameters, 0..) |parameter, i| {
                        if (i != 0) try emit(&out, allocator, ", ");
                        try emitIdentifier(&out, allocator, parameter.name);
                        try emit(&out, allocator, ": ");
                        try emitType(&out, allocator, parameter.ty);
                    }
                    try emit(&out, allocator, ") void;\n");
                },
                .iterable => |iterable| {
                    try emit(&out, allocator, "    pub const iterator = *const fn () *anyopaque;\n");
                    if (iterable.async) try emit(&out, allocator, "    pub const async_iterator = *const fn () *anyopaque;\n");
                },
                .maplike => {
                    try emit(&out, allocator, "    pub const maplike = *const fn () *anyopaque;\n");
                },
                .setlike => {
                    try emit(&out, allocator, "    pub const setlike = *const fn () *anyopaque;\n");
                },
            }
        }
        try emit(&out, allocator, "};\n");
    }
    for (doc.typedefs) |item| {
        try emit(&out, allocator, "pub const ");
        try emitIdentifier(&out, allocator, item.name);
        try emit(&out, allocator, " = ");
        try emitType(&out, allocator, item.ty);
        try emit(&out, allocator, ";\n");
    }
    for (doc.callbacks) |callback| {
        try emit(&out, allocator, "pub const ");
        try emitIdentifier(&out, allocator, callback.name);
        try emit(&out, allocator, " = *const fn (");
        for (callback.parameters, 0..) |parameter, i| {
            if (i != 0) try emit(&out, allocator, ", ");
            try emitIdentifier(&out, allocator, parameter.name);
            try emit(&out, allocator, ": ");
            try emitType(&out, allocator, parameter.ty);
        }
        try emit(&out, allocator, ") ");
        try emitType(&out, allocator, callback.result);
        try emit(&out, allocator, ";\n");
    }
    for (doc.namespaces, 0..) |namespace, namespace_index| {
        var first = true;
        for (doc.namespaces[0..namespace_index]) |previous| {
            if (std.mem.eql(u8, previous.name, namespace.name)) {
                first = false;
                break;
            }
        }
        if (!first) continue;
        var merged_members: std.ArrayList(ir.Member) = .empty;
        defer merged_members.deinit(allocator);
        for (doc.namespaces) |part| if (std.mem.eql(u8, part.name, namespace.name)) try merged_members.appendSlice(allocator, part.members);
        var merged_namespace = namespace;
        merged_namespace.members = merged_members.items;
        try emitNamespace(&out, allocator, merged_namespace);
    }
    return out.toOwnedSlice(allocator);
}

test "generate native callable declarations for calculator" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "interface Calculator { readonly attribute long count; long add(long a, long b); };");
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const Calculator = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const add = *const fn (a: i32, b: i32) i32;") != null);
}

test "emit explicit UTF-8 storage for string contracts" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "interface X { attribute DOMString name; };");
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "[]const u8") != null);
}

test "generate stable names for distinguishable overloads" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "interface X { undefined f(long value); undefined f(DOMString value); }; ");
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const f = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const f_overload_1 = *const fn") != null);
}

test "merge partial declarations into one native contract" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface X { long first(); }; partial interface X { long second(); }; " ++
            "namespace N { undefined ping(); }; partial namespace N { undefined pong(); };",
    );
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, generated, "pub const X = struct"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, generated, "pub const N = struct"));
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const first = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const second = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const ping = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const pong = *const fn") != null);
}
