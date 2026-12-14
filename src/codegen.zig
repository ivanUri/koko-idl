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
    try emit(out, allocator, " = enum {\n");
    for (enumeration.values, 0..) |value, i| {
        if (i != 0) try emit(out, allocator, ",\n");
        try emit(out, allocator, "    ");
        const name = if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value[1 .. value.len - 1] else value;
        if (isIdentifierSyntax(name) and !isZigKeyword(name)) try emit(out, allocator, name) else try emit(out, allocator, "value_");
        if (!(isIdentifierSyntax(name) and !isZigKeyword(name))) {
            var buffer: [20]u8 = undefined;
            const suffix = std.fmt.bufPrint(&buffer, "{d}", .{i}) catch unreachable;
            try emit(out, allocator, suffix);
        }
    }
    try emit(out, allocator, "\n};\n");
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
        .double => "f64",
        .undefined => "void",
        .dom_string, .usv_string, .byte_string => "[]const u8",
        else => unreachable,
    };
    try emit(out, allocator, name);
}

fn ensureUniqueOperationNames(iface: ir.Interface) Error!void {
    for (iface.members, 0..) |member, i| {
        const name = switch (member) {
            .operation => |op| op.name,
            else => continue,
        };
        for (iface.members[0..i]) |previous| {
            switch (previous) {
                .operation => |op| if (std.mem.eql(u8, name, op.name)) return error.UnsupportedOverload,
                else => {},
            }
        }
    }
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
    for (doc.dictionaries) |dictionary| try emitDictionary(&out, allocator, dictionary);
    for (doc.interfaces) |iface| {
        try ensureUniqueOperationNames(iface);
        try emit(&out, allocator, "pub const ");
        try emitIdentifier(&out, allocator, iface.name);
        try emit(&out, allocator, " = struct {\n");
        for (iface.members) |member| {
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
                    try emitIdentifier(&out, allocator, op.name);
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
            }
        }
        try emit(&out, allocator, "};\n");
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
