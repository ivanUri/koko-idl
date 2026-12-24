//! Initial Zig declaration backend for a strict subset of WebIDL.
//! This generates *type contracts*, not V8 or executable runtime bindings.
const std = @import("std");
const ast = @import("ast.zig");
const ir = @import("ir.zig");

pub const Limits = struct {
    pub const max_output_bytes: usize = 128 * 1024 * 1024;
};

pub const Error = ir.Error || error{ OutOfMemory, UnsupportedType, UnsupportedOverload, InvalidDefinitionSequence, InvalidParameterList, OutputTooLarge };

fn outputAppendFits(current_len: usize, append_len: usize) bool {
    return current_len <= Limits.max_output_bytes and append_len <= Limits.max_output_bytes - current_len;
}

fn emit(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    if (!outputAppendFits(out.items.len, value.len)) return error.OutputTooLarge;
    try out.appendSlice(allocator, value);
}

fn emitByte(out: *std.ArrayList(u8), allocator: std.mem.Allocator, byte: u8) Error!void {
    if (!outputAppendFits(out.items.len, 1)) return error.OutputTooLarge;
    try out.append(allocator, byte);
}

fn emitCommentToken(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    for (value) |byte| {
        if (std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '-' or byte == '.') {
            try emitByte(out, allocator, byte);
        } else {
            var encoded: [4]u8 = undefined;
            const text = std.fmt.bufPrint(&encoded, "\\x{X:0>2}", .{byte}) catch return error.OutOfMemory;
            try emit(out, allocator, text);
        }
    }
}

/// Emit a source-backed string literal for generated metadata. Declaration
/// names are normally ASCII identifiers, but enum values and hand-built IR
/// may contain arbitrary bytes. Keeping the escaping here separate from
/// comment-token escaping makes the manifest both valid Zig and lossless for
/// the byte range accepted by the IR.
fn emitStringLiteral(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    try emit(out, allocator, "\"");
    for (value) |byte| switch (byte) {
        '"' => try emit(out, allocator, "\\\""),
        '\\' => try emit(out, allocator, "\\\\"),
        '\n' => try emit(out, allocator, "\\n"),
        '\r' => try emit(out, allocator, "\\r"),
        '\t' => try emit(out, allocator, "\\t"),
        0...8, 11...12, 14...31, 127...255 => {
            var encoded: [4]u8 = undefined;
            const text = std.fmt.bufPrint(&encoded, "\\x{X:0>2}", .{byte}) catch return error.OutOfMemory;
            try emit(out, allocator, text);
        },
        else => try emitByte(out, allocator, byte),
    };
    try emit(out, allocator, "\"");
}

/// Keep binding-relevant metadata visible in generated artifacts without
/// pretending that a native Zig contract implements the browser algorithms.
/// Escaping every non-token byte keeps arbitrary parser-backed values inside a
/// comment and therefore guarantees that metadata cannot invalidate Zig.
fn emitExtendedAttributeComments(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    attributes: []const ast.ExtendedAttribute,
    indent: []const u8,
) Error!void {
    for (attributes) |attribute| {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-attribute ");
        try emitCommentToken(out, allocator, attribute.name);
        if (attribute.value) |value| {
            try emit(out, allocator, " = ");
            try emitCommentToken(out, allocator, value);
        }
        if (attribute.arguments.len != 0) {
            try emit(out, allocator, "(");
            for (attribute.arguments, 0..) |argument, i| {
                if (i != 0) try emit(out, allocator, ",");
                try emitCommentToken(out, allocator, argument);
            }
            try emit(out, allocator, ")");
        }
        try emit(out, allocator, "\n");
    }
}

fn emitInlineExtendedAttributes(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    attributes: []const ast.ExtendedAttribute,
    indent: []const u8,
) Error!void {
    for (attributes) |attribute| {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-attribute ");
        try emitCommentToken(out, allocator, attribute.name);
        if (attribute.value) |value| {
            try emit(out, allocator, " = ");
            try emitCommentToken(out, allocator, value);
        }
        if (attribute.arguments.len != 0) {
            try emit(out, allocator, "(");
            for (attribute.arguments, 0..) |argument, i| {
                if (i != 0) try emit(out, allocator, ",");
                try emitCommentToken(out, allocator, argument);
            }
            try emit(out, allocator, ")");
        }
        try emit(out, allocator, "\n");
    }
}

fn emitSourceMetadata(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    indent: []const u8,
    source_order: ?usize,
    source_orders: []const usize,
    spans: []const ast.Span,
) Error!void {
    const emitOrder = struct {
        fn run(output: *std.ArrayList(u8), alloc: std.mem.Allocator, prefix: []const u8, order: usize) Error!void {
            try emit(output, alloc, prefix);
            const text = try std.fmt.allocPrint(alloc, "// idl-source-order={d}\n", .{order});
            defer alloc.free(text);
            try emit(output, alloc, text);
        }
    }.run;
    const emitSpan = struct {
        fn run(output: *std.ArrayList(u8), alloc: std.mem.Allocator, prefix: []const u8, span: ast.Span) Error!void {
            // `end == 0` is the compatibility sentinel used by hand-built
            // nodes. Do not manufacture source locations for such nodes.
            if (span.start == 0 and span.end == 0) return;
            try emit(output, alloc, prefix);
            const text = try std.fmt.allocPrint(alloc, "// idl-span={d}:{d}:{d}:{d}\n", .{ span.start, span.end, span.line, span.column });
            defer alloc.free(text);
            try emit(output, alloc, text);
        }
    }.run;

    if (source_orders.len != 0) {
        // Interface declaration metadata stores parallel arrays. Keep each
        // declaration's order adjacent to its span so consumers can recover
        // the original part pairing instead of receiving two unrelated runs.
        if (source_orders.len == spans.len) {
            for (source_orders, 0..) |order, index| {
                try emitOrder(out, allocator, indent, order);
                try emitSpan(out, allocator, indent, spans[index]);
            }
        } else {
            // Older hand-built IR may provide only one side of the pair.
            // Preserve all information deterministically without inventing a
            // relationship that the IR did not provide.
            for (source_orders) |order| try emitOrder(out, allocator, indent, order);
            for (spans) |span| try emitSpan(out, allocator, indent, span);
        }
    } else if (source_order) |order| {
        try emitOrder(out, allocator, indent, order);
        for (spans) |span| try emitSpan(out, allocator, indent, span);
    } else {
        for (spans) |span| try emitSpan(out, allocator, indent, span);
    }
}

fn emitMemberSourceMetadata(out: *std.ArrayList(u8), allocator: std.mem.Allocator, span: ast.Span, indent: []const u8) Error!void {
    if (span.start == 0 and span.end == 0) return;
    try emitSourceMetadata(out, allocator, indent, null, &.{}, &[_]ast.Span{span});
}

fn emitAttributeFlags(out: *std.ArrayList(u8), allocator: std.mem.Allocator, attribute: ir.Attribute, indent: []const u8) Error!void {
    if (attribute.inherit) {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-inherit\n");
    }
    if (attribute.static) {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-static\n");
    }
    if (attribute.stringifier) {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-stringifier\n");
    }
}

fn emitOperationFlags(out: *std.ArrayList(u8), allocator: std.mem.Allocator, operation: ir.Operation, indent: []const u8) Error!void {
    if (operation.static) {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-static\n");
    }
    if (operation.special) |special| {
        try emit(out, allocator, indent);
        try emit(out, allocator, "// idl-special=");
        try emitCommentToken(out, allocator, special);
        try emit(out, allocator, "\n");
    }
}

fn isIdentifierSyntax(name: []const u8) bool {
    // Web IDL identifiers may contain hyphens, and begin with one, as CSS
    // property names do; emitIdentifier quotes those.
    const start: usize = if (name.len > 1 and name[0] == '-') 1 else 0;
    if (start == name.len or !(std.ascii.isAlphabetic(name[start]) or name[start] == '_')) return false;
    for (name[start + 1 ..]) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return false;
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

fn emitIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    if (isIdentifierSyntax(value) and std.mem.findScalar(u8, value, '-') == null and !isZigKeyword(value)) {
        try emit(out, allocator, value);
    } else {
        try emitQuotedIdentifier(out, allocator, value);
    }
}

/// Emit an escaped Zig identifier. Enum values and hand-built IR may contain
/// punctuation or quote characters even though declaration names are checked
/// earlier. Keep that source spelling inside a valid Zig identifier token.
fn emitQuotedIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    try emit(out, allocator, "@\"");
    for (value) |byte| {
        switch (byte) {
            '\\' => try emit(out, allocator, "\\\\"),
            '"' => try emit(out, allocator, "\\\""),
            '\n' => try emit(out, allocator, "\\n"),
            '\r' => try emit(out, allocator, "\\r"),
            '\t' => try emit(out, allocator, "\\t"),
            0...8, 11...12, 14...31, 127...255 => {
                var encoded: [4]u8 = undefined;
                const text = std.fmt.bufPrint(&encoded, "\\x{X:0>2}", .{byte}) catch return error.OutOfMemory;
                try emit(out, allocator, text);
            },
            else => try emitByte(out, allocator, byte),
        }
    }
    try emit(out, allocator, "\"");
}

fn emitAttributeIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, prefix: []const u8, name: []const u8) Error!void {
    const quoted = !isIdentifierSyntax(name);
    if (quoted) {
        var full_name: std.ArrayList(u8) = .empty;
        defer full_name.deinit(allocator);
        try full_name.appendSlice(allocator, prefix);
        try full_name.appendSlice(allocator, name);
        return emitQuotedIdentifier(out, allocator, full_name.items);
    }
    try emit(out, allocator, prefix);
    try emit(out, allocator, name);
}

fn isFloatingKind(kind: ir.Kind) bool {
    return switch (kind) {
        .float, .unrestricted_float, .double, .unrestricted_double => true,
        else => false,
    };
}

fn emitFloatIntrinsic(out: *std.ArrayList(u8), allocator: std.mem.Allocator, kind: ir.Kind, intrinsic: []const u8) Error!void {
    try emit(out, allocator, "@import(\"std\").math.");
    try emit(out, allocator, intrinsic);
    try emit(out, allocator, if (kind == .float or kind == .unrestricted_float) "(f32)" else "(f64)");
}

/// Constants are tokens in the AST, not arbitrary Zig source. Re-validate the
/// token at the backend boundary so a hand-built IR cannot inject invalid Zig
/// or silently produce a different ABI.
fn emitConstantValue(out: *std.ArrayList(u8), allocator: std.mem.Allocator, constant: ir.Constant) Error!void {
    const value = std.mem.trim(u8, constant.value, " \t\r\n");
    if (value.len == 0) return error.UnsupportedType;
    if (constant.ty.kind == .boolean) {
        if (!std.mem.eql(u8, value, "true") and !std.mem.eql(u8, value, "false")) return error.UnsupportedType;
        try emit(out, allocator, value);
        return;
    }
    if (isFloatingKind(constant.ty.kind)) {
        if (std.mem.eql(u8, value, "NaN")) return emitFloatIntrinsic(out, allocator, constant.ty.kind, "nan");
        if (std.mem.eql(u8, value, "Infinity")) return emitFloatIntrinsic(out, allocator, constant.ty.kind, "inf");
        if (std.mem.eql(u8, value, "-Infinity")) {
            try emit(out, allocator, "-(");
            try emitFloatIntrinsic(out, allocator, constant.ty.kind, "inf");
            try emit(out, allocator, ")");
            return;
        }
        _ = std.fmt.parseFloat(f64, value) catch return error.UnsupportedType;
        try emit(out, allocator, value);
        return;
    }
    if (constant.ty.kind == .bigint) {
        const literal = parseBigIntLiteral(allocator, value) catch return error.UnsupportedType;
        defer allocator.free(literal.limbs);
        try emit(out, allocator, ".{ .negative = ");
        try emit(out, allocator, if (literal.negative) "true" else "false");
        try emit(out, allocator, ", .limbs = &[_]u64{");
        for (literal.limbs, 0..) |limb, index| {
            if (index != 0) try emit(out, allocator, ", ");
            const text = try std.fmt.allocPrint(allocator, "0x{x}", .{limb});
            defer allocator.free(text);
            try emit(out, allocator, text);
        }
        try emit(out, allocator, "} }");
        return;
    }
    switch (constant.ty.kind) {
        .byte, .short, .long, .long_long => _ = std.fmt.parseInt(i64, value, 0) catch return error.UnsupportedType,
        .octet, .unsigned_short, .unsigned_long, .unsigned_long_long => _ = std.fmt.parseUnsigned(u64, value, 0) catch return error.UnsupportedType,
        else => return error.UnsupportedType,
    }
    try emit(out, allocator, value);
}

const ParsedBigIntLiteral = struct { negative: bool, limbs: []u64 };

fn bigintDigit(byte: u8) ?u8 {
    return if (byte >= '0' and byte <= '9') byte - '0' else if (byte >= 'a' and byte <= 'f') byte - 'a' + 10 else if (byte >= 'A' and byte <= 'F') byte - 'A' + 10 else null;
}

fn parseBigIntLiteral(allocator: std.mem.Allocator, value: []const u8) !ParsedBigIntLiteral {
    if (value.len == 0) return error.InvalidLiteral;
    const negative = value[0] == '-';
    const unsigned = if (negative) value[1..] else value;
    if (unsigned.len == 0) return error.InvalidLiteral;
    const base: u128 = if (unsigned.len > 2 and unsigned[0] == '0' and (unsigned[1] == 'x' or unsigned[1] == 'X')) 16 else if (unsigned.len > 1 and unsigned[0] == '0') 8 else 10;
    const digits = if (base == 16) unsigned[2..] else unsigned;
    if (digits.len == 0) return error.InvalidLiteral;

    var limbs: std.ArrayList(u64) = .empty;
    errdefer limbs.deinit(allocator);
    try limbs.append(allocator, 0);
    for (digits) |byte| {
        const digit = bigintDigit(byte) orelse return error.InvalidLiteral;
        if (@as(u128, digit) >= base) return error.InvalidLiteral;
        var carry: u128 = digit;
        for (limbs.items) |*limb| {
            const product = @as(u128, limb.*) * base + carry;
            limb.* = @truncate(product);
            carry = product >> 64;
        }
        if (carry != 0) try limbs.append(allocator, @intCast(carry));
    }
    while (limbs.items.len != 0 and limbs.items[limbs.items.len - 1] == 0) _ = limbs.pop();
    return .{ .negative = negative and limbs.items.len != 0, .limbs = try limbs.toOwnedSlice(allocator) };
}

/// Field name for the IDL value `""`, which Zig cannot spell: an identifier may
/// not be empty. Hosts must map this tag back to the empty string.
pub const empty_enum_value_name = "__koko_idl_empty";

fn emitEnum(out: *std.ArrayList(u8), allocator: std.mem.Allocator, enumeration: ir.Enumeration) Error!void {
    try emitSourceMetadata(out, allocator, "", enumeration.source_order, &.{}, &.{});
    try emitExtendedAttributeComments(out, allocator, enumeration.extended_attributes, "");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, enumeration.name);
    try emit(out, allocator, " = enum { ");
    var emitted_names = GeneratedNames{ .allocator = allocator };
    defer emitted_names.deinit();
    for (enumeration.values, 0..) |value, i| {
        if (i != 0) try emit(out, allocator, ", ");
        if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return error.InvalidIdentifier;
        const text = value[1 .. value.len - 1];
        if (text.len == 0) {
            // Preserve the historical spelling when it is available, but do
            // not let a real WebIDL value steal the empty-string tag. The
            // suffix is deterministic and considers values that appear later
            // in the enum as well as fields already emitted.
            var suffix: usize = 0;
            while (true) {
                const candidate = if (suffix == 0)
                    try allocator.dupe(u8, empty_enum_value_name)
                else
                    try std.fmt.allocPrint(allocator, "{s}_{d}", .{ empty_enum_value_name, suffix });
                var collision = false;
                for (emitted_names.names.items) |existing| {
                    if (std.mem.eql(u8, existing, candidate)) collision = true;
                }
                for (enumeration.values) |other| {
                    if (other.len >= 2 and other[0] == '"' and other[other.len - 1] == '"' and
                        std.mem.eql(u8, other[1 .. other.len - 1], candidate)) collision = true;
                }
                if (!collision) {
                    try emitted_names.addOwned(candidate);
                    try emitIdentifier(out, allocator, candidate);
                    break;
                }
                allocator.free(candidate);
                suffix += 1;
            }
            continue;
        }
        // Validate the generated field set too. This protects hand-built IR
        // and keeps the backend invariant independent of semantic analysis.
        try emitted_names.add(text);
        try emitIdentifier(out, allocator, text);
    }
    try emit(out, allocator, " };\n");
}

fn emitEnumWireMetadata(out: *std.ArrayList(u8), allocator: std.mem.Allocator, enumerations: []const ir.Enumeration) Error!void {
    try emit(out, allocator, "pub const __koko_idl_enum_wire_values = [_]struct { name: []const u8, values: []const []const u8 }{\n");
    for (enumerations) |enumeration| {
        try emit(out, allocator, "    .{ .name = ");
        try emitStringLiteral(out, allocator, enumeration.name);
        try emit(out, allocator, ", .values = &[_][]const u8{");
        for (enumeration.values, 0..) |value, index| {
            if (index != 0) try emit(out, allocator, ", ");
            if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return error.InvalidIdentifier;
            try emitStringLiteral(out, allocator, value[1 .. value.len - 1]);
        }
        try emit(out, allocator, "} },\n");
    }
    try emit(out, allocator, "};\n\n");
}

fn emitDictionary(out: *std.ArrayList(u8), allocator: std.mem.Allocator, dictionary: ir.Dictionary) Error!void {
    const declaration_attributes = if (dictionary.effective_extended_attributes.len != 0)
        dictionary.effective_extended_attributes
    else
        dictionary.extended_attributes;
    try emitSourceMetadata(out, allocator, "", dictionary.source_order, dictionary.source_orders, dictionary.source_spans);
    try emitExtendedAttributeComments(out, allocator, declaration_attributes, "");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, dictionary.name);
    try emit(out, allocator, " = struct {\n");
    for (dictionary.members) |member| {
        try emitMemberSourceMetadata(out, allocator, member.span, "    ");
        try emitExtendedAttributeComments(out, allocator, member.extended_attributes, "    ");
        if (member.default_value) |default_value| {
            try emit(out, allocator, "    ");
            try emit(out, allocator, "// idl-default=");
            try emitCommentToken(out, allocator, default_value);
            try emit(out, allocator, "\n");
        }
        try emit(out, allocator, "    ");
        try emitIdentifier(out, allocator, member.name);
        try emit(out, allocator, ": ");
        try emitOptionalType(out, allocator, member.ty, !member.required);
        try emit(out, allocator, ",\n");
    }
    try emit(out, allocator, "};\n");
}

const opaque_handle_type = "*anyopaque";

/// Emit the runtime-neutral boundary for values whose representation belongs
/// to a host adapter. This deliberately describes no conversion, ownership, or
/// engine behavior; those contracts stay outside generated declarations.
fn emitOpaqueHandle(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ty: ir.Type) Error!void {
    switch (ty.kind) {
        .promise => if (ty.arguments.len != 1) return error.UnsupportedType,
        .union_type => if (ty.arguments.len < 2) return error.UnsupportedType,
        .any, .object, .symbol, .array_buffer, .data_view, .array_buffer_view, .buffer_source, .typed_array => {
            if (ty.arguments.len != 0) return error.UnsupportedType;
        },
        else => unreachable,
    }
    try emit(out, allocator, opaque_handle_type);
}

fn emitType(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ty: ir.Type) Error!void {
    if (ty.nullable) try emit(out, allocator, "?");
    switch (ty.kind) {
        .named => {
            // Function and VoidFunction are predefined WebIDL callback
            // types, not declarations that the input module must provide.
            // Keep them opaque in the runtime-neutral contract, matching the
            // executable binding backend's callback_function category.
            if (std.mem.eql(u8, ty.name, "Function") or std.mem.eql(u8, ty.name, "VoidFunction")) {
                try emit(out, allocator, "*anyopaque");
                return;
            }
            try emitIdentifier(out, allocator, ty.name);
            return;
        },
        .sequence, .frozen_array, .observable_array => {
            if (ty.arguments.len != 1) return error.UnsupportedType;
            try emit(out, allocator, "[]const ");
            try emitType(out, allocator, ty.arguments[0]);
            return;
        },
        .record => {
            if (ty.arguments.len != 2) return error.UnsupportedType;
            try emit(out, allocator, "[]const struct { key: ");
            try emitType(out, allocator, ty.arguments[0]);
            try emit(out, allocator, ", value: ");
            try emitType(out, allocator, ty.arguments[1]);
            try emit(out, allocator, " }");
            return;
        },
        .promise, .union_type, .any, .object, .symbol, .array_buffer, .data_view, .array_buffer_view, .buffer_source, .typed_array => {
            try emitOpaqueHandle(out, allocator, ty);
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
        .bigint => "__koko_idl_BigInt",
        .undefined => "void",
        .dom_string, .usv_string => switch (string_encoding) {
            .utf16 => "[]const u16",
            .utf8 => "[]const u8",
        },
        .byte_string => "[]const u8",
        else => return error.UnsupportedType,
    };
    try emit(out, allocator, name);
}

/// Add one nullable layer only when the underlying WebIDL type is not already
/// nullable. Optional dictionary members and parameters both use this helper;
/// emitting `??T` would be invalid Zig and would also lose the intended
/// runtime-neutral contract.
fn emitOptionalType(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ty: ir.Type, optional: bool) Error!void {
    if (optional and !ty.nullable) try emit(out, allocator, "?");
    try emitType(out, allocator, ty);
}

fn moduleDefinesName(module: ir.Module, name: []const u8) bool {
    if (std.mem.eql(u8, name, "Function") or std.mem.eql(u8, name, "VoidFunction")) return true;
    for (module.interfaces) |item| if (std.mem.eql(u8, item.name, name)) return true;
    for (module.dictionaries) |item| if (std.mem.eql(u8, item.name, name)) return true;
    for (module.enumerations) |item| if (std.mem.eql(u8, item.name, name)) return true;
    for (module.typedefs) |item| if (std.mem.eql(u8, item.name, name)) return true;
    for (module.callbacks) |item| if (std.mem.eql(u8, item.name, name)) return true;
    return false;
}

fn validateSourceIdentifier(name: []const u8) Error!void {
    // WebIDL permits keyword-shaped identifiers, but it does not permit an
    // arbitrary string in a declaration/member position. Keeping this check
    // at the IR boundary prevents hand-built IR from escaping through the
    // quoted Zig identifier fallback in emitIdentifier.
    if (!isIdentifierSyntax(name)) return error.InvalidIdentifier;
}

fn validateSpan(span: ast.Span) Error!void {
    // Generated metadata is consumed by diagnostics and source maps.  Keep
    // the same compatibility sentinel as IR lowering: a completely empty
    // span is allowed for hand-built fixtures, but a partial span must still
    // describe a real source location.
    if (span.end != 0 and span.end < span.start) return error.InvalidSourceSpan;
    if ((span.start != 0 or span.end != 0) and (span.line == 0 or span.column == 0)) return error.InvalidSourceSpan;
}

fn validateExtendedAttributeSpans(attributes: []const ast.ExtendedAttribute) Error!void {
    for (attributes) |attribute| try validateSpan(attribute.span);
}

fn validateTypeSourceMetadata(ty: ir.Type) Error!void {
    try validateSpan(ty.span);
    try validateExtendedAttributeSpans(ty.extended_attributes);
}

fn validateParameterSourceMetadata(parameter: ir.Parameter) Error!void {
    try validateSpan(parameter.span);
    try validateExtendedAttributeSpans(parameter.extended_attributes);
}

fn validateMemberSourceMetadata(member: ir.Member) Error!void {
    switch (member) {
        .attribute => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .operation => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .constant => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .constructor => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .iterable => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .maplike => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
        .setlike => |item| {
            try validateSpan(item.span);
            try validateExtendedAttributeSpans(item.extended_attributes);
        },
    }
}

/// Source metadata is part of the generated contract, not an optional comment
/// stream. Reject an incomplete or reordered declaration-part pairing before
/// emitting any bytes so a backend cannot publish an artifact whose diagnostic
/// locations disagree with the lowered graph.
fn validateDeclarationMetadata(source_order: ?usize, source_orders: []const usize, spans: []const ast.Span) Error!void {
    for (spans) |span| try validateSpan(span);
    if (source_orders.len != 0 and spans.len != 0 and source_orders.len != spans.len) return error.InvalidSourceSpan;
    if (source_orders.len > 1) {
        for (source_orders[1..], 1..) |order, index| {
            if (order <= source_orders[index - 1]) return error.InvalidDefinitionSequence;
        }
    }
    if (source_order) |primary_order| {
        if (source_orders.len != 0) {
            var found = false;
            for (source_orders) |order| if (order == primary_order) {
                found = true;
                break;
            };
            if (!found) return error.InvalidDefinitionSequence;
        }
    }
    if (spans.len > 1) {
        for (spans[1..], 1..) |span, index| {
            const previous = spans[index - 1];
            if (previous.source == span.source and previous.start != 0 and span.start != 0 and span.start < previous.start)
                return error.InvalidSourceSpan;
        }
    }
}

fn validateModuleSourceMetadata(module: ir.Module) Error!void {
    for (module.interfaces) |item| {
        try validateDeclarationMetadata(item.source_order, item.source_orders, item.source_spans);
        try validateExtendedAttributeSpans(item.extended_attributes);
        try validateExtendedAttributeSpans(item.effective_extended_attributes);
    }
    for (module.dictionaries) |item| {
        try validateDeclarationMetadata(item.source_order, item.source_orders, item.source_spans);
        try validateExtendedAttributeSpans(item.extended_attributes);
        try validateExtendedAttributeSpans(item.effective_extended_attributes);
    }
    for (module.enumerations) |item| try validateExtendedAttributeSpans(item.extended_attributes);
    for (module.typedefs) |item| try validateExtendedAttributeSpans(item.extended_attributes);
    for (module.callbacks) |item| try validateExtendedAttributeSpans(item.extended_attributes);
    for (module.namespaces) |item| {
        try validateDeclarationMetadata(item.source_order, item.source_orders, item.source_spans);
        try validateExtendedAttributeSpans(item.extended_attributes);
        try validateExtendedAttributeSpans(item.effective_extended_attributes);
    }
}

/// A source order is an absolute position in the complete top-level
/// definition stream.  If a hand-built module supplies one position, every
/// top-level declaration must supply a unique, contiguous position as well.
/// Otherwise the emitter could silently fall back to kind-grouped output and
/// publish an artifact whose manifest no longer describes the source graph.
fn validateTopLevelSourceOrders(allocator: std.mem.Allocator, module: ir.Module) Error!void {
    const total = module.interfaces.len + module.dictionaries.len + module.enumerations.len +
        module.typedefs.len + module.callbacks.len + module.namespaces.len + module.includes.len;
    if (total == 0) return;

    var orders: std.ArrayList(usize) = .empty;
    defer orders.deinit(allocator);

    for (module.interfaces) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.dictionaries) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.enumerations) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.typedefs) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.callbacks) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.namespaces) |item| if (item.source_order) |order| try orders.append(allocator, order);
    for (module.includes) |item| if (item.source_order) |order| try orders.append(allocator, order);

    if (orders.items.len == 0) return;
    if (orders.items.len != total) return error.InvalidDefinitionSequence;

    std.mem.sort(usize, orders.items, {}, struct {
        fn lessThan(_: void, left: usize, right: usize) bool {
            return left < right;
        }
    }.lessThan);
    for (orders.items[1..], 1..) |order, index| {
        if (order == orders.items[index - 1]) return error.InvalidDefinitionSequence;
    }

    // A parser-backed definition manifest establishes the complete absolute
    // stream, so its positions must be exactly 0..N-1.  Hand-built modules
    // may intentionally carry absolute positions from a larger source unit;
    // uniqueness is still required, but contiguity cannot be inferred when
    // the manifest itself is absent.
    if (module.definitions.len != 0) {
        for (orders.items, 0..) |order, index| {
            if (order != index) return error.InvalidDefinitionSequence;
        }
    }
}

const GeneratedNames = struct {
    allocator: std.mem.Allocator,
    names: std.ArrayList([]const u8) = .empty,

    fn deinit(self: *GeneratedNames) void {
        for (self.names.items) |name| self.allocator.free(name);
        self.names.deinit(self.allocator);
    }

    fn addOwned(self: *GeneratedNames, name: []const u8) Error!void {
        for (self.names.items) |existing| {
            if (std.mem.eql(u8, existing, name)) {
                self.allocator.free(name);
                return error.DuplicateDefinition;
            }
        }
        errdefer self.allocator.free(name);
        try self.names.append(self.allocator, name);
    }

    fn add(self: *GeneratedNames, name: []const u8) Error!void {
        try self.addOwned(try self.allocator.dupe(u8, name));
    }

    fn addFormatted(self: *GeneratedNames, comptime format: []const u8, args: anytype) Error!void {
        try self.addOwned(try std.fmt.allocPrint(self.allocator, format, args));
    }
};

/// An interface may declare its own `set`, `add`, `delete` or `clear`; that
/// operation then replaces the collection's default one.
fn declaresOperation(members: []const ir.Member, name: []const u8) bool {
    for (members) |member| switch (member) {
        .operation => |operation| if (!operation.static and std.mem.eql(u8, operation.name, name)) return true,
        else => {},
    };
    return false;
}

fn addCollectionGeneratedNames(names: *GeneratedNames, members: []const ir.Member, member: ir.Member, prefix: []const u8, ordinal: usize) Error!void {
    const add = struct {
        fn run(set: *GeneratedNames, prefix_name: []const u8, index: usize, suffix: []const u8) Error!void {
            if (prefix_name.len == 0) return set.add(suffix);
            return set.addFormatted("{s}_{d}_{s}", .{ prefix_name, index, suffix });
        }
    }.run;
    switch (member) {
        .iterable => |item| {
            try add(names, prefix, ordinal, "value_type");
            if (item.key != null) try add(names, prefix, ordinal, "key_type");
            if (item.key != null) try add(names, prefix, ordinal, "entry_type");
            try add(names, prefix, ordinal, "iterator");
            if (item.async) try add(names, prefix, ordinal, "async_iterator");
        },
        .maplike => |item| {
            try add(names, prefix, ordinal, "key_type");
            try add(names, prefix, ordinal, "value_type");
            try add(names, prefix, ordinal, "size");
            try add(names, prefix, ordinal, "get");
            try add(names, prefix, ordinal, "has");
            try add(names, prefix, ordinal, "keys");
            try add(names, prefix, ordinal, "values");
            try add(names, prefix, ordinal, "entries");
            try add(names, prefix, ordinal, "iterator");
            if (!item.readonly) {
                if (!declaresOperation(members, "set")) try add(names, prefix, ordinal, "set");
                if (!declaresOperation(members, "delete")) try add(names, prefix, ordinal, "delete");
                if (!declaresOperation(members, "clear")) try add(names, prefix, ordinal, "clear");
            }
        },
        .setlike => |item| {
            try add(names, prefix, ordinal, "value_type");
            try add(names, prefix, ordinal, "size");
            try add(names, prefix, ordinal, "has");
            try add(names, prefix, ordinal, "keys");
            try add(names, prefix, ordinal, "values");
            try add(names, prefix, ordinal, "entries");
            try add(names, prefix, ordinal, "iterator");
            if (!item.readonly) {
                if (!declaresOperation(members, "add")) try add(names, prefix, ordinal, "add");
                if (!declaresOperation(members, "delete")) try add(names, prefix, ordinal, "delete");
                if (!declaresOperation(members, "clear")) try add(names, prefix, ordinal, "clear");
            }
        },
        else => {},
    }
}

fn validateGeneratedMembers(allocator: std.mem.Allocator, members: []const ir.Member, namespace: bool) Error!void {
    var names = GeneratedNames{ .allocator = allocator };
    defer names.deinit();
    const qualify_collections = collectionCount(members) > 1;
    for (members, 0..) |member, index| {
        switch (member) {
            .attribute => |item| {
                try validateSourceIdentifier(item.name);
                try names.addFormatted("get_{s}", .{item.name});
                if (!item.readonly) try names.addFormatted("set_{s}", .{item.name});
            },
            .operation => |item| {
                const ordinal = operationOrdinal(members, index, item.name);
                if (item.name.len == 0) {
                    if (ordinal == 0) {
                        try names.add("__koko_idl_unnamed_operation");
                    } else {
                        try names.addFormatted("__koko_idl_unnamed_operation_overload_{d}", .{ordinal});
                    }
                } else {
                    try validateSourceIdentifier(item.name);
                    try names.addFormatted("{s}{s}", .{ item.name, if (ordinal == 0) "" else blk: {
                        var suffix: [32]u8 = undefined;
                        break :blk std.fmt.bufPrint(&suffix, "_overload_{d}", .{ordinal}) catch return error.OutOfMemory;
                    } });
                }
            },
            .constant => |item| {
                try validateSourceIdentifier(item.name);
                try names.add(item.name);
            },
            .constructor => |item| {
                if (namespace) return error.UnsupportedType;
                const ordinal = constructorOrdinal(members, index);
                if (ordinal == 0) try names.add("init") else try names.addFormatted("init_overload_{d}", .{ordinal});
                _ = item;
            },
            .iterable => try addCollectionGeneratedNames(&names, members, member, if (qualify_collections) "iterable" else "", collectionOrdinal(members, index)),
            .maplike => try addCollectionGeneratedNames(&names, members, member, if (qualify_collections) "maplike" else "", collectionOrdinal(members, index)),
            .setlike => try addCollectionGeneratedNames(&names, members, member, if (qualify_collections) "setlike" else "", collectionOrdinal(members, index)),
        }
    }
}

fn primaryInterfaceIndex(module: ir.Module, name: []const u8) ?usize {
    for (module.interfaces, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name) and !item.partial) return index;
    }
    for (module.interfaces, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name)) return index;
    }
    return null;
}

fn primaryDictionaryIndex(module: ir.Module, name: []const u8) ?usize {
    for (module.dictionaries, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name) and !item.partial) return index;
    }
    for (module.dictionaries, 0..) |item, index| {
        if (std.mem.eql(u8, item.name, name)) return index;
    }
    return null;
}

fn visitInterfaceInheritance(module: ir.Module, index: usize, states: []u8) Error!void {
    if (states[index] == 1) return error.InheritanceCycle;
    if (states[index] == 2) return;
    states[index] = 1;
    const item = module.interfaces[index];
    if (item.mixin and item.inheritance != null) return error.InvalidMixinInheritance;
    if (item.inheritance) |parent_name| {
        const parent = primaryInterfaceIndex(module, parent_name) orelse return error.UnknownInheritance;
        if (module.interfaces[parent].mixin) return error.InvalidMixinInheritance;
        try visitInterfaceInheritance(module, parent, states);
    }
    states[index] = 2;
}

fn visitDictionaryInheritance(module: ir.Module, index: usize, states: []u8) Error!void {
    if (states[index] == 1) return error.InvalidDictionaryInheritanceCycle;
    if (states[index] == 2) return;
    states[index] = 1;
    if (module.dictionaries[index].inheritance) |parent_name| {
        const parent = primaryDictionaryIndex(module, parent_name) orelse return error.UnknownInheritance;
        try visitDictionaryInheritance(module, parent, states);
    }
    states[index] = 2;
}

fn typedefIndex(module: ir.Module, name: []const u8) ?usize {
    for (module.typedefs, 0..) |item, index| if (std.mem.eql(u8, item.name, name)) return index;
    return null;
}

fn validateTypedefType(module: ir.Module, ty: ir.Type, states: []u8) Error!void {
    if (ty.kind == .named) {
        if (typedefIndex(module, ty.name)) |index| {
            if (states[index] == 1) return error.TypedefCycle;
            if (states[index] == 2) return;
            states[index] = 1;
            try validateTypedefType(module, module.typedefs[index].ty, states);
            states[index] = 2;
        }
        return;
    }
    for (ty.arguments) |argument| try validateTypedefType(module, argument, states);
}

fn validateDefinitionGraphs(allocator: std.mem.Allocator, module: ir.Module) Error!void {
    const interface_states = try allocator.alloc(u8, module.interfaces.len);
    defer allocator.free(interface_states);
    @memset(interface_states, 0);
    for (module.interfaces, 0..) |item, index| {
        if (!item.partial) try visitInterfaceInheritance(module, index, interface_states);
    }

    const dictionary_states = try allocator.alloc(u8, module.dictionaries.len);
    defer allocator.free(dictionary_states);
    @memset(dictionary_states, 0);
    for (module.dictionaries, 0..) |item, index| {
        if (!item.partial) try visitDictionaryInheritance(module, index, dictionary_states);
    }

    const typedef_states = try allocator.alloc(u8, module.typedefs.len);
    defer allocator.free(typedef_states);
    @memset(typedef_states, 0);
    for (module.typedefs) |item| try validateTypedefType(module, item.ty, typedef_states);
}

fn validateDeclarationGraph(allocator: std.mem.Allocator, module: ir.Module) Error!void {
    try validateDefinitionSequence(allocator, module);
    try validateModuleSourceMetadata(module);
    try validateTopLevelSourceOrders(allocator, module);
    var names = std.StringHashMap(u8).init(allocator);
    defer names.deinit();

    const add = struct {
        fn run(map: *std.StringHashMap(u8), name: []const u8, tag: u8) Error!void {
            if (name.len == 0) return error.InvalidIdentifier;
            if (std.mem.eql(u8, name, "__koko_idl_manifest") or std.mem.eql(u8, name, "__koko_idl_enum_wire_values")) return error.DuplicateDefinition;
            if (map.get(name)) |old_tag| {
                if (old_tag != tag) return error.DuplicateDefinition;
                return;
            }
            try map.put(name, tag);
        }
    }.run;
    for (module.interfaces) |item| try add(&names, item.name, 1);
    for (module.dictionaries) |item| try add(&names, item.name, 2);
    for (module.enumerations) |item| try add(&names, item.name, 3);
    for (module.typedefs) |item| try add(&names, item.name, 4);
    for (module.callbacks) |item| try add(&names, item.name, 5);
    for (module.namespaces) |item| try add(&names, item.name, 6);

    for (module.interfaces, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        if (!item.partial) {
            for (module.interfaces[0..index]) |previous| {
                if (!previous.partial and std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
            }
        } else {
            var has_primary = false;
            for (module.interfaces) |candidate| {
                if (std.mem.eql(u8, candidate.name, item.name) and !candidate.partial) {
                    has_primary = true;
                    break;
                }
            }
            if (!has_primary) return error.MissingPrimaryDefinition;
        }
        const members = if (item.materialized) item.effective_members else item.members;
        try validateGeneratedMembers(allocator, members, false);
    }
    for (module.dictionaries, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        if (!item.partial) {
            for (module.dictionaries[0..index]) |previous| {
                if (!previous.partial and std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
            }
        } else {
            var has_primary = false;
            for (module.dictionaries) |candidate| {
                if (std.mem.eql(u8, candidate.name, item.name) and !candidate.partial) {
                    has_primary = true;
                    break;
                }
            }
            if (!has_primary) return error.MissingPrimaryDefinition;
        }
        const members = if (item.materialized) item.effective_members else item.members;
        for (members) |member| try validateSourceIdentifier(member.name);
        if (!item.partial) {
            var merged_members: std.ArrayList(ir.DictionaryMember) = .empty;
            defer merged_members.deinit(allocator);
            if (item.materialized) {
                try merged_members.appendSlice(allocator, item.effective_members);
            } else {
                for (module.dictionaries) |part| {
                    if (std.mem.eql(u8, part.name, item.name)) try merged_members.appendSlice(allocator, part.members);
                }
            }
            var generated_names = GeneratedNames{ .allocator = allocator };
            defer generated_names.deinit();
            for (merged_members.items) |member| try generated_names.add(member.name);
        }
    }
    for (module.enumerations, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        for (module.enumerations[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
        }
    }
    for (module.typedefs, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        for (module.typedefs[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
        }
    }
    for (module.callbacks, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        for (module.callbacks[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
        }
    }
    for (module.namespaces, 0..) |item, index| {
        try validateSourceIdentifier(item.name);
        if (!item.partial) {
            for (module.namespaces[0..index]) |previous| {
                if (!previous.partial and std.mem.eql(u8, previous.name, item.name)) return error.DuplicateDefinition;
            }
        } else {
            var has_primary = false;
            for (module.namespaces) |candidate| {
                if (std.mem.eql(u8, candidate.name, item.name) and !candidate.partial) {
                    has_primary = true;
                    break;
                }
            }
            if (!has_primary) return error.MissingPrimaryDefinition;
        }
        if (!item.partial) {
            var merged_members: std.ArrayList(ir.Member) = .empty;
            defer merged_members.deinit(allocator);
            if (item.materialized) {
                try merged_members.appendSlice(allocator, item.effective_members);
            } else {
                for (module.namespaces) |part| {
                    if (std.mem.eql(u8, part.name, item.name)) try merged_members.appendSlice(allocator, part.members);
                }
            }
            try validateGeneratedMembers(allocator, merged_members.items, true);
        }
    }

    for (module.interfaces) |item| if (item.inheritance) |parent| {
        if (item.mixin) return error.InvalidMixinInheritance;
        var found = false;
        for (module.interfaces) |candidate| if (std.mem.eql(u8, candidate.name, parent)) {
            if (candidate.mixin) return error.InvalidMixinInheritance;
            found = true;
            break;
        };
        if (!found) return error.UnknownInheritance;
    };
    for (module.dictionaries) |item| if (item.inheritance) |parent| {
        if (!moduleDefinesName(.{ .interfaces = &.{}, .dictionaries = module.dictionaries }, parent)) return error.UnknownInheritance;
    };
    try validateDefinitionGraphs(allocator, module);
}

fn validateType(module: ir.Module, ty: ir.Type) Error!void {
    try validateTypeSourceMetadata(ty);
    if (ty.kind == .undefined and ty.nullable) return error.UnsupportedType;
    switch (ty.kind) {
        .named => {
            if (ty.arguments.len != 0) return error.UnsupportedType;
            if (ty.name.len == 0 or !moduleDefinesName(module, ty.name)) return error.UnknownType;
        },
        .sequence, .frozen_array, .observable_array, .promise => {
            if (ty.arguments.len != 1) return error.UnsupportedType;
            try validateType(module, ty.arguments[0]);
        },
        .record => {
            if (ty.arguments.len != 2) return error.UnsupportedType;
            try validateType(module, ty.arguments[0]);
            try validateType(module, ty.arguments[1]);
        },
        .union_type => {
            if (ty.arguments.len < 2) return error.UnsupportedType;
            for (ty.arguments) |member| try validateType(module, member);
        },
        .any, .object, .symbol, .array_buffer, .data_view, .array_buffer_view, .buffer_source, .typed_array => {
            if (ty.arguments.len != 0) return error.UnsupportedType;
        },
        else => if (ty.arguments.len != 0) return error.UnsupportedType,
    }
}

fn validateParameters(module: ir.Module, parameters: []const ir.Parameter) Error!void {
    for (parameters, 0..) |parameter, index| {
        try validateParameterSourceMetadata(parameter);
        try validateSourceIdentifier(parameter.name);
        if (parameter.ty.kind == .undefined) return error.UnsupportedType;
        if (parameter.variadic and (parameter.optional or index + 1 != parameters.len)) return error.InvalidParameterList;
        for (parameters[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, parameter.name)) return error.DuplicateDefinition;
        }
        try validateType(module, parameter.ty);
    }
}

fn validateMember(module: ir.Module, member: ir.Member) Error!void {
    try validateMemberSourceMetadata(member);
    switch (member) {
        .attribute => |item| {
            try validateSourceIdentifier(item.name);
            try validateType(module, item.ty);
        },
        .operation => |item| {
            // Empty names are valid for unnamed and special WebIDL
            // operations. They receive a deterministic synthetic Zig name in
            // validateGeneratedMembers/emitOperationIdentifier.
            if (item.name.len != 0) try validateSourceIdentifier(item.name);
            try validateType(module, item.result);
            try validateParameters(module, item.parameters);
        },
        .constant => |item| {
            try validateSourceIdentifier(item.name);
            try validateType(module, item.ty);
        },
        .constructor => |item| try validateParameters(module, item.parameters),
        .iterable => |item| {
            if (item.key) |key| try validateType(module, key);
            try validateType(module, item.value);
            try validateParameters(module, item.parameters);
        },
        .maplike => |item| {
            try validateType(module, item.key);
            try validateType(module, item.value);
        },
        .setlike => |item| try validateType(module, item.value),
    }
}

fn validateModuleReferences(module: ir.Module) Error!void {
    for (module.interfaces) |item| {
        const members = if (item.materialized) item.effective_members else item.members;
        for (members) |member| try validateMember(module, member);
    }
    for (module.dictionaries) |item| {
        const members = if (item.materialized) item.effective_members else item.members;
        for (members) |member| {
            try validateSpan(member.span);
            try validateExtendedAttributeSpans(member.extended_attributes);
            try validateType(module, member.ty);
        }
    }
    for (module.typedefs) |item| try validateType(module, item.ty);
    for (module.callbacks) |item| {
        try validateType(module, item.result);
        try validateParameters(module, item.parameters);
    }
    for (module.namespaces) |item| {
        const members = if (item.materialized) item.effective_members else item.members;
        for (members) |member| try validateMember(module, member);
    }
    for (module.includes) |include| {
        try validateSourceIdentifier(include.target);
        try validateSourceIdentifier(include.mixin);
        var target_is_interface = false;
        var mixin_is_valid = false;
        for (module.interfaces) |item| {
            if (std.mem.eql(u8, item.name, include.target) and !item.mixin) target_is_interface = true;
            if (std.mem.eql(u8, item.name, include.mixin) and item.mixin) mixin_is_valid = true;
        }
        if (!target_is_interface) return error.UnknownMixin;
        if (!mixin_is_valid) return error.InvalidIncludesTarget;
    }
    for (module.includes, 0..) |include, index| {
        for (module.includes[0..index]) |previous| {
            if (std.mem.eql(u8, previous.target, include.target) and std.mem.eql(u8, previous.mixin, include.mixin)) {
                // A duplicate include would materialize the mixin twice and
                // can change overload ordinals or create duplicate contracts.
                return error.DuplicateDefinition;
            }
        }
    }
}

/// `definitions` is the source-order manifest. If it is supplied, silently
/// emitting only the subset present in that manifest would lose declarations
/// from an otherwise valid module. Validate the manifest as an ordered,
/// source-backed copy of the typed arrays, not merely as a name multiset: a
/// stale member surface or a same-kind reorder must fail before output exists.
fn validateDefinitionSequence(allocator: std.mem.Allocator, module: ir.Module) Error!void {
    if (module.definitions.len == 0) return;
    const expected = module.interfaces.len + module.dictionaries.len + module.enumerations.len +
        module.typedefs.len + module.callbacks.len + module.namespaces.len + module.includes.len;
    if (module.definitions.len != expected) return error.InvalidDefinitionSequence;
    _ = allocator;
    var interface_index: usize = 0;
    var dictionary_index: usize = 0;
    var enumeration_index: usize = 0;
    var typedef_index: usize = 0;
    var callback_index: usize = 0;
    var namespace_index: usize = 0;
    var include_index: usize = 0;
    for (module.definitions, 0..) |definition, source_order| switch (definition) {
        .interface => |item| {
            if (interface_index >= module.interfaces.len or !std.meta.eql(item, module.interfaces[interface_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            interface_index += 1;
        },
        .dictionary => |item| {
            if (dictionary_index >= module.dictionaries.len or !std.meta.eql(item, module.dictionaries[dictionary_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            dictionary_index += 1;
        },
        .enumeration => |item| {
            if (enumeration_index >= module.enumerations.len or !std.meta.eql(item, module.enumerations[enumeration_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            enumeration_index += 1;
        },
        .typedef => |item| {
            if (typedef_index >= module.typedefs.len or !std.meta.eql(item, module.typedefs[typedef_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            typedef_index += 1;
        },
        .callback => |item| {
            if (callback_index >= module.callbacks.len or !std.meta.eql(item, module.callbacks[callback_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            callback_index += 1;
        },
        .namespace => |item| {
            if (namespace_index >= module.namespaces.len or !std.meta.eql(item, module.namespaces[namespace_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            namespace_index += 1;
        },
        .include => |item| {
            if (include_index >= module.includes.len or !std.meta.eql(item, module.includes[include_index])) return error.InvalidDefinitionSequence;
            if (item.source_order) |position| if (position != source_order) return error.InvalidDefinitionSequence;
            include_index += 1;
        },
    };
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

/// WebIDL uses an empty operation name for unnamed operations and special
/// operations such as getters. Zig still requires a declaration identifier,
/// so keep the source distinction in metadata/comments while giving the
/// generated contract a reserved, deterministic name. GeneratedNames checks
/// the same spelling, preventing a hand-built IR from silently colliding with
/// the synthetic declaration.
fn emitUnnamedOperationIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ordinal: usize) Error!void {
    try emit(out, allocator, "__koko_idl_unnamed_operation");
    if (ordinal != 0) {
        var suffix: [32]u8 = undefined;
        const suffix_text = std.fmt.bufPrint(&suffix, "_overload_{d}", .{ordinal}) catch return error.OutOfMemory;
        try emit(out, allocator, suffix_text);
    }
}

fn emitOperationIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8, ordinal: usize) Error!void {
    if (name.len == 0) return emitUnnamedOperationIdentifier(out, allocator, ordinal);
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

fn emitParameterType(out: *std.ArrayList(u8), allocator: std.mem.Allocator, parameter: ir.Parameter) Error!void {
    if (parameter.variadic) {
        try emit(out, allocator, "[]const ");
        try emitType(out, allocator, parameter.ty);
    } else {
        try emitOptionalType(out, allocator, parameter.ty, parameter.optional);
    }
}

fn emitParameter(out: *std.ArrayList(u8), allocator: std.mem.Allocator, parameter: ir.Parameter) Error!void {
    try emitIdentifier(out, allocator, parameter.name);
    try emit(out, allocator, ": ");
    try emitParameterType(out, allocator, parameter);
}

fn parameterHasMetadata(parameter: ir.Parameter) bool {
    return parameter.span.start != 0 or parameter.span.end != 0 or
        parameter.extended_attributes.len != 0 or parameter.default_value != null;
}

fn emitParameters(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    parameters: []const ir.Parameter,
    indent: []const u8,
) Error!void {
    var multiline = false;
    for (parameters) |parameter| {
        if (parameterHasMetadata(parameter)) {
            multiline = true;
            break;
        }
    }
    if (multiline) {
        for (parameters) |parameter| {
            try emit(out, allocator, "\n");
            try emit(out, allocator, indent);
            if (parameter.span.start != 0 or parameter.span.end != 0) {
                try emit(out, allocator, "// idl-span=");
                const span_text = try std.fmt.allocPrint(allocator, "{d}:{d}:{d}:{d}\n", .{
                    parameter.span.start,
                    parameter.span.end,
                    parameter.span.line,
                    parameter.span.column,
                });
                defer allocator.free(span_text);
                try emit(out, allocator, span_text);
                try emit(out, allocator, indent);
            }
            for (parameter.extended_attributes) |attribute| {
                try emit(out, allocator, "// idl-attribute ");
                try emitCommentToken(out, allocator, attribute.name);
                if (attribute.value) |value| {
                    try emit(out, allocator, " = ");
                    try emitCommentToken(out, allocator, value);
                }
                if (attribute.arguments.len != 0) {
                    try emit(out, allocator, "(");
                    for (attribute.arguments, 0..) |argument, argument_index| {
                        if (argument_index != 0) try emit(out, allocator, ",");
                        try emitCommentToken(out, allocator, argument);
                    }
                    try emit(out, allocator, ")");
                }
                try emit(out, allocator, "\n");
                try emit(out, allocator, indent);
            }
            if (parameter.default_value) |default_value| {
                try emit(out, allocator, "// idl-default=");
                try emitCommentToken(out, allocator, default_value);
                try emit(out, allocator, "\n");
                try emit(out, allocator, indent);
            }
            try emitParameter(out, allocator, parameter);
            try emit(out, allocator, ",");
        }
        const close_indent = if (indent.len >= 4) indent[0 .. indent.len - 4] else "";
        try emit(out, allocator, "\n");
        try emit(out, allocator, close_indent);
        return;
    }
    for (parameters, 0..) |parameter, i| {
        if (i != 0) try emit(out, allocator, ", ");
        try emitParameter(out, allocator, parameter);
    }
}

fn emitCollectionMember(out: *std.ArrayList(u8), allocator: std.mem.Allocator, prefix: []const u8, collection_index: usize, name: []const u8) Error!void {
    try emit(out, allocator, "    pub const ");
    try emit(out, allocator, prefix);
    if (prefix.len != 0) {
        var suffix: [32]u8 = undefined;
        const suffix_text = std.fmt.bufPrint(&suffix, "_{d}_", .{collection_index}) catch return error.OutOfMemory;
        try emit(out, allocator, suffix_text);
    }
    try emit(out, allocator, name);
    try emit(out, allocator, " = ");
}

fn emitIterable(out: *std.ArrayList(u8), allocator: std.mem.Allocator, item: ir.Iterable, prefix: []const u8, collection_index: usize) Error!void {
    try emitCollectionMember(out, allocator, prefix, collection_index, "value_type");
    try emitType(out, allocator, item.value);
    try emit(out, allocator, ";\n");
    if (item.key) |key| {
        try emitCollectionMember(out, allocator, prefix, collection_index, "key_type");
        try emitType(out, allocator, key);
        try emit(out, allocator, ";\n");
        try emitCollectionMember(out, allocator, prefix, collection_index, "entry_type");
        try emit(out, allocator, "struct { key: ");
        try emitType(out, allocator, key);
        try emit(out, allocator, ", value: ");
        try emitType(out, allocator, item.value);
        try emit(out, allocator, " };\n");
    }
    try emitCollectionMember(out, allocator, prefix, collection_index, "iterator");
    try emit(out, allocator, "*const fn (");
    try emitParameters(out, allocator, item.parameters, "        ");
    try emit(out, allocator, ") *anyopaque;\n");
    if (item.async) {
        try emitCollectionMember(out, allocator, prefix, collection_index, "async_iterator");
        try emit(out, allocator, "*const fn (");
        try emitParameters(out, allocator, item.parameters, "        ");
        try emit(out, allocator, ") *anyopaque;\n");
    }
}

fn emitMaplike(out: *std.ArrayList(u8), allocator: std.mem.Allocator, members: []const ir.Member, item: ir.Maplike, prefix: []const u8, collection_index: usize) Error!void {
    try emitCollectionMember(out, allocator, prefix, collection_index, "key_type");
    try emitType(out, allocator, item.key);
    try emit(out, allocator, ";\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "value_type");
    try emitType(out, allocator, item.value);
    try emit(out, allocator, ";\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "size");
    try emit(out, allocator, "*const fn () usize;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "get");
    try emit(out, allocator, "*const fn (key: ");
    try emitType(out, allocator, item.key);
    try emit(out, allocator, ") ");
    try emitOptionalType(out, allocator, item.value, true);
    try emit(out, allocator, ";\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "has");
    try emit(out, allocator, "*const fn (key: ");
    try emitType(out, allocator, item.key);
    try emit(out, allocator, ") bool;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "keys");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "values");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "entries");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "iterator");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    if (!item.readonly) {
        if (!declaresOperation(members, "set")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "set");
            try emit(out, allocator, "*const fn (key: ");
            try emitType(out, allocator, item.key);
            try emit(out, allocator, ", value: ");
            try emitType(out, allocator, item.value);
            try emit(out, allocator, ") void;\n");
        }
        if (!declaresOperation(members, "delete")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "delete");
            try emit(out, allocator, "*const fn (key: ");
            try emitType(out, allocator, item.key);
            try emit(out, allocator, ") bool;\n");
        }
        if (!declaresOperation(members, "clear")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "clear");
            try emit(out, allocator, "*const fn () void;\n");
        }
    }
}

fn emitSetlike(out: *std.ArrayList(u8), allocator: std.mem.Allocator, members: []const ir.Member, item: ir.Setlike, prefix: []const u8, collection_index: usize) Error!void {
    try emitCollectionMember(out, allocator, prefix, collection_index, "value_type");
    try emitType(out, allocator, item.value);
    try emit(out, allocator, ";\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "size");
    try emit(out, allocator, "*const fn () usize;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "has");
    try emit(out, allocator, "*const fn (value: ");
    try emitType(out, allocator, item.value);
    try emit(out, allocator, ") bool;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "keys");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "values");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "entries");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    try emitCollectionMember(out, allocator, prefix, collection_index, "iterator");
    try emit(out, allocator, "*const fn () *anyopaque;\n");
    if (!item.readonly) {
        if (!declaresOperation(members, "add")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "add");
            try emit(out, allocator, "*const fn (value: ");
            try emitType(out, allocator, item.value);
            try emit(out, allocator, ") void;\n");
        }
        if (!declaresOperation(members, "delete")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "delete");
            try emit(out, allocator, "*const fn (value: ");
            try emitType(out, allocator, item.value);
            try emit(out, allocator, ") bool;\n");
        }
        if (!declaresOperation(members, "clear")) {
            try emitCollectionMember(out, allocator, prefix, collection_index, "clear");
            try emit(out, allocator, "*const fn () void;\n");
        }
    }
}

fn constructorOrdinal(members: []const ir.Member, index: usize) usize {
    var ordinal: usize = 0;
    for (members[0..index]) |member| switch (member) {
        .constructor => ordinal += 1,
        else => {},
    };
    return ordinal;
}

fn emitConstructor(out: *std.ArrayList(u8), allocator: std.mem.Allocator, constructor: ir.Constructor, ordinal: usize) Error!void {
    try emitMemberSourceMetadata(out, allocator, constructor.span, "    ");
    try emit(out, allocator, "    pub const ");
    try emitOperationIdentifier(out, allocator, "init", ordinal);
    try emit(out, allocator, " = *const fn (");
    try emitParameters(out, allocator, constructor.parameters, "        ");
    try emit(out, allocator, ") void;\n");
}

fn collectionCount(members: []const ir.Member) usize {
    var count: usize = 0;
    for (members) |member| switch (member) {
        .iterable, .maplike, .setlike => count += 1,
        else => {},
    };
    return count;
}

fn collectionOrdinal(members: []const ir.Member, index: usize) usize {
    var ordinal: usize = 0;
    for (members[0..index]) |member| switch (member) {
        .iterable, .maplike, .setlike => ordinal += 1,
        else => {},
    };
    return ordinal;
}

fn emitNamespace(out: *std.ArrayList(u8), allocator: std.mem.Allocator, namespace: ir.Namespace) Error!void {
    const declaration_attributes = if (namespace.effective_extended_attributes.len != 0)
        namespace.effective_extended_attributes
    else
        namespace.extended_attributes;
    try emitSourceMetadata(out, allocator, "", namespace.source_order, namespace.source_orders, namespace.source_spans);
    try emitExtendedAttributeComments(out, allocator, declaration_attributes, "");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, namespace.name);
    try emit(out, allocator, " = struct {\n");
    const qualify_collections = collectionCount(namespace.members) > 1;
    for (namespace.members, 0..) |member, index| switch (member) {
        .attribute => |attr| {
            try emitMemberSourceMetadata(out, allocator, attr.span, "    ");
            try emitAttributeFlags(out, allocator, attr, "    ");
            try emitExtendedAttributeComments(out, allocator, attr.extended_attributes, "    ");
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
            try emitMemberSourceMetadata(out, allocator, op.span, "    ");
            try emitOperationFlags(out, allocator, op, "    ");
            try emitExtendedAttributeComments(out, allocator, op.extended_attributes, "    ");
            try emit(out, allocator, "    pub const ");
            try emitOperationIdentifier(out, allocator, op.name, operationOrdinal(namespace.members, index, op.name));
            try emit(out, allocator, " = *const fn (");
            try emitParameters(out, allocator, op.parameters, "        ");
            try emit(out, allocator, ") ");
            try emitType(out, allocator, op.result);
            try emit(out, allocator, ";\n");
        },
        .constant => |constant| {
            try emitMemberSourceMetadata(out, allocator, constant.span, "    ");
            try emitExtendedAttributeComments(out, allocator, constant.extended_attributes, "    ");
            try emit(out, allocator, "    pub const ");
            try emitIdentifier(out, allocator, constant.name);
            try emit(out, allocator, ": ");
            try emitType(out, allocator, constant.ty);
            try emit(out, allocator, " = ");
            try emitConstantValue(out, allocator, constant);
            try emit(out, allocator, ";\n");
        },
        .constructor => return error.UnsupportedType,
        .iterable => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitIterable(out, allocator, item, if (qualify_collections) "iterable" else "", collectionOrdinal(namespace.members, index));
        },
        .maplike => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitMaplike(out, allocator, namespace.members, item, if (qualify_collections) "maplike" else "", collectionOrdinal(namespace.members, index));
        },
        .setlike => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitSetlike(out, allocator, namespace.members, item, if (qualify_collections) "setlike" else "", collectionOrdinal(namespace.members, index));
        },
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

fn emitDictionaryDeclaration(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, name: []const u8) Error!void {
    var selected: ?ir.Dictionary = null;
    var primary: ?ir.Dictionary = null;
    for (module.dictionaries) |item| {
        if (!std.mem.eql(u8, item.name, name)) continue;
        if (selected == null) selected = item;
        if (!item.partial and primary == null) primary = item;
    }
    const dictionary = primary orelse selected orelse return error.UnknownType;
    var merged_members: std.ArrayList(ir.DictionaryMember) = .empty;
    defer merged_members.deinit(allocator);
    var merged_attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    defer merged_attributes.deinit(allocator);
    const members = if (dictionary.materialized)
        dictionary.effective_members
    else blk: {
        for (module.dictionaries) |part| if (std.mem.eql(u8, part.name, name)) try merged_members.appendSlice(allocator, part.members);
        break :blk merged_members.items;
    };
    var merged = dictionary;
    merged.members = members;
    if (merged.effective_extended_attributes.len == 0) {
        for (module.dictionaries) |part| if (std.mem.eql(u8, part.name, name)) try merged_attributes.appendSlice(allocator, part.extended_attributes);
        merged.effective_extended_attributes = merged_attributes.items;
    }
    try emitDictionary(out, allocator, merged);
}

fn emitInterfaceDeclaration(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, name: []const u8) Error!void {
    var selected: ?ir.Interface = null;
    var primary: ?ir.Interface = null;
    for (module.interfaces) |item| {
        if (!std.mem.eql(u8, item.name, name)) continue;
        if (selected == null) selected = item;
        if (!item.partial and primary == null) primary = item;
    }
    var iface = primary orelse selected orelse return error.UnknownType;
    var merged_members: std.ArrayList(ir.Member) = .empty;
    defer merged_members.deinit(allocator);
    const members = if (iface.materialized)
        iface.effective_members
    else blk: {
        for (module.interfaces) |part| if (std.mem.eql(u8, part.name, name)) try merged_members.appendSlice(allocator, part.members);
        break :blk merged_members.items;
    };
    var merged_attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    defer merged_attributes.deinit(allocator);
    if (iface.effective_extended_attributes.len == 0) {
        for (module.interfaces) |part| if (std.mem.eql(u8, part.name, name)) try merged_attributes.appendSlice(allocator, part.extended_attributes);
        iface.effective_extended_attributes = merged_attributes.items;
    }
    const qualify_collections = collectionCount(members) > 1;
    const declaration_attributes = if (iface.effective_extended_attributes.len != 0)
        iface.effective_extended_attributes
    else
        iface.extended_attributes;
    try emitSourceMetadata(out, allocator, "", iface.source_order, iface.source_orders, iface.source_spans);
    try emitExtendedAttributeComments(out, allocator, declaration_attributes, "");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, iface.name);
    try emit(out, allocator, " = struct {\n");
    for (members, 0..) |member, member_index| switch (member) {
        .attribute => |attr| {
            try emitMemberSourceMetadata(out, allocator, attr.span, "    ");
            try emitAttributeFlags(out, allocator, attr, "    ");
            try emitExtendedAttributeComments(out, allocator, attr.extended_attributes, "    ");
            try emit(out, allocator, "    pub const ");
            try emitAttributeIdentifier(out, allocator, "get_", attr.name);
            try emit(out, allocator, " = *const fn () ");
            try emitType(out, allocator, attr.ty);
            try emit(out, allocator, ";\n");
            if (!attr.readonly) {
                try emit(out, allocator, "    pub const ");
                try emitAttributeIdentifier(out, allocator, "set_", attr.name);
                try emit(out, allocator, " = *const fn (value: ");
                try emitType(out, allocator, attr.ty);
                try emit(out, allocator, ") void;\n");
            }
        },
        .operation => |op| {
            try emitMemberSourceMetadata(out, allocator, op.span, "    ");
            try emitOperationFlags(out, allocator, op, "    ");
            try emitExtendedAttributeComments(out, allocator, op.extended_attributes, "    ");
            try emit(out, allocator, "    pub const ");
            try emitOperationIdentifier(out, allocator, op.name, operationOrdinal(members, member_index, op.name));
            try emit(out, allocator, " = *const fn (");
            try emitParameters(out, allocator, op.parameters, "        ");
            try emit(out, allocator, ") ");
            try emitType(out, allocator, op.result);
            try emit(out, allocator, ";\n");
        },
        .constant => |constant| {
            try emitMemberSourceMetadata(out, allocator, constant.span, "    ");
            try emitExtendedAttributeComments(out, allocator, constant.extended_attributes, "    ");
            try emit(out, allocator, "    pub const ");
            try emitIdentifier(out, allocator, constant.name);
            try emit(out, allocator, ": ");
            try emitType(out, allocator, constant.ty);
            try emit(out, allocator, " = ");
            try emitConstantValue(out, allocator, constant);
            try emit(out, allocator, ";\n");
        },
        .constructor => |constructor| {
            try emitMemberSourceMetadata(out, allocator, constructor.span, "    ");
            try emitExtendedAttributeComments(out, allocator, constructor.extended_attributes, "    ");
            try emitConstructor(out, allocator, constructor, constructorOrdinal(members, member_index));
        },
        .iterable => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitIterable(out, allocator, item, if (qualify_collections) "iterable" else "", collectionOrdinal(members, member_index));
        },
        .maplike => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitMaplike(out, allocator, members, item, if (qualify_collections) "maplike" else "", collectionOrdinal(members, member_index));
        },
        .setlike => |item| {
            try emitMemberSourceMetadata(out, allocator, item.span, "    ");
            try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "    ");
            try emitSetlike(out, allocator, members, item, if (qualify_collections) "setlike" else "", collectionOrdinal(members, member_index));
        },
    };
    try emit(out, allocator, "};\n");
}

fn emitNamespaceDeclaration(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, name: []const u8) Error!void {
    var selected: ?ir.Namespace = null;
    for (module.namespaces) |item| if (std.mem.eql(u8, item.name, name)) {
        if (selected == null or (selected.?.partial and !item.partial)) selected = item;
    };
    var namespace = selected orelse return error.UnknownType;
    var merged_members: std.ArrayList(ir.Member) = .empty;
    defer merged_members.deinit(allocator);
    var merged_attributes: std.ArrayList(ast.ExtendedAttribute) = .empty;
    defer merged_attributes.deinit(allocator);
    const members = if (namespace.materialized)
        namespace.effective_members
    else blk: {
        for (module.namespaces) |part| if (std.mem.eql(u8, part.name, name)) try merged_members.appendSlice(allocator, part.members);
        break :blk merged_members.items;
    };
    if (namespace.effective_extended_attributes.len == 0) {
        for (module.namespaces) |part| if (std.mem.eql(u8, part.name, name)) try merged_attributes.appendSlice(allocator, part.extended_attributes);
        namespace.effective_extended_attributes = merged_attributes.items;
    }
    namespace.members = members;
    try emitNamespace(out, allocator, namespace);
}

fn emitTypedefDeclaration(out: *std.ArrayList(u8), allocator: std.mem.Allocator, item: ir.Typedef) Error!void {
    try emitSourceMetadata(out, allocator, "", item.source_order, &.{}, &.{});
    try emitExtendedAttributeComments(out, allocator, item.extended_attributes, "");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, item.name);
    try emit(out, allocator, " = ");
    try emitType(out, allocator, item.ty);
    try emit(out, allocator, ";\n");
}

fn emitCallbackDeclaration(out: *std.ArrayList(u8), allocator: std.mem.Allocator, callback: ir.Callback) Error!void {
    try emitSourceMetadata(out, allocator, "", callback.source_order, &.{}, &.{});
    try emitExtendedAttributeComments(out, allocator, callback.extended_attributes, "");
    if (callback.constructor) try emit(out, allocator, "// idl-callback-constructor\n");
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, callback.name);
    try emit(out, allocator, " = *const fn (");
    try emitParameters(out, allocator, callback.parameters, "    ");
    try emit(out, allocator, ") ");
    try emitType(out, allocator, callback.result);
    try emit(out, allocator, ";\n");
}

const DefinitionKind = enum { interface, dictionary, enumeration, typedef, callback, namespace, include };

const OrderedDefinition = struct {
    order: usize,
    kind: DefinitionKind,
    index: usize,
    name: []const u8,
};

const ManifestEntry = struct {
    kind: []const u8,
    name: []const u8,
    related: ?[]const u8,
    id: u64,
    source_order: ?usize,
};

fn appendManifestEntry(entries: *std.ArrayList(ManifestEntry), allocator: std.mem.Allocator, kind: []const u8, name: []const u8, related: ?[]const u8, id: u64, source_order: ?usize) Error!void {
    try entries.append(allocator, .{ .kind = kind, .name = name, .related = related, .id = id, .source_order = source_order });
}

fn collectManifestEntries(allocator: std.mem.Allocator, module: ir.Module) Error![]ManifestEntry {
    var entries: std.ArrayList(ManifestEntry) = .empty;
    errdefer entries.deinit(allocator);

    if (module.definitions.len != 0) {
        for (module.definitions) |definition| switch (definition) {
            .interface => |item| try appendManifestEntry(&entries, allocator, "interface", item.name, null, item.id, item.source_order),
            .dictionary => |item| try appendManifestEntry(&entries, allocator, "dictionary", item.name, null, item.id, item.source_order),
            .enumeration => |item| try appendManifestEntry(&entries, allocator, "enum", item.name, null, item.id, item.source_order),
            .typedef => |item| try appendManifestEntry(&entries, allocator, "typedef", item.name, null, item.id, item.source_order),
            .callback => |item| try appendManifestEntry(&entries, allocator, "callback", item.name, null, item.id, item.source_order),
            .namespace => |item| try appendManifestEntry(&entries, allocator, "namespace", item.name, null, item.id, item.source_order),
            .include => |item| try appendManifestEntry(&entries, allocator, "include", item.target, item.mixin, item.id, item.source_order),
        };
        return entries.toOwnedSlice(allocator);
    }

    for (module.interfaces) |item| try appendManifestEntry(&entries, allocator, "interface", item.name, null, item.id, item.source_order);
    for (module.dictionaries) |item| try appendManifestEntry(&entries, allocator, "dictionary", item.name, null, item.id, item.source_order);
    for (module.enumerations) |item| try appendManifestEntry(&entries, allocator, "enum", item.name, null, item.id, item.source_order);
    for (module.typedefs) |item| try appendManifestEntry(&entries, allocator, "typedef", item.name, null, item.id, item.source_order);
    for (module.callbacks) |item| try appendManifestEntry(&entries, allocator, "callback", item.name, null, item.id, item.source_order);
    for (module.namespaces) |item| try appendManifestEntry(&entries, allocator, "namespace", item.name, null, item.id, item.source_order);
    for (module.includes) |item| try appendManifestEntry(&entries, allocator, "include", item.target, item.mixin, item.id, item.source_order);

    var complete = true;
    for (entries.items) |entry| if (entry.source_order == null) {
        complete = false;
        break;
    };
    if (complete) {
        std.mem.sort(ManifestEntry, entries.items, {}, struct {
            fn lessThan(_: void, left: ManifestEntry, right: ManifestEntry) bool {
                return left.source_order.? < right.source_order.?;
            }
        }.lessThan);
    }
    return entries.toOwnedSlice(allocator);
}

fn emitGeneratedManifest(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module) Error!void {
    const entries = try collectManifestEntries(allocator, module);
    defer allocator.free(entries);

    try emit(out, allocator, "pub const __koko_idl_manifest = [_]struct { kind: []const u8, name: []const u8, related: ?[]const u8, id: u64, source_order: ?usize }{\n");
    for (entries) |entry| {
        try emit(out, allocator, "    .{ .kind = ");
        try emitStringLiteral(out, allocator, entry.kind);
        try emit(out, allocator, ", .name = ");
        try emitStringLiteral(out, allocator, entry.name);
        try emit(out, allocator, ", .related = ");
        if (entry.related) |related| try emitStringLiteral(out, allocator, related) else try emit(out, allocator, "null");
        try emit(out, allocator, ", .id = ");
        const id_text = try std.fmt.allocPrint(allocator, "{d}", .{entry.id});
        defer allocator.free(id_text);
        try emit(out, allocator, id_text);
        try emit(out, allocator, ", .source_order = ");
        if (entry.source_order) |order| {
            const text = try std.fmt.allocPrint(allocator, "{d}", .{order});
            defer allocator.free(text);
            try emit(out, allocator, text);
        } else try emit(out, allocator, "null");
        try emit(out, allocator, " },\n");
    }
    try emit(out, allocator, "};\n");
}

fn orderedDefinitionLessThan(_: void, left: OrderedDefinition, right: OrderedDefinition) bool {
    return left.order < right.order;
}

/// Hand-built IR is allowed to omit `Module.definitions`, but a caller that
/// supplies source-order metadata still expects the same output contract as a
/// parser-backed module. Use the metadata only when it is complete; otherwise
/// retain the historical kind-grouped fallback instead of inventing order.
fn emitSourceOrderedArrays(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module) Error!bool {
    var ordered: std.ArrayList(OrderedDefinition) = .empty;
    defer ordered.deinit(allocator);
    var complete = true;

    for (module.interfaces, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .interface, .index = index, .name = item.name }) else complete = false;
    }
    for (module.dictionaries, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .dictionary, .index = index, .name = item.name }) else complete = false;
    }
    for (module.enumerations, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .enumeration, .index = index, .name = item.name }) else complete = false;
    }
    for (module.typedefs, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .typedef, .index = index, .name = item.name }) else complete = false;
    }
    for (module.callbacks, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .callback, .index = index, .name = item.name }) else complete = false;
    }
    for (module.namespaces, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .namespace, .index = index, .name = item.name }) else complete = false;
    }
    for (module.includes, 0..) |item, index| {
        if (item.source_order) |order| try ordered.append(allocator, .{ .order = order, .kind = .include, .index = index, .name = item.target }) else complete = false;
    }
    if (!complete) return false;

    std.mem.sort(OrderedDefinition, ordered.items, {}, orderedDefinitionLessThan);
    // A module without definitions (an empty or comment-only source) is valid.
    for (ordered.items, 0..) |item, index| {
        if (index == 0) continue;
        if (item.order == ordered.items[index - 1].order) return error.InvalidDefinitionSequence;
    }
    var emitted = std.StringHashMap(void).init(allocator);
    defer emitted.deinit();
    for (ordered.items) |item| {
        if (item.kind == .include or emitted.contains(item.name)) continue;
        try emitted.put(item.name, {});
        switch (item.kind) {
            .interface => try emitInterfaceDeclaration(out, allocator, module, item.name),
            .dictionary => try emitDictionaryDeclaration(out, allocator, module, item.name),
            .enumeration => try emitEnum(out, allocator, module.enumerations[item.index]),
            .typedef => try emitTypedefDeclaration(out, allocator, module.typedefs[item.index]),
            .callback => try emitCallbackDeclaration(out, allocator, module.callbacks[item.index]),
            .namespace => try emitNamespaceDeclaration(out, allocator, module, item.name),
            .include => unreachable,
        }
    }
    return true;
}

/// How a generated contract stores `DOMString` and `USVString`.
pub const StringEncoding = enum {
    /// Lossless: any sequence of UTF-16 code units, lone surrogates included.
    utf16,
    /// For hosts whose boundary is UTF-8, such as JSON over HTTP. A lone
    /// surrogate has no UTF-8 form, so the host must reject it.
    utf8,
};

pub const Options = struct { strings: StringEncoding = .utf16 };

/// Set for the duration of one `generateIRWithOptions` call, so that the many
/// type emitters need no extra parameter.
threadlocal var string_encoding: StringEncoding = .utf16;

pub fn generateIRWithOptions(allocator: std.mem.Allocator, doc: ir.Module, options: Options) Error![]u8 {
    const previous = string_encoding;
    string_encoding = options.strings;
    defer string_encoding = previous;
    return generateIR(allocator, doc);
}

/// Generate declarations from a validated, lowered module.
pub fn generateIR(allocator: std.mem.Allocator, doc: ir.Module) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try validateDeclarationGraph(allocator, doc);
    try validateModuleReferences(doc);
    try emit(&out, allocator, "//! Generated by koko-idl. Native contract only; no runtime conversion.\n");
    // BigInt is a canonical magnitude contract, never a fixed-width integer.
    // Keep this helper in generated output so large constants and signatures
    // remain compilable without importing a host runtime or narrowing limbs.
    try emit(&out, allocator, "pub const __koko_idl_BigInt = struct { negative: bool, limbs: []const u64 };\n\n");
    try emitGeneratedManifest(&out, allocator, doc);
    try emitEnumWireMetadata(&out, allocator, doc.enumerations);
    if (doc.definitions.len != 0) {
        var emitted: std.StringHashMap(void) = .init(allocator);
        defer emitted.deinit();
        for (doc.definitions) |definition| switch (definition) {
            .interface => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitInterfaceDeclaration(&out, allocator, doc, item.name);
            },
            .dictionary => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitDictionaryDeclaration(&out, allocator, doc, item.name);
            },
            .enumeration => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitEnum(&out, allocator, item);
            },
            .typedef => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitTypedefDeclaration(&out, allocator, item);
            },
            .callback => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitCallbackDeclaration(&out, allocator, item);
            },
            .namespace => |item| if (!emitted.contains(item.name)) {
                try emitted.put(item.name, {});
                try emitNamespaceDeclaration(&out, allocator, doc, item.name);
            },
            .include => {},
        };
        if (out.items.len > Limits.max_output_bytes) return error.OutputTooLarge;
        return out.toOwnedSlice(allocator);
    }
    if (try emitSourceOrderedArrays(&out, allocator, doc)) {
        if (out.items.len > Limits.max_output_bytes) return error.OutputTooLarge;
        return out.toOwnedSlice(allocator);
    }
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
        try emitDictionaryDeclaration(&out, allocator, doc, dictionary.name);
    }
    for (doc.interfaces, 0..) |iface, interface_index| {
        var first = true;
        if (iface.partial) {
            for (doc.interfaces) |other| if (std.mem.eql(u8, other.name, iface.name) and !other.partial) {
                first = false;
                break;
            };
        } else {
            for (doc.interfaces[0..interface_index]) |previous| if (std.mem.eql(u8, previous.name, iface.name)) {
                first = false;
                break;
            };
        }
        if (!first) continue;
        try emitInterfaceDeclaration(&out, allocator, doc, iface.name);
    }
    for (doc.typedefs) |item| {
        try emitTypedefDeclaration(&out, allocator, item);
    }
    for (doc.callbacks) |callback| {
        try emitCallbackDeclaration(&out, allocator, callback);
    }
    for (doc.namespaces, 0..) |namespace, namespace_index| {
        var first = true;
        if (namespace.partial) {
            for (doc.namespaces) |other| if (std.mem.eql(u8, other.name, namespace.name) and !other.partial) {
                first = false;
                break;
            };
        }
        for (doc.namespaces[0..namespace_index]) |previous| {
            if (std.mem.eql(u8, previous.name, namespace.name)) {
                first = false;
                break;
            }
        }
        if (!first) continue;
        try emitNamespaceDeclaration(&out, allocator, doc, namespace.name);
    }
    if (out.items.len > Limits.max_output_bytes) return error.OutputTooLarge;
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
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const add = *const fn (") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "a: i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "b: i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ") i32;") != null);
}

test "generate an exact arbitrary-precision BigInt contract and constant" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface Values { const bigint LARGE = 0x1234567890abcdef1234567890abcdef; bigint echo(bigint value); };";
    const generated = try generate(std.testing.allocator, try parser.parseDocument(arena.allocator(), source));
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const __koko_idl_BigInt = struct { negative: bool, limbs: []const u64 };") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const LARGE: __koko_idl_BigInt = .{ .negative = false, .limbs = &[_]u64{0x1234567890abcdef, 0x1234567890abcdef} }") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "value: __koko_idl_BigInt") != null);
    try expectGeneratedZigCompiles(generated);
}

test "emit lossless UTF-16 storage for DOMString contracts" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "interface X { attribute DOMString name; };");
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "[]const u16") != null);
}

test "emit records as deterministic standalone entry slices" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface X { attribute record<DOMString, sequence<long>> values; };",
    );
    const first = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(first);
    const second = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
    try std.testing.expect(std.mem.indexOf(u8, first, "get_values = *const fn () []const struct { key: []const u16, value: []const i32 };") != null);
    try expectGeneratedZigCompiles(first);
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

test "generate deterministic names for unnamed and special operations" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface Callable { undefined (DOMString value); getter DOMString (unsigned long index); };",
    );
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const __koko_idl_unnamed_operation = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const __koko_idl_unnamed_operation_overload_1 = *const fn") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-special=getter") != null);
    try expectGeneratedZigCompiles(generated);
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

test "generate resolved inheritance includes collection contracts and constructor overloads" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface Parent { long parent(); }; " ++
            "interface mixin Extra { attribute DOMString label; }; " ++
            "interface Child : Parent { constructor(long value); maplike<DOMString, long>; }; " ++
            "Child includes Extra;",
    );
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const parent = *const fn () i32;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const init = *const fn (") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "value: i32) void;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const get_label = *const fn () []const u16;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const get = *const fn (key: []const u16) ?i32;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const set = *const fn (key: []const u16, value: i32) void;") != null);
    try expectGeneratedZigCompiles(generated);
}

test "emit bounded opaque Promise BufferSource and union contracts" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface OpaqueContracts { " ++
            "readonly attribute Promise<DOMString> pending; " ++
            "readonly attribute (DOMString or BufferSource)? value; " ++
            "Promise<DOMString> fetch(BufferSource source, Uint8Array view); " ++
            "(DOMString or BufferSource)? choose((DOMString or ArrayBuffer) input); " ++
            "};",
    );
    const first = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(first);
    const second = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(second);

    try std.testing.expectEqualStrings(first, second);
    try std.testing.expect(std.mem.indexOf(u8, first, "get_pending = *const fn () *anyopaque;") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "get_value = *const fn () ?*anyopaque;") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "fetch = *const fn (") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "source: *anyopaque") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "view: *anyopaque") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, ") *anyopaque;") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "choose = *const fn (") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "input: *anyopaque") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, ") ?*anyopaque;") != null);
    try expectGeneratedZigCompiles(first);
}

test "emit source definitions in stable declaration order after typedef resolution" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "enum Color { \"red\", \"class\" }; " ++
        "typedef sequence<long> Numbers; " ++
        "callback Handler = undefined(); " ++
        "namespace Tools { undefined ping(); }; " ++
        "dictionary Options { Numbers values; }; " ++
        "interface Host { Handler register(Handler value); };";
    const generated = try generate(std.testing.allocator, try parser.parseDocument(arena.allocator(), source));
    defer std.testing.allocator.free(generated);

    const enum_position = std.mem.indexOf(u8, generated, "pub const Color") orelse unreachable;
    const typedef_position = std.mem.indexOf(u8, generated, "pub const Numbers") orelse unreachable;
    const callback_position = std.mem.indexOf(u8, generated, "pub const Handler") orelse unreachable;
    const namespace_position = std.mem.indexOf(u8, generated, "pub const Tools") orelse unreachable;
    const dictionary_position = std.mem.indexOf(u8, generated, "pub const Options") orelse unreachable;
    const interface_position = std.mem.indexOf(u8, generated, "pub const Host") orelse unreachable;
    try std.testing.expect(enum_position < typedef_position);
    try std.testing.expect(typedef_position < callback_position);
    try std.testing.expect(callback_position < namespace_position);
    try std.testing.expect(namespace_position < dictionary_position);
    try std.testing.expect(dictionary_position < interface_position);
    try std.testing.expect(std.mem.indexOf(u8, generated, "values: ?[]const i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "register = *const fn (") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "value: Handler") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ") Handler;") != null);
    try expectGeneratedZigCompiles(generated);
}

test "emit namespace collection names from collection ordinals" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const string_type = ir.Type{ .kind = .dom_string, .nullable = false, .name = "DOMString" };
    const members = [_]ir.Member{
        .{ .operation = .{ .name = "before", .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" }, .parameters = &.{} } },
        .{ .maplike = .{ .key = string_type, .value = long_type } },
        .{ .setlike = .{ .value = string_type } },
    };
    const namespaces = [_]ir.Namespace{.{ .name = "Registry", .members = &members }};
    const generated = try generateIR(std.testing.allocator, .{ .interfaces = &.{}, .namespaces = &namespaces });
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const maplike_0_key_type = []const u16;") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const setlike_1_value_type = []const u16;") != null);
    try expectGeneratedZigCompiles(generated);
}

test "reject malformed opaque IR shapes" {
    const bad_promise = ir.Type{ .kind = .promise, .nullable = false, .name = "Promise" };
    const bad_promise_members = [_]ir.Member{.{ .operation = .{
        .name = "badPromise",
        .result = bad_promise,
        .parameters = &[_]ir.Parameter{},
    } }};
    const bad_promise_interfaces = [_]ir.Interface{.{ .name = "BadPromise", .members = &bad_promise_members }};
    try std.testing.expectError(error.UnsupportedType, generateIR(std.testing.allocator, .{ .interfaces = &bad_promise_interfaces }));

    const bad_union = ir.Type{ .kind = .union_type, .nullable = false, .name = "union", .arguments = &[_]ir.Type{
        .{ .kind = .long, .nullable = false, .name = "long" },
    } };
    const bad_union_members = [_]ir.Member{.{ .operation = .{
        .name = "badUnion",
        .result = bad_union,
        .parameters = &[_]ir.Parameter{},
    } }};
    const bad_union_interfaces = [_]ir.Interface{.{ .name = "BadUnion", .members = &bad_union_members }};
    try std.testing.expectError(error.UnsupportedType, generateIR(std.testing.allocator, .{ .interfaces = &bad_union_interfaces }));
}

test "reject unknown IR references and release output on validation failure" {
    const missing = ir.Type{ .kind = .named, .nullable = false, .name = "Missing" };
    const members = [_]ir.Member{.{ .operation = .{
        .name = "lookup",
        .result = missing,
        .parameters = &[_]ir.Parameter{},
    } }};
    const interfaces = [_]ir.Interface{.{ .name = "Broken", .members = &members }};
    try std.testing.expectError(error.UnknownType, generateIR(std.testing.allocator, .{ .interfaces = &interfaces }));
}

test "emit special numeric constants and extended attribute metadata as valid Zig" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "[Exposed=Window] interface Constants { " ++
            "[Reflect] attribute DOMString value; " ++
            "const unrestricted double nan = NaN; " ++
            "const unrestricted double positive = Infinity; " ++
            "const unrestricted double negative = -Infinity; " ++
            "};",
    );
    const generated = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-attribute Exposed = Window") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-attribute Reflect") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "@import(\"std\").math.nan(f64)") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "@import(\"std\").math.inf(f64)") != null);
    try expectGeneratedZigCompiles(generated);
}

test "reject cross-kind declaration collisions in hand-built IR" {
    const interfaces = [_]ir.Interface{.{ .name = "Collision", .members = &.{} }};
    const dictionaries = [_]ir.Dictionary{.{ .name = "Collision", .members = &.{} }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .dictionaries = &dictionaries,
    }));
}

test "reject cyclic hand-built inheritance and typedef graphs" {
    const interfaces = [_]ir.Interface{
        .{ .name = "A", .members = &.{}, .inheritance = "B" },
        .{ .name = "B", .members = &.{}, .inheritance = "A" },
    };
    try std.testing.expectError(error.InheritanceCycle, generateIR(std.testing.allocator, .{ .interfaces = &interfaces }));

    const dictionaries = [_]ir.Dictionary{
        .{ .name = "Left", .members = &.{}, .inheritance = "Right" },
        .{ .name = "Right", .members = &.{}, .inheritance = "Left" },
    };
    try std.testing.expectError(error.InvalidDictionaryInheritanceCycle, generateIR(std.testing.allocator, .{ .interfaces = &[_]ir.Interface{}, .dictionaries = &dictionaries }));

    const typedefs = [_]ir.Typedef{
        .{ .name = "First", .ty = .{ .kind = .named, .nullable = false, .name = "Second" } },
        .{ .name = "Second", .ty = .{ .kind = .named, .nullable = false, .name = "First" } },
    };
    try std.testing.expectError(error.TypedefCycle, generateIR(std.testing.allocator, .{ .interfaces = &[_]ir.Interface{}, .typedefs = &typedefs }));
}

fn expectGeneratedZigCompiles(generated: []const u8) !void {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{ .sub_path = "generated.zig", .data = generated });

    const result = try std.process.run(std.testing.allocator, std.testing.io, .{
        .argv = &.{ "zig", "test", "generated.zig" },
        .cwd = .{ .dir = temporary.dir },
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);

    switch (result.term) {
        .exited => |code| {
            if (code != 0) {
                std.debug.print("generated Zig failed to compile:\n{s}\n", .{result.stderr});
                return error.TestUnexpectedResult;
            }
        },
        else => return error.TestUnexpectedResult,
    }
}

test "generateIR fixture is deterministic and compiles as standalone Zig" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const string_type = ir.Type{ .kind = .dom_string, .nullable = false, .name = "DOMString" };
    const options_type = ir.Type{ .kind = .named, .nullable = false, .name = "Options" };

    const dictionary_members = [_]ir.DictionaryMember{
        .{ .name = "fn", .ty = long_type, .required = false, .default_value = "42" },
        .{ .name = "label", .ty = string_type, .required = false },
    };
    const enum_values = [_][]const u8{ "\"red\"", "\"class\"" };
    const interface_members = [_]ir.Member{
        .{ .attribute = .{ .name = "value", .ty = long_type, .readonly = false } },
        .{ .constant = .{ .name = "max", .ty = long_type, .value = "42" } },
        .{ .operation = .{
            .name = "sum",
            .result = long_type,
            .parameters = &[_]ir.Parameter{
                .{ .name = "seed", .ty = long_type, .optional = true, .default_value = "0" },
                .{ .name = "parts", .ty = string_type, .variadic = true },
            },
        } },
        .{ .operation = .{
            .name = "lookup",
            .result = options_type,
            .parameters = &[_]ir.Parameter{.{ .name = "key", .ty = long_type }},
        } },
        .{ .operation = .{
            .name = "lookup",
            .result = options_type,
            .parameters = &[_]ir.Parameter{.{ .name = "key", .ty = string_type }},
        } },
        .{ .constructor = .{ .parameters = &[_]ir.Parameter{.{ .name = "options", .ty = options_type, .optional = true }} } },
        .{ .constructor = .{ .parameters = &[_]ir.Parameter{.{ .name = "count", .ty = long_type }} } },
        .{ .iterable = .{ .value = string_type, .async = true } },
        .{ .maplike = .{ .key = string_type, .value = long_type } },
        .{ .setlike = .{ .value = string_type } },
    };
    const callback_parameters = [_]ir.Parameter{.{ .name = "options", .ty = options_type, .optional = true }};
    const namespace_members = [_]ir.Member{.{ .operation = .{ .name = "ping", .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" }, .parameters = &.{} } }};
    const interfaces = [_]ir.Interface{.{ .name = "Widget", .members = &interface_members }};
    const dictionaries = [_]ir.Dictionary{.{ .name = "Options", .members = &dictionary_members }};
    const enumerations = [_]ir.Enumeration{.{ .name = "Color", .values = &enum_values }};
    const typedefs = [_]ir.Typedef{.{ .name = "Count", .ty = long_type }};
    const callbacks = [_]ir.Callback{.{ .name = "Notifier", .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" }, .parameters = &callback_parameters }};
    const namespaces = [_]ir.Namespace{.{ .name = "Global", .members = &namespace_members }};
    const module = ir.Module{
        .interfaces = &interfaces,
        .dictionaries = &dictionaries,
        .enumerations = &enumerations,
        .typedefs = &typedefs,
        .callbacks = &callbacks,
        .namespaces = &namespaces,
    };

    const first = try generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(first);
    const second = try generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
    try std.testing.expect(std.mem.indexOf(u8, first, "seed: ?i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "parts: []const []const u16") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "lookup_overload_1") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "init_overload_1") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "@\"fn\": ?i32") != null);
    try expectGeneratedZigCompiles(first);
}

test "reject stale declaration manifests before emitting partial output" {
    const interfaces = [_]ir.Interface{.{ .name = "OnlyInterface", .members = &.{} }};
    const dictionaries = [_]ir.Dictionary{.{ .name = "Options", .members = &.{} }};
    const definitions = [_]ir.Definition{.{ .interface = interfaces[0] }};
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .dictionaries = &dictionaries,
        .definitions = &definitions,
    }));
}

test "reject reordered and stale same-kind declaration manifests" {
    const first = ir.Interface{ .name = "First", .members = &.{} };
    const second = ir.Interface{ .name = "Second", .members = &.{} };
    const interfaces = [_]ir.Interface{ first, second };
    const reordered = [_]ir.Definition{ .{ .interface = second }, .{ .interface = first } };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .definitions = &reordered,
    }));

    const first_member = [_]ir.Member{.{ .operation = .{
        .name = "one",
        .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" },
        .parameters = &.{},
    } }};
    const stale_member = [_]ir.Member{.{ .operation = .{
        .name = "two",
        .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" },
        .parameters = &.{},
    } }};
    const current = [_]ir.Interface{.{ .name = "Stable", .members = &first_member }};
    const stale = [_]ir.Definition{.{ .interface = .{ .name = "Stable", .members = &stale_member } }};
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &current,
        .definitions = &stale,
    }));
}

test "reject source-order metadata drift before emitting a contract" {
    const first = ir.Interface{ .name = "First", .members = &.{}, .source_order = 2 };
    const second = ir.Interface{ .name = "Second", .members = &.{}, .source_order = 0 };
    const interfaces = [_]ir.Interface{ first, second };
    const definitions = [_]ir.Definition{ .{ .interface = first }, .{ .interface = second } };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .definitions = &definitions,
    }));
}

test "reject partial, duplicate, and gapped top-level source metadata" {
    const partial = [_]ir.Interface{
        .{ .name = "First", .members = &.{}, .source_order = 0 },
        .{ .name = "Second", .members = &.{} },
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &partial,
    }));

    const duplicate = [_]ir.Interface{
        .{ .name = "First", .members = &.{}, .source_order = 0 },
        .{ .name = "Second", .members = &.{}, .source_order = 0 },
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &duplicate,
    }));

    const gapped = [_]ir.Interface{
        .{ .name = "First", .members = &.{}, .source_order = 0 },
        .{ .name = "Second", .members = &.{}, .source_order = 2 },
    };
    const gapped_definitions = [_]ir.Definition{
        .{ .interface = gapped[0] },
        .{ .interface = gapped[1] },
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &gapped,
        .definitions = &gapped_definitions,
    }));
}

test "reject generated member collisions and malformed source identifiers" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const members = [_]ir.Member{
        .{ .operation = .{ .name = "value_type", .result = long_type, .parameters = &.{} } },
        .{ .iterable = .{ .value = long_type } },
    };
    const collision = [_]ir.Interface{.{ .name = "Collision", .members = &members }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{ .interfaces = &collision }));

    const malformed = [_]ir.Interface{.{ .name = "not valid", .members = &.{} }};
    try std.testing.expectError(error.InvalidIdentifier, generateIR(std.testing.allocator, .{ .interfaces = &malformed }));
}

test "reject collisions with the unnamed operation contract name" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const members = [_]ir.Member{
        .{ .operation = .{ .name = "__koko_idl_unnamed_operation", .result = long_type, .parameters = &.{} } },
        .{ .operation = .{ .name = "", .result = long_type, .parameters = &.{} } },
    };
    const interfaces = [_]ir.Interface{.{ .name = "Collision", .members = &members }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{ .interfaces = &interfaces }));
}

test "reject duplicate dictionary fields before emitting a contract" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const members = [_]ir.DictionaryMember{
        .{ .name = "value", .ty = long_type, .required = false },
        .{ .name = "value", .ty = long_type, .required = true },
    };
    const dictionaries = [_]ir.Dictionary{.{ .name = "Options", .members = &members }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .dictionaries = &dictionaries,
    }));
}

test "escape enum values into valid deterministic Zig identifiers" {
    const values = [_][]const u8{ "\"a\\\"b\"", "\"line-break\"" };
    const enumerations = [_]ir.Enumeration{.{ .name = "Labels", .values = &values }};
    const generated = try generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .enumerations = &enumerations,
    });
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "@\"a\\\\\\\"b\"") != null);
    try expectGeneratedZigCompiles(generated);
}

test "merge namespace metadata in manifest and array-only generation paths" {
    const primary_attributes = [_]ast.ExtendedAttribute{.{ .name = "Exposed", .value = "Window" }};
    const partial_attributes = [_]ast.ExtendedAttribute{.{ .name = "SecureContext" }};
    const primary = ir.Namespace{ .name = "Tools", .members = &.{}, .extended_attributes = &primary_attributes };
    const partial = ir.Namespace{ .name = "Tools", .members = &.{}, .partial = true, .extended_attributes = &partial_attributes };
    const namespaces = [_]ir.Namespace{ primary, partial };

    const array_only = try generateIR(std.testing.allocator, .{ .interfaces = &.{}, .namespaces = &namespaces });
    defer std.testing.allocator.free(array_only);
    try std.testing.expect(std.mem.indexOf(u8, array_only, "// idl-attribute Exposed = Window") != null);
    try std.testing.expect(std.mem.indexOf(u8, array_only, "// idl-attribute SecureContext") != null);

    const definitions = [_]ir.Definition{ .{ .namespace = primary }, .{ .namespace = partial } };
    const manifest = try generateIR(std.testing.allocator, .{ .interfaces = &.{}, .namespaces = &namespaces, .definitions = &definitions });
    defer std.testing.allocator.free(manifest);
    try std.testing.expectEqualStrings(array_only, manifest);
}

test "reject manifest with mismatched include pairs" {
    const interfaces = [_]ir.Interface{
        .{ .name = "Host", .members = &.{} },
        .{ .name = "First", .members = &.{}, .mixin = true },
        .{ .name = "Second", .members = &.{}, .mixin = true },
    };
    const includes = [_]ir.Include{
        .{ .target = "Host", .mixin = "First" },
        .{ .target = "Host", .mixin = "Second" },
    };
    const definitions = [_]ir.Definition{
        .{ .interface = interfaces[0] },
        .{ .interface = interfaces[1] },
        .{ .interface = interfaces[2] },
        .{ .include = includes[0] },
        .{ .include = .{ .target = "Host", .mixin = "Wrong" } },
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .includes = &includes,
        .definitions = &definitions,
    }));
}

test "validate generated names across partial namespace declarations" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const primary_members = [_]ir.Member{.{ .attribute = .{ .name = "value", .ty = long_type, .readonly = false } }};
    const partial_members = [_]ir.Member{.{ .attribute = .{ .name = "value", .ty = long_type, .readonly = false } }};
    const namespaces = [_]ir.Namespace{
        .{ .name = "Tools", .members = &primary_members },
        .{ .name = "Tools", .members = &partial_members, .partial = true },
    };
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .namespaces = &namespaces,
    }));
}

test "reject duplicate includes before mixin materialization" {
    const interfaces = [_]ir.Interface{
        .{ .name = "Host", .members = &.{} },
        .{ .name = "Extras", .members = &.{}, .mixin = true },
    };
    const includes = [_]ir.Include{
        .{ .target = "Host", .mixin = "Extras" },
        .{ .target = "Host", .mixin = "Extras" },
    };
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .includes = &includes,
    }));
}

test "reject invalid parameter tails and duplicate generated parameter names" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const invalid_tail = [_]ir.Parameter{
        .{ .name = "rest", .ty = long_type, .variadic = true },
        .{ .name = "after", .ty = long_type },
    };
    const tail_members = [_]ir.Member{.{ .operation = .{
        .name = "call",
        .result = long_type,
        .parameters = &invalid_tail,
    } }};
    const tail_interfaces = [_]ir.Interface{.{ .name = "Tail", .members = &tail_members }};
    try std.testing.expectError(error.InvalidParameterList, generateIR(std.testing.allocator, .{ .interfaces = &tail_interfaces }));

    const duplicate_parameters = [_]ir.Parameter{
        .{ .name = "value", .ty = long_type },
        .{ .name = "value", .ty = long_type },
    };
    const duplicate_members = [_]ir.Member{.{ .operation = .{
        .name = "call",
        .result = long_type,
        .parameters = &duplicate_parameters,
    } }};
    const duplicate_interfaces = [_]ir.Interface{.{ .name = "Duplicate", .members = &duplicate_members }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{ .interfaces = &duplicate_interfaces }));
}

test "escape control bytes in generated enum identifiers" {
    const values = [_][]const u8{"\"a\x01b\""};
    const enumerations = [_]ir.Enumeration{.{ .name = "Labels", .values = &values }};
    const generated = try generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .enumerations = &enumerations,
    });
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "@\"a\\x01b\"") != null);
    try expectGeneratedZigCompiles(generated);
}

test "escape non-ASCII bytes in generated enum identifiers" {
    const values = [_][]const u8{"\"a\x80b\""};
    const enumerations = [_]ir.Enumeration{.{ .name = "BinaryLabels", .values = &values }};
    const generated = try generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .enumerations = &enumerations,
    });
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "@\"a\\x80b\"") != null);
    try expectGeneratedZigCompiles(generated);
}

test "preserve source metadata and avoid duplicate nullable layers" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const nullable_long = ir.Type{ .kind = .long, .nullable = true, .name = "long" };
    const members = [_]ir.Member{
        .{ .attribute = .{ .name = "value", .ty = nullable_long, .readonly = false, .inherit = true, .static = true, .stringifier = true } },
        .{ .operation = .{
            .name = "lookup",
            .result = nullable_long,
            .parameters = &[_]ir.Parameter{.{ .name = "key", .ty = nullable_long, .optional = true }},
            .static = true,
            .special = "getter",
        } },
    };
    const spans = [_]ast.Span{
        .{ .start = 10, .end = 20, .line = 1, .column = 11 },
        .{ .start = 40, .end = 50, .line = 2, .column = 1 },
    };
    const interfaces = [_]ir.Interface{.{
        .name = "Contracts",
        .members = &members,
        .source_order = 4,
        .source_orders = &[_]usize{ 1, 4 },
        .source_spans = &spans,
    }};
    const generated = try generateIR(std.testing.allocator, .{ .interfaces = &interfaces });
    defer std.testing.allocator.free(generated);

    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-source-order=1") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-source-order=4") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-span=10:20:1:11") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-inherit") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "// idl-special=getter") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "key: ?i32") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "??i32") == null);
    try expectGeneratedZigCompiles(generated);

    _ = long_type;
}

test "reject incomplete or reordered declaration source metadata" {
    const ordered = [_]usize{ 2, 4 };
    const one_span = [_]ast.Span{.{ .start = 10, .end = 20, .line = 1, .column = 1 }};
    const interface_with_missing_span = [_]ir.Interface{.{
        .name = "MissingSpan",
        .members = &.{},
        .source_orders = &ordered,
        .source_spans = &one_span,
    }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &interface_with_missing_span,
    }));

    const reversed_orders = [_]usize{ 4, 2 };
    const matching_spans = [_]ast.Span{
        .{ .start = 10, .end = 20, .line = 1, .column = 1 },
        .{ .start = 30, .end = 40, .line = 2, .column = 1 },
    };
    const interface_with_reversed_order = [_]ir.Interface{.{
        .name = "ReversedOrder",
        .members = &.{},
        .source_orders = &reversed_orders,
        .source_spans = &matching_spans,
    }};
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interface_with_reversed_order,
    }));

    const reversed_spans = [_]ast.Span{
        .{ .start = 30, .end = 40, .line = 2, .column = 1 },
        .{ .start = 10, .end = 20, .line = 1, .column = 1 },
    };
    const interface_with_reversed_spans = [_]ir.Interface{.{
        .name = "ReversedSpan",
        .members = &.{},
        .source_orders = &ordered,
        .source_spans = &reversed_spans,
    }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &interface_with_reversed_spans,
    }));
}

test "reject malformed nested source metadata before emission" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };

    const invalid_member = [_]ir.Member{.{ .attribute = .{
        .name = "value",
        .ty = long_type,
        .readonly = false,
        .span = .{ .start = 20, .end = 19, .line = 2, .column = 1 },
    } }};
    const member_interface = [_]ir.Interface{.{ .name = "BrokenMember", .members = &invalid_member }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &member_interface,
    }));

    const invalid_parameter = [_]ir.Parameter{.{
        .name = "value",
        .ty = long_type,
        .span = .{ .start = 30, .end = 35, .line = 0, .column = 4 },
    }};
    const invalid_operation = [_]ir.Member{.{ .operation = .{
        .name = "call",
        .result = long_type,
        .parameters = &invalid_parameter,
    } }};
    const parameter_interface = [_]ir.Interface{.{ .name = "BrokenParameter", .members = &invalid_operation }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &parameter_interface,
    }));

    const invalid_nested_type = ir.Type{
        .kind = .sequence,
        .nullable = false,
        .name = "sequence",
        .arguments = &[_]ir.Type{.{
            .kind = .long,
            .nullable = false,
            .name = "long",
            .span = .{ .start = 40, .end = 45, .line = 0, .column = 3 },
        }},
    };
    const invalid_type_member = [_]ir.Member{.{ .attribute = .{
        .name = "values",
        .ty = invalid_nested_type,
        .readonly = false,
    } }};
    const type_interface = [_]ir.Interface{.{ .name = "BrokenType", .members = &invalid_type_member }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &type_interface,
    }));

    const invalid_dictionary_member = [_]ir.DictionaryMember{.{
        .name = "count",
        .ty = long_type,
        .required = false,
        .span = .{ .start = 50, .end = 49, .line = 3, .column = 1 },
    }};
    const dictionary = [_]ir.Dictionary{.{ .name = "BrokenDictionary", .members = &invalid_dictionary_member }};
    try std.testing.expectError(error.InvalidSourceSpan, generateIR(std.testing.allocator, .{
        .interfaces = &.{},
        .dictionaries = &dictionary,
    }));
}

test "reject a primary source order absent from merged metadata" {
    const source_orders = [_]usize{ 1, 4 };
    const interfaces = [_]ir.Interface{.{
        .name = "Drifted",
        .members = &.{},
        .source_order = 2,
        .source_orders = &source_orders,
    }};
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
    }));
}

test "emit complete hand-built modules in source order when manifest is absent" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const enum_values = [_][]const u8{"\"ready\""};
    const enumerations = [_]ir.Enumeration{.{ .name = "State", .values = &enum_values, .source_order = 2 }};
    const typedefs = [_]ir.Typedef{.{ .name = "Count", .ty = long_type, .source_order = 0 }};
    const interfaces = [_]ir.Interface{.{ .name = "Host", .members = &.{}, .source_order = 1 }};
    const namespaces = [_]ir.Namespace{.{ .name = "Tools", .members = &.{}, .source_order = 3 }};
    const generated = try generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
        .enumerations = &enumerations,
        .typedefs = &typedefs,
        .namespaces = &namespaces,
    });
    defer std.testing.allocator.free(generated);

    const typedef_position = std.mem.indexOf(u8, generated, "pub const Count") orelse unreachable;
    const interface_position = std.mem.indexOf(u8, generated, "pub const Host") orelse unreachable;
    const enum_position = std.mem.indexOf(u8, generated, "pub const State") orelse unreachable;
    const namespace_position = std.mem.indexOf(u8, generated, "pub const Tools") orelse unreachable;
    try std.testing.expect(typedef_position < interface_position);
    try std.testing.expect(interface_position < enum_position);
    try std.testing.expect(enum_position < namespace_position);
    try expectGeneratedZigCompiles(generated);
}

test "reject ambiguous hand-built source order metadata" {
    const interfaces = [_]ir.Interface{
        .{ .name = "First", .members = &.{}, .source_order = 7 },
        .{ .name = "Second", .members = &.{}, .source_order = 7 },
    };
    try std.testing.expectError(error.InvalidDefinitionSequence, generateIR(std.testing.allocator, .{ .interfaces = &interfaces }));
}

test "pair declaration metadata and retain member and collection spans" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const operation_parameters = [_]ir.Parameter{.{
        .name = "value",
        .ty = long_type,
        .span = .{ .start = 35, .end = 39, .line = 3, .column = 5 },
    }};
    const members = [_]ir.Member{
        .{ .operation = .{
            .name = "call",
            .result = long_type,
            .parameters = &operation_parameters,
            .span = .{ .start = 30, .end = 45, .line = 3, .column = 1 },
        } },
        .{ .maplike = .{
            .key = long_type,
            .value = long_type,
            .span = .{ .start = 50, .end = 70, .line = 4, .column = 1 },
        } },
    };
    const interfaces = [_]ir.Interface{.{
        .name = "Registry",
        .members = &members,
        .source_orders = &[_]usize{ 4, 9 },
        .source_spans = &[_]ast.Span{
            .{ .start = 10, .end = 20, .line = 1, .column = 1 },
            .{ .start = 80, .end = 90, .line = 6, .column = 1 },
        },
    }};
    const generated = try generateIR(std.testing.allocator, .{ .interfaces = &interfaces });
    defer std.testing.allocator.free(generated);

    const first_order = std.mem.indexOf(u8, generated, "// idl-source-order=4") orelse unreachable;
    const first_span = std.mem.indexOf(u8, generated, "// idl-span=10:20:1:1") orelse unreachable;
    const second_order = std.mem.indexOf(u8, generated, "// idl-source-order=9") orelse unreachable;
    const second_span = std.mem.indexOf(u8, generated, "// idl-span=80:90:6:1") orelse unreachable;
    try std.testing.expect(first_order < first_span);
    try std.testing.expect(first_span < second_order);
    try std.testing.expect(second_order < second_span);

    const operation_span = std.mem.indexOf(u8, generated, "// idl-span=30:45:3:1") orelse unreachable;
    const parameter_span = std.mem.indexOf(u8, generated, "// idl-span=35:39:3:5") orelse unreachable;
    const collection_span = std.mem.indexOf(u8, generated, "// idl-span=50:70:4:1") orelse unreachable;
    const call_name = std.mem.indexOf(u8, generated, "pub const call =") orelse unreachable;
    const collection_name = std.mem.indexOf(u8, generated, "pub const key_type =") orelse unreachable;
    try std.testing.expect(operation_span < call_name);
    try std.testing.expect(call_name < parameter_span);
    try std.testing.expect(collection_span < collection_name);
    try expectGeneratedZigCompiles(generated);
}

test "retain callback and namespace member metadata in compilable output" {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const callback_parameters = [_]ir.Parameter{.{
        .name = "value",
        .ty = long_type,
        .span = .{ .start = 12, .end = 17, .line = 1, .column = 20 },
    }};
    const namespace_parameters = [_]ir.Parameter{.{
        .name = "count",
        .ty = long_type,
        .span = .{ .start = 45, .end = 50, .line = 2, .column = 22 },
    }};
    const namespace_members = [_]ir.Member{.{ .operation = .{
        .name = "ping",
        .result = .{ .kind = .undefined, .nullable = false, .name = "undefined" },
        .parameters = &namespace_parameters,
        .span = .{ .start = 40, .end = 55, .line = 2, .column = 1 },
    } }};
    const callbacks = [_]ir.Callback{.{
        .name = "Handler",
        .result = long_type,
        .parameters = &callback_parameters,
        .source_order = 0,
    }};
    const namespaces = [_]ir.Namespace{.{
        .name = "Tools",
        .members = &namespace_members,
        .source_order = 1,
    }};
    const generated = try generateIR(std.testing.allocator, .{ .interfaces = &.{}, .callbacks = &callbacks, .namespaces = &namespaces });
    defer std.testing.allocator.free(generated);

    const callback_parameter_span = std.mem.indexOf(u8, generated, "// idl-span=12:17:1:20") orelse unreachable;
    const handler = std.mem.indexOf(u8, generated, "pub const Handler =") orelse unreachable;
    const namespace_member_span = std.mem.indexOf(u8, generated, "// idl-span=40:55:2:1") orelse unreachable;
    const tools = std.mem.indexOf(u8, generated, "pub const Tools =") orelse unreachable;
    const namespace_parameter_span = std.mem.indexOf(u8, generated, "// idl-span=45:50:2:22") orelse unreachable;
    const ping = std.mem.indexOf(u8, generated, "pub const ping =") orelse unreachable;
    const callback_parameter_name = std.mem.indexOf(u8, generated, "value: i32") orelse unreachable;
    try std.testing.expect(handler < callback_parameter_span);
    try std.testing.expect(callback_parameter_span < callback_parameter_name);
    try std.testing.expect(namespace_member_span < ping);
    try std.testing.expect(ping < namespace_parameter_span);
    try std.testing.expect(tools < ping);
    try expectGeneratedZigCompiles(generated);
}

test "emit a deterministic source manifest with include relationships" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(
        arena.allocator(),
        "interface mixin Extras {}; interface Host {}; Host includes Extras;",
    );
    const lowered = try ir.lower(arena.allocator(), doc);

    const first = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(first);
    const second = try generate(std.testing.allocator, doc);
    defer std.testing.allocator.free(second);

    try std.testing.expectEqualStrings(first, second);
    const manifest = std.mem.indexOf(u8, first, "pub const __koko_idl_manifest") orelse unreachable;
    const extras = std.mem.indexOf(u8, first, ".kind = \"interface\", .name = \"Extras\"") orelse unreachable;
    const host = std.mem.indexOf(u8, first, ".kind = \"interface\", .name = \"Host\"") orelse unreachable;
    const include = std.mem.indexOf(u8, first, ".kind = \"include\", .name = \"Host\", .related = \"Extras\"") orelse unreachable;
    try std.testing.expect(manifest < extras);
    try std.testing.expect(extras < host);
    try std.testing.expect(host < include);
    try std.testing.expect(std.mem.indexOf(u8, first, ".source_order = 2") != null);
    const stable_id = try std.fmt.allocPrint(std.testing.allocator, ".id = {d}", .{lowered.interfaces[0].id});
    defer std.testing.allocator.free(stable_id);
    try std.testing.expect(std.mem.indexOf(u8, first, stable_id) != null);
    try expectGeneratedZigCompiles(first);
}

test "reject declarations colliding with generated manifest metadata" {
    const interfaces = [_]ir.Interface{.{ .name = "__koko_idl_manifest", .members = &.{} }};
    try std.testing.expectError(error.DuplicateDefinition, generateIR(std.testing.allocator, .{
        .interfaces = &interfaces,
    }));
}

fn generatedCodeAllocationFailureScenario(allocator: std.mem.Allocator) !void {
    const long_type = ir.Type{ .kind = .long, .nullable = false, .name = "long" };
    const members = [_]ir.Member{
        .{ .attribute = .{ .name = "value", .ty = long_type, .readonly = false } },
        .{ .operation = .{ .name = "call", .result = long_type, .parameters = &.{} } },
        .{ .iterable = .{ .value = long_type } },
    };
    const interfaces = [_]ir.Interface{.{ .name = "Host", .members = &members }};
    const dictionaries = [_]ir.Dictionary{.{
        .name = "Options",
        .members = &[_]ir.DictionaryMember{.{ .name = "count", .ty = long_type, .required = false }},
    }};
    const enum_values = [_][]const u8{"\"ready\""};
    const enumerations = [_]ir.Enumeration{.{ .name = "State", .values = &enum_values }};
    const typedefs = [_]ir.Typedef{.{ .name = "Count", .ty = long_type }};
    const callbacks = [_]ir.Callback{.{ .name = "Handler", .result = long_type, .parameters = &.{} }};
    const namespace_members = [_]ir.Member{.{ .operation = .{ .name = "ping", .result = long_type, .parameters = &.{} } }};
    const namespaces = [_]ir.Namespace{.{ .name = "Tools", .members = &namespace_members }};

    const generated = try generateIR(allocator, .{
        .interfaces = &interfaces,
        .dictionaries = &dictionaries,
        .enumerations = &enumerations,
        .typedefs = &typedefs,
        .callbacks = &callbacks,
        .namespaces = &namespaces,
    });
    allocator.free(generated);
}

test "generateIR releases validation and manifest allocations on failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generatedCodeAllocationFailureScenario, .{});
}

test "generate compilable output for empty modules and nested sequences" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sources = [_][]const u8{
        "",
        "  \n\t",
        "// only a comment\n",
        "dictionary D { sequence<sequence<long>> matrix; };",
    };
    for (sources) |source| {
        const generated = try generate(std.testing.allocator, try parser.parseDocument(arena.allocator(), source));
        defer std.testing.allocator.free(generated);
        try expectGeneratedZigCompiles(generated);
    }
}

test "generate an enumeration containing the empty string" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const idl = "enum ResponseType { \"\", \"blob\", \"with space\" }; dictionary D { ResponseType type = \"\"; };";
    const generated = try generate(std.testing.allocator, try parser.parseDocument(arena.allocator(), idl));
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "enum { " ++ empty_enum_value_name ++ ", blob, ") != null);
    try expectGeneratedZigCompiles(generated);
}

test "output limit accepts the boundary and rejects growth beyond it" {
    try std.testing.expect(outputAppendFits(Limits.max_output_bytes - 1, 1));
    try std.testing.expect(outputAppendFits(Limits.max_output_bytes, 0));
    try std.testing.expect(!outputAppendFits(Limits.max_output_bytes, 1));
    try std.testing.expect(!outputAppendFits(Limits.max_output_bytes + 1, 0));
}

test "enum empty-string mapping avoids reserved sentinel collisions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const idl = "enum ResponseType { \"\", \"__koko_idl_empty\", \"__koko_idl_empty_1\" };";
    const generated = try generate(std.testing.allocator, try parser.parseDocument(arena.allocator(), idl));
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "enum { __koko_idl_empty_2, __koko_idl_empty, __koko_idl_empty_1 }") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".name = \"ResponseType\", .values = &[_][]const u8{\"\", \"__koko_idl_empty\", \"__koko_idl_empty_1\"}") != null);
    try expectGeneratedZigCompiles(generated);
}

test "UTF-8 strings are an explicit option that does not leak into later calls" {
    const parser = @import("parser.zig");
    const semantic = @import("semantic.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const idl = "typedef sequence<USVString> Names; dictionary D { required DOMString name; DOMString? nickname; " ++
        "record<DOMString, long> scores; Names names; sequence<unsigned short> units; };";
    const document = try parser.parseDocument(arena.allocator(), idl);
    try semantic.analyze(document);
    const module = try ir.lower(arena.allocator(), document);

    const utf8 = try generateIRWithOptions(std.testing.allocator, module, .{ .strings = .utf8 });
    defer std.testing.allocator.free(utf8);
    try std.testing.expect(std.mem.indexOf(u8, utf8, "name: []const u8,") != null);
    try std.testing.expect(std.mem.indexOf(u8, utf8, "key: []const u8, value: i32") != null);
    // Numeric sequences keep their width.
    try std.testing.expect(std.mem.indexOf(u8, utf8, "units: ?[]const u16,") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, utf8, "[]const u16"));
    try expectGeneratedZigCompiles(utf8);

    const utf16 = try generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(utf16);
    try std.testing.expect(std.mem.indexOf(u8, utf16, "name: []const u16,") != null);
}
