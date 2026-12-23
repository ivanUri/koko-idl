//! Source-backed WebIDL parser.
//! Unsupported input is rejected explicitly; the parser never skips unknown
//! definitions or members in order to manufacture a successful AST.
const std = @import("std");
const lexer = @import("lexer.zig");
const ast = @import("ast.zig");
const diagnostic = @import("diagnostic.zig");

fn withMemberSpan(member: ast.Member, span: ast.Span) ast.Member {
    var result = member;
    switch (result) {
        .attribute => result.attribute.span = span,
        .operation => result.operation.span = span,
        .constant => result.constant.span = span,
        .constructor => result.constructor.span = span,
        .iterable => result.iterable.span = span,
        .maplike => result.maplike.span = span,
        .setlike => result.setlike.span = span,
    }
    return result;
}

pub const Limits = struct {
    pub const max_source_bytes: usize = 64 * 1024 * 1024;
    pub const max_tokens: usize = 2_000_000;
    pub const max_definitions: usize = 100_000;
};

pub const Error = lexer.Error || error{ UnexpectedToken, UnsupportedSyntax, TooManyDefinitions, TooManyTokens, SourceTooLarge, NestingTooDeep, OutOfMemory };

pub const Summary = struct {
    interfaces: usize = 0,
    attributes: usize = 0,
    operations: usize = 0,
};

const Parser = struct {
    scanner: lexer.Scanner,
    current: lexer.Token,
    last_end: usize,
    allocator: std.mem.Allocator,
    recovery_report: ?*diagnostic.Report = null,
    recovery_path: ?[]const u8 = null,
    recovery_first_error: ?Error = null,
    type_depth: usize = 0,
    token_count: usize = 1,

    fn init(allocator: std.mem.Allocator, source: []const u8) Error!Parser {
        if (source.len > Limits.max_source_bytes) return error.SourceTooLarge;
        var scanner = lexer.Scanner.init(source);
        const current = try scanner.next();
        return .{ .scanner = scanner, .current = current, .last_end = 0, .allocator = allocator };
    }

    fn take(self: *Parser) Error!void {
        if (self.token_count >= Limits.max_tokens) return error.TooManyTokens;
        self.token_count += 1;
        self.last_end = self.current.offset + self.current.lexeme.len;
        self.current = try self.scanner.next();
    }

    fn matches(self: *const Parser, literal: []const u8) bool {
        return std.mem.eql(u8, self.current.lexeme, literal);
    }

    fn expect(self: *Parser, literal: []const u8) Error!void {
        if (!self.matches(literal)) return error.UnexpectedToken;
        try self.take();
    }

    fn finishSpan(self: *const Parser, start: ast.Span) ast.Span {
        var result = start;
        result.end = self.last_end;
        return result;
    }

    fn identifier(self: *Parser) Error![]const u8 {
        if (self.current.kind != .identifier) return error.UnexpectedToken;
        const result = if (self.current.lexeme.len > 1 and self.current.lexeme[0] == '_') self.current.lexeme[1..] else self.current.lexeme;
        try self.take();
        return result;
    }

    fn value(self: *Parser) Error![]const u8 {
        if (self.current.kind != .identifier and self.current.kind != .number and self.current.kind != .string) {
            return error.UnexpectedToken;
        }
        const result = self.current.lexeme;
        try self.take();
        return result;
    }

    fn parseLiteral(self: *Parser) Error![]const u8 {
        const start = self.current.offset;
        if (self.matches("-Infinity")) {
            try self.take();
            return self.scanner.source[start..self.current.offset];
        }
        if (self.matches("-")) {
            try self.take();
            if (!self.matches("Infinity")) return error.UnexpectedToken;
            try self.take();
            return self.scanner.source[start..self.current.offset];
        }
        if (self.matches("*")) {
            try self.take();
            return self.scanner.source[start..self.current.offset];
        }
        return self.value();
    }

    fn parseExtendedAttributeArguments(self: *Parser) Error![]const []const u8 {
        const start = self.current.offset;
        var parentheses: usize = 0;
        var brackets: usize = 0;
        var braces: usize = 0;
        while (true) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            if (self.matches("(")) parentheses += 1;
            if (self.matches("[")) brackets += 1;
            if (self.matches("{")) braces += 1;
            if (self.matches(")")) {
                if (parentheses == 0) return error.UnexpectedToken;
                parentheses -= 1;
            }
            if (self.matches("]")) {
                if (brackets == 0) return error.UnexpectedToken;
                brackets -= 1;
            }
            if (self.matches("}")) {
                if (braces == 0) return error.UnexpectedToken;
                braces -= 1;
            }
            try self.take();
            if (parentheses == 0 and brackets == 0 and braces == 0) break;
        }
        var args: std.ArrayList([]const u8) = .empty;
        try args.append(self.allocator, self.scanner.source[start..self.current.offset]);
        return args.toOwnedSlice(self.allocator);
    }

    fn parseExtendedAttributeValueList(self: *Parser) Error![]const []const u8 {
        try self.expect("(");
        var args: std.ArrayList([]const u8) = .empty;
        while (!self.matches(")")) {
            try args.append(self.allocator, try self.parseLiteral());
            if (!self.matches(",")) break;
            try self.take();
        }
        try self.expect(")");
        return args.toOwnedSlice(self.allocator);
    }

    fn parseRawExtendedAttribute(self: *Parser) Error![]const u8 {
        const start = self.current.offset;
        var parentheses: usize = 0;
        var brackets: usize = 0;
        var braces: usize = 0;
        while (true) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            if (parentheses == 0 and brackets == 0 and braces == 0 and (self.matches(",") or self.matches("]"))) break;
            if (self.matches("(")) parentheses += 1;
            if (self.matches(")")) {
                if (parentheses == 0) return error.UnexpectedToken;
                parentheses -= 1;
            }
            if (self.matches("[")) brackets += 1;
            if (self.matches("]")) {
                if (brackets == 0) {
                    if (parentheses != 0 or braces != 0) return error.UnexpectedToken;
                    break;
                }
                brackets -= 1;
            }
            if (self.matches("{")) braces += 1;
            if (self.matches("}")) {
                if (braces == 0) return error.UnexpectedToken;
                braces -= 1;
            }
            try self.take();
        }
        if (parentheses != 0 or brackets != 0 or braces != 0) return error.UnexpectedToken;
        return self.scanner.source[start..self.current.offset];
    }

    fn defaultValue(self: *Parser) Error![]const u8 {
        // DefaultValue also admits the two empty aggregate literals. They are
        // represented by stable literals because they have no source payload
        // to retain; all other values continue to borrow the input source.
        if (self.matches("[")) {
            try self.take();
            try self.expect("]");
            return "[]";
        }
        if (self.matches("{")) {
            try self.take();
            try self.expect("}");
            return "{}";
        }
        return self.parseLiteral();
    }

    fn parseExtendedAttributes(self: *Parser) Error![]const ast.ExtendedAttribute {
        if (!self.matches("[")) return &.{};
        var result: std.ArrayList(ast.ExtendedAttribute) = .empty;
        try self.take();
        while (!self.matches("]")) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            const start = self.current.offset;
            const raw = self.current.kind != .identifier;
            const name = if (!raw)
                try self.identifier()
            else
                try self.parseRawExtendedAttribute();
            var attr = ast.ExtendedAttribute{ .name = name, .span = .{ .start = start } };
            if (raw) {
                attr.span.end = self.last_end;
                try result.append(self.allocator, attr);
            } else if (self.matches("=")) {
                try self.take();
                if (self.matches("(")) {
                    var probe = self.*;
                    const parsed = probe.parseExtendedAttributeValueList() catch |err| blk: {
                        switch (err) {
                            error.UnexpectedToken, error.UnsupportedSyntax => break :blk null,
                            else => return err,
                        }
                    };
                    if (parsed) |values| {
                        self.* = probe;
                        attr.arguments = values;
                    } else {
                        attr.arguments = try self.parseExtendedAttributeArguments();
                    }
                } else {
                    attr.value = try self.parseLiteral();
                    if (self.matches("(")) {
                        attr.arguments = try self.parseExtendedAttributeArguments();
                    }
                }
            } else if (self.matches("(")) {
                attr.arguments = try self.parseExtendedAttributeArguments();
            }
            attr.span.end = self.last_end;
            try result.append(self.allocator, attr);
            if (!self.matches(",")) break;
            try self.take();
        }
        try self.expect("]");
        return result.toOwnedSlice(self.allocator);
    }

    fn parseType(self: *Parser) Error!ast.Type {
        if (self.type_depth == ast.max_type_depth) return error.NestingTooDeep;
        self.type_depth += 1;
        defer self.type_depth -= 1;
        const start = ast.Span{ .start = self.current.offset, .line = self.current.line, .column = self.current.column };
        const extended_attributes = try self.parseExtendedAttributes();
        if (self.matches("(")) {
            try self.take();
            var members: std.ArrayList(ast.Type) = .empty;
            try members.append(self.allocator, try self.parseType());
            while (self.matches("or")) {
                try self.take();
                try members.append(self.allocator, try self.parseType());
            }
            try self.expect(")");
            const nullable = self.matches("?");
            if (nullable) try self.take();
            return .{ .name = "union", .nullable = nullable, .union_types = try members.toOwnedSlice(self.allocator), .extended_attributes = extended_attributes, .span = self.finishSpan(start) };
        }

        var name: []const u8 = undefined;
        if (self.matches("unsigned")) {
            try self.take();
            if (self.matches("short")) {
                name = "unsigned short";
                try self.take();
            } else if (self.matches("long")) {
                name = "unsigned long";
                try self.take();
                if (self.matches("long")) {
                    name = "unsigned long long";
                    try self.take();
                }
            } else return error.UnsupportedSyntax;
        } else if (self.matches("long")) {
            name = "long";
            try self.take();
            if (self.matches("long")) {
                name = "long long";
                try self.take();
            }
        } else if (self.matches("unrestricted")) {
            try self.take();
            if (self.matches("float")) {
                name = "unrestricted float";
            } else if (self.matches("double")) {
                name = "unrestricted double";
            } else return error.UnsupportedSyntax;
            try self.take();
        } else if (self.current.kind == .identifier) {
            name = self.current.lexeme;
            try self.take();
        } else return error.UnsupportedSyntax;

        var generic_args: []const ast.Type = &.{};
        if (self.matches("<")) {
            try self.take();
            var args: std.ArrayList(ast.Type) = .empty;
            try args.append(self.allocator, try self.parseType());
            while (self.matches(",")) {
                try self.take();
                try args.append(self.allocator, try self.parseType());
            }
            try self.expect(">");
            generic_args = try args.toOwnedSlice(self.allocator);
        }
        const nullable = self.matches("?");
        if (nullable) try self.take();
        return .{ .name = name, .nullable = nullable, .generic_args = generic_args, .extended_attributes = extended_attributes, .span = self.finishSpan(start) };
    }

    fn parseArguments(self: *Parser) Error![]const ast.Argument {
        try self.expect("(");
        var args: std.ArrayList(ast.Argument) = .empty;
        while (!self.matches(")")) {
            const argument_start = ast.Span{ .start = self.current.offset, .line = self.current.line, .column = self.current.column };
            const extended_attributes = try self.parseExtendedAttributes();
            const optional = self.matches("optional");
            if (optional) try self.take();
            const ty = try self.parseType();
            const variadic = self.matches("...");
            if (variadic) try self.take();
            const name = try self.identifier();
            var arg = ast.Argument{ .name = name, .ty = ty, .optional = optional, .variadic = variadic, .extended_attributes = extended_attributes };
            if (self.matches("=")) {
                try self.take();
                arg.default_value = try self.defaultValue();
            }
            arg.span = self.finishSpan(argument_start);
            try args.append(self.allocator, arg);
            if (!self.matches(",")) break;
            try self.take();
        }
        try self.expect(")");
        return args.toOwnedSlice(self.allocator);
    }

    fn parseMember(self: *Parser) Error!ast.Member {
        const start = ast.Span{ .start = self.current.offset, .line = self.current.line, .column = self.current.column };
        const extended_attributes = try self.parseExtendedAttributes();
        if (self.matches("constructor")) {
            try self.take();
            const arguments = try self.parseArguments();
            try self.expect(";");
            return withMemberSpan(.{ .constructor = .{ .arguments = arguments, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        const leading_readonly = self.matches("readonly");
        if (leading_readonly) try self.take();
        if (self.matches("iterable") or self.matches("async_iterable")) {
            if (leading_readonly) return error.UnsupportedSyntax;
            const is_async = self.matches("async_iterable");
            if (self.matches("async_iterable")) {
                try self.take();
            } else {
                try self.take();
            }
            try self.expect("<");
            const first = try self.parseType();
            var key: ?ast.Type = null;
            var value_type = first;
            if (self.matches(",")) {
                key = first;
                try self.take();
                value_type = try self.parseType();
            }
            try self.expect(">");
            var arguments: []const ast.Argument = &.{};
            if (is_async and self.matches("(")) arguments = try self.parseArguments();
            try self.expect(";");
            return withMemberSpan(.{ .iterable = .{ .key = key, .value = value_type, .async = is_async, .arguments = arguments, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        if (self.matches("maplike") or self.matches("setlike")) {
            const maplike = self.matches("maplike");
            try self.take();
            try self.expect("<");
            const first = try self.parseType();
            var second: ?ast.Type = null;
            if (self.matches(",")) {
                try self.take();
                second = try self.parseType();
            }
            try self.expect(">");
            try self.expect(";");
            if (maplike) return withMemberSpan(.{ .maplike = .{ .key = first, .value = second orelse return error.UnexpectedToken, .readonly = leading_readonly, .extended_attributes = extended_attributes } }, self.finishSpan(start));
            if (leading_readonly) return withMemberSpan(.{ .setlike = .{ .value = first, .readonly = true, .extended_attributes = extended_attributes } }, self.finishSpan(start));
            if (second != null) return error.UnexpectedToken;
            return withMemberSpan(.{ .setlike = .{ .value = first, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }

        const static = self.matches("static");
        if (static) try self.take();
        const inherit = self.matches("inherit");
        if (inherit) try self.take();
        const readonly = leading_readonly or self.matches("readonly");
        if (readonly and !leading_readonly) try self.take();
        if (self.matches("attribute")) {
            try self.take();
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect(";");
            return withMemberSpan(.{ .attribute = .{ .name = name, .ty = ty, .readonly = readonly, .inherit = inherit, .static = static, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        if (readonly or inherit) return error.UnexpectedToken;
        if (self.matches("const")) {
            if (static) return error.UnexpectedToken;
            try self.take();
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect("=");
            const constant_value = try self.parseLiteral();
            try self.expect(";");
            return withMemberSpan(.{ .constant = .{ .name = name, .ty = ty, .value = constant_value, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }

        var special: ?[]const u8 = null;
        if (self.matches("getter") or self.matches("setter") or self.matches("deleter") or self.matches("legacycaller") or self.matches("stringifier")) {
            special = self.current.lexeme;
            try self.take();
        }
        if (special != null and std.mem.eql(u8, special.?, "stringifier") and self.matches("attribute")) {
            try self.take();
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect(";");
            return withMemberSpan(.{ .attribute = .{ .name = name, .ty = ty, .readonly = readonly, .inherit = inherit, .static = static, .stringifier = true, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        if (special != null and std.mem.eql(u8, special.?, "stringifier") and self.matches("readonly")) {
            try self.take();
            try self.expect("attribute");
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect(";");
            return withMemberSpan(.{ .attribute = .{ .name = name, .ty = ty, .readonly = true, .inherit = inherit, .static = static, .stringifier = true, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        if (special != null and self.matches(";")) {
            try self.take();
            return withMemberSpan(.{ .operation = .{ .name = "stringifier", .result = .{ .name = "DOMString" }, .arguments = &.{}, .special = special, .extended_attributes = extended_attributes } }, self.finishSpan(start));
        }
        const result = try self.parseType();
        const name: []const u8 = if (self.matches("(")) "" else try self.identifier();
        const arguments = try self.parseArguments();
        try self.expect(";");
        return withMemberSpan(.{ .operation = .{ .name = name, .result = result, .arguments = arguments, .static = static, .special = special, .extended_attributes = extended_attributes } }, self.finishSpan(start));
    }

    fn parseInterface(self: *Parser, partial: bool, attrs: []const ast.ExtendedAttribute, start: ast.Span) Error!ast.Interface {
        try self.expect("interface");
        var mixin = false;
        if (self.matches("mixin")) {
            mixin = true;
            try self.take();
        }
        const name = try self.identifier();
        var inheritance: ?[]const u8 = null;
        if (self.matches(":")) {
            try self.take();
            inheritance = try self.identifier();
        }
        try self.expect("{");
        var members: std.ArrayList(ast.Member) = .empty;
        while (!self.matches("}")) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            const member = self.parseMember() catch |err| {
                if (self.recovery_report == null) return err;
                try self.recoverMember(err);
                continue;
            };
            try members.append(self.allocator, member);
        }
        try self.expect("}");
        try self.expect(";");
        return .{ .name = name, .members = try members.toOwnedSlice(self.allocator), .inheritance = inheritance, .partial = partial, .mixin = mixin, .extended_attributes = attrs, .span = self.finishSpan(start) };
    }

    fn parseDictionary(self: *Parser, partial: bool, attrs: []const ast.ExtendedAttribute, start: ast.Span) Error!ast.Dictionary {
        try self.expect("dictionary");
        const name = try self.identifier();
        var inheritance: ?[]const u8 = null;
        if (self.matches(":")) {
            try self.take();
            inheritance = try self.identifier();
        }
        try self.expect("{");
        var members: std.ArrayList(ast.DictionaryMember) = .empty;
        while (!self.matches("}")) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            const member = self.parseDictionaryMember() catch |err| {
                if (self.recovery_report == null) return err;
                try self.recoverMember(err);
                continue;
            };
            try members.append(self.allocator, member);
        }
        try self.expect("}");
        try self.expect(";");
        return .{ .name = name, .inheritance = inheritance, .members = try members.toOwnedSlice(self.allocator), .partial = partial, .extended_attributes = attrs, .span = self.finishSpan(start) };
    }

    fn parseDictionaryMember(self: *Parser) Error!ast.DictionaryMember {
        const member_start = ast.Span{ .start = self.current.offset, .line = self.current.line, .column = self.current.column };
        const extended_attributes = try self.parseExtendedAttributes();
        const required = self.matches("required");
        if (required) try self.take();
        const ty = try self.parseType();
        const member_name = try self.identifier();
        var default_value: ?[]const u8 = null;
        if (self.matches("=")) {
            try self.take();
            default_value = try self.defaultValue();
        }
        try self.expect(";");
        return .{ .name = member_name, .ty = ty, .required = required, .default_value = default_value, .extended_attributes = extended_attributes, .span = self.finishSpan(member_start) };
    }

    fn parseEnum(self: *Parser, attrs: []const ast.ExtendedAttribute, start: ast.Span) Error!ast.Enum {
        try self.expect("enum");
        const name = try self.identifier();
        try self.expect("{");
        var values: std.ArrayList([]const u8) = .empty;
        while (!self.matches("}")) {
            if (self.current.kind != .string) return error.UnexpectedToken;
            try values.append(self.allocator, try self.value());
            if (!self.matches(",")) break;
            try self.take();
        }
        try self.expect("}");
        try self.expect(";");
        return .{ .name = name, .values = try values.toOwnedSlice(self.allocator), .extended_attributes = attrs, .span = self.finishSpan(start) };
    }

    fn parseDefinition(self: *Parser) Error!ast.Definition {
        const start = ast.Span{ .start = self.current.offset, .line = self.current.line, .column = self.current.column };
        const attrs = try self.parseExtendedAttributes();
        const partial = self.matches("partial");
        if (partial) try self.take();
        if (self.matches("interface")) return .{ .interface = try self.parseInterface(partial, attrs, start) };
        if (self.matches("dictionary")) return .{ .dictionary = try self.parseDictionary(partial, attrs, start) };
        if (self.matches("namespace")) {
            try self.take();
            const name = try self.identifier();
            try self.expect("{");
            var members: std.ArrayList(ast.Member) = .empty;
            while (!self.matches("}")) {
                if (self.current.kind == .eof) return error.UnexpectedToken;
                const member = self.parseMember() catch |err| {
                    if (self.recovery_report == null) return err;
                    try self.recoverMember(err);
                    continue;
                };
                try members.append(self.allocator, member);
            }
            try self.expect("}");
            try self.expect(";");
            return .{ .namespace = .{ .name = name, .members = try members.toOwnedSlice(self.allocator), .partial = partial, .extended_attributes = attrs, .span = self.finishSpan(start) } };
        }
        if (partial) return error.UnsupportedSyntax;
        if (self.matches("enum")) return .{ .enumeration = try self.parseEnum(attrs, start) };
        if (self.matches("typedef")) {
            try self.take();
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect(";");
            return .{ .typedef = .{ .name = name, .ty = ty, .extended_attributes = attrs, .span = self.finishSpan(start) } };
        }
        if (self.matches("callback")) {
            try self.take();
            var constructor = false;
            if (self.matches("constructor")) {
                constructor = true;
                try self.take();
            }
            if (self.matches("interface")) {
                if (constructor) return error.UnsupportedSyntax;
                var callback_interface = try self.parseInterface(false, attrs, start);
                callback_interface.callback = true;
                return .{ .interface = callback_interface };
            }
            const name = try self.identifier();
            try self.expect("=");
            const result = try self.parseType();
            const arguments = try self.parseArguments();
            try self.expect(";");
            return .{ .callback = .{ .name = name, .result = result, .arguments = arguments, .constructor = constructor, .extended_attributes = attrs, .span = self.finishSpan(start) } };
        }
        const target = try self.identifier();
        if (!self.matches("includes")) return error.UnsupportedSyntax;
        try self.take();
        const mixin = try self.identifier();
        try self.expect(";");
        return .{ .include = .{ .target = target, .mixin = mixin, .span = self.finishSpan(start) } };
    }

    fn document(self: *Parser) Error!ast.Document {
        var definitions: std.ArrayList(ast.Definition) = .empty;
        var interfaces: std.ArrayList(ast.Interface) = .empty;
        var dictionaries: std.ArrayList(ast.Dictionary) = .empty;
        var enumerations: std.ArrayList(ast.Enum) = .empty;
        var typedefs: std.ArrayList(ast.Typedef) = .empty;
        var callbacks: std.ArrayList(ast.Callback) = .empty;
        var namespaces: std.ArrayList(ast.Namespace) = .empty;
        var includes: std.ArrayList(ast.Include) = .empty;
        while (self.current.kind != .eof) {
            if (definitions.items.len >= Limits.max_definitions) return error.TooManyDefinitions;
            const definition = try self.parseDefinition();
            try definitions.append(self.allocator, definition);
            switch (definition) {
                .interface => |item| try interfaces.append(self.allocator, item),
                .dictionary => |item| try dictionaries.append(self.allocator, item),
                .enumeration => |item| try enumerations.append(self.allocator, item),
                .typedef => |item| try typedefs.append(self.allocator, item),
                .callback => |item| try callbacks.append(self.allocator, item),
                .namespace => |item| try namespaces.append(self.allocator, item),
                .include => |item| try includes.append(self.allocator, item),
            }
        }
        return .{
            .interfaces = try interfaces.toOwnedSlice(self.allocator),
            .dictionaries = try dictionaries.toOwnedSlice(self.allocator),
            .enumerations = try enumerations.toOwnedSlice(self.allocator),
            .typedefs = try typedefs.toOwnedSlice(self.allocator),
            .callbacks = try callbacks.toOwnedSlice(self.allocator),
            .namespaces = try namespaces.toOwnedSlice(self.allocator),
            .includes = try includes.toOwnedSlice(self.allocator),
            .definitions = try definitions.toOwnedSlice(self.allocator),
        };
    }

    fn isDefinitionStart(self: *const Parser) bool {
        for ([_][]const u8{ "interface", "dictionary", "enum", "typedef", "callback", "namespace", "partial", "[" }) |keyword| {
            if (self.matches(keyword)) return true;
        }
        return false;
    }

    /// Recover only at a recognizable top-level definition boundary. This is
    /// deliberately conservative: it never invents AST nodes from malformed
    /// input, and the caller still receives an error after all diagnostics are
    /// collected. A caller using an arena can discard the partial allocations.
    fn synchronizeDefinition(self: *Parser) Error!void {
        while (self.current.kind != .eof) {
            if (self.isDefinitionStart()) return;
            try self.take();
        }
    }

    /// Recover at a member boundary without consuming a closing definition
    /// brace.  A malformed nested type/default/extended attribute may leave
    /// arbitrary punctuation in the token stream, so only a semicolon at the
    /// current member nesting level is a safe resume point.  The brace
    /// counters also keep aggregate defaults and nested extended attributes
    /// from turning their interior tokens into fake member starts.
    fn synchronizeMember(self: *Parser) Error!void {
        var parentheses: usize = 0;
        var brackets: usize = 0;
        var braces: usize = 0;
        while (self.current.kind != .eof) {
            if (parentheses == 0 and brackets == 0 and braces == 0) {
                if (self.matches(";")) {
                    try self.take();
                    return;
                }
                if (self.matches("}")) return;
            }
            if (self.matches("(")) parentheses += 1;
            if (self.matches(")")) {
                if (parentheses != 0) parentheses -= 1;
            }
            if (self.matches("[")) brackets += 1;
            if (self.matches("]")) {
                if (brackets != 0) brackets -= 1;
            }
            if (self.matches("{")) braces += 1;
            if (self.matches("}")) {
                if (braces != 0) braces -= 1;
            }
            try self.take();
        }
    }

    fn recordRecoveryError(self: *Parser, err: Error) Error!void {
        if (self.recovery_first_error == null) self.recovery_first_error = err;
        if (self.recovery_report) |report| {
            try report.addError(self.recovery_path, self.current, diagnostic.codeFor(err), @errorName(err));
        }
    }

    fn recoverMember(self: *Parser, err: Error) Error!void {
        if (err == error.OutOfMemory) return err;
        try self.recordRecoveryError(err);
        try self.synchronizeMember();
    }

    fn documentWithDiagnostics(self: *Parser, report: *diagnostic.Report, path: ?[]const u8) Error!ast.Document {
        var definitions: std.ArrayList(ast.Definition) = .empty;
        var interfaces: std.ArrayList(ast.Interface) = .empty;
        var dictionaries: std.ArrayList(ast.Dictionary) = .empty;
        var enumerations: std.ArrayList(ast.Enum) = .empty;
        var typedefs: std.ArrayList(ast.Typedef) = .empty;
        var callbacks: std.ArrayList(ast.Callback) = .empty;
        var namespaces: std.ArrayList(ast.Namespace) = .empty;
        var includes: std.ArrayList(ast.Include) = .empty;
        self.recovery_report = report;
        self.recovery_path = path;
        self.recovery_first_error = null;
        while (self.current.kind != .eof) {
            if (definitions.items.len >= Limits.max_definitions) return error.TooManyDefinitions;
            const definition = self.parseDefinition() catch |err| {
                if (err == error.OutOfMemory) return err;
                try self.recordRecoveryError(err);
                try self.synchronizeDefinition();
                continue;
            };
            try definitions.append(self.allocator, definition);
            switch (definition) {
                .interface => |item| try interfaces.append(self.allocator, item),
                .dictionary => |item| try dictionaries.append(self.allocator, item),
                .enumeration => |item| try enumerations.append(self.allocator, item),
                .typedef => |item| try typedefs.append(self.allocator, item),
                .callback => |item| try callbacks.append(self.allocator, item),
                .namespace => |item| try namespaces.append(self.allocator, item),
                .include => |item| try includes.append(self.allocator, item),
            }
        }
        if (self.recovery_first_error) |err| return err;
        return .{
            .interfaces = try interfaces.toOwnedSlice(self.allocator),
            .dictionaries = try dictionaries.toOwnedSlice(self.allocator),
            .enumerations = try enumerations.toOwnedSlice(self.allocator),
            .typedefs = try typedefs.toOwnedSlice(self.allocator),
            .callbacks = try callbacks.toOwnedSlice(self.allocator),
            .namespaces = try namespaces.toOwnedSlice(self.allocator),
            .includes = try includes.toOwnedSlice(self.allocator),
            .definitions = try definitions.toOwnedSlice(self.allocator),
        };
    }
};

/// Caller must retain source bytes for the lifetime of the AST and release
/// AST allocations using the supplied allocator (an arena is recommended).
pub fn parseDocument(allocator: std.mem.Allocator, source: []const u8) Error!ast.Document {
    var p = try Parser.init(allocator, source);
    return p.document();
}

/// Parse one document and retain exact token locations for failures. Recovery
/// resumes at recognizable definition starts and returns the first parse error
/// after reporting every recoverable error found in the source.
pub fn parseDocumentWithDiagnostics(allocator: std.mem.Allocator, source: []const u8, report: *diagnostic.Report, path: ?[]const u8) Error!ast.Document {
    var p = Parser.init(allocator, source) catch |err| {
        try report.add(.{ .code = diagnostic.codeFor(err), .message = @errorName(err), .path = path });
        return err;
    };
    return p.documentWithDiagnostics(report, path);
}

pub fn parse(source: []const u8) Error!Summary {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), source);
    var summary = Summary{ .interfaces = doc.interfaces.len };
    for (doc.interfaces) |iface| for (iface.members) |member| switch (member) {
        .attribute => summary.attributes += 1,
        .operation => summary.operations += 1,
        else => {},
    };
    return summary;
}

test "parse interfaces, inheritance, optional and generic arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Calculator : Base { readonly attribute long count; long add(optional sequence<long> values, long... rest); };");
    try std.testing.expectEqual(@as(usize, 1), doc.interfaces.len);
    try std.testing.expectEqualStrings("Base", doc.interfaces[0].inheritance.?);
    try std.testing.expect(doc.interfaces[0].members[1].operation.arguments[0].optional);
    try std.testing.expectEqualStrings("sequence", doc.interfaces[0].members[1].operation.arguments[0].ty.name);
    try std.testing.expect(doc.interfaces[0].members[1].operation.arguments[1].variadic);
}

test "parse dictionaries enums typedef callbacks namespaces and includes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "enum Color { \"red\", \"blue\" }; typedef DOMString Name; callback Done = undefined(Name value); dictionary Options : Base { required Name name; long count = 1; }; namespace Util { undefined ping(); readonly attribute DOMString name; }; partial namespace Util { undefined pong(); }; A includes M;";
    const doc = try parseDocument(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 1), doc.enumerations.len);
    try std.testing.expectEqual(@as(usize, 1), doc.typedefs.len);
    try std.testing.expectEqual(@as(usize, 1), doc.callbacks.len);
    try std.testing.expectEqual(@as(usize, 1), doc.dictionaries.len);
    try std.testing.expectEqual(@as(usize, 2), doc.namespaces.len);
    try std.testing.expectEqual(@as(usize, 1), doc.includes.len);
}

test "source spans cover every AST boundary without trailing trivia" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "[Exposed=Window]interface X{[SameObject]readonly attribute DOMString value;undefined op(optional[Clamp]long x=1);const long C=1;constructor(optional DOMString name);iterable<DOMString>;maplike<DOMString,long>;}; dictionary D{required DOMString name;}; enum E{\"x\"}; typedef DOMString T; callback Cb=undefined(optional DOMString value); namespace N{undefined ping();}; X includes M;";
    const doc = try parseDocument(arena.allocator(), source);

    try std.testing.expectEqualStrings("Exposed=Window", source[doc.interfaces[0].extended_attributes[0].span.start..doc.interfaces[0].extended_attributes[0].span.end]);
    try std.testing.expectEqualStrings("[SameObject]readonly attribute DOMString value;", source[doc.interfaces[0].members[0].attribute.span.start..doc.interfaces[0].members[0].attribute.span.end]);
    try std.testing.expectEqualStrings("DOMString", source[doc.interfaces[0].members[0].attribute.ty.span.start..doc.interfaces[0].members[0].attribute.ty.span.end]);
    try std.testing.expectEqualStrings("undefined op(optional[Clamp]long x=1);", source[doc.interfaces[0].members[1].operation.span.start..doc.interfaces[0].members[1].operation.span.end]);
    try std.testing.expectEqualStrings("[Clamp]long", source[doc.interfaces[0].members[1].operation.arguments[0].ty.span.start..doc.interfaces[0].members[1].operation.arguments[0].ty.span.end]);
    try std.testing.expectEqualStrings("optional[Clamp]long x=1", source[doc.interfaces[0].members[1].operation.arguments[0].span.start..doc.interfaces[0].members[1].operation.arguments[0].span.end]);
    try std.testing.expectEqualStrings("const long C=1;", source[doc.interfaces[0].members[2].constant.span.start..doc.interfaces[0].members[2].constant.span.end]);
    try std.testing.expectEqualStrings("constructor(optional DOMString name);", source[doc.interfaces[0].members[3].constructor.span.start..doc.interfaces[0].members[3].constructor.span.end]);
    try std.testing.expectEqualStrings("iterable<DOMString>;", source[doc.interfaces[0].members[4].iterable.span.start..doc.interfaces[0].members[4].iterable.span.end]);
    try std.testing.expectEqualStrings("maplike<DOMString,long>;", source[doc.interfaces[0].members[5].maplike.span.start..doc.interfaces[0].members[5].maplike.span.end]);
    try std.testing.expectEqualStrings("[Exposed=Window]interface X{[SameObject]readonly attribute DOMString value;undefined op(optional[Clamp]long x=1);const long C=1;constructor(optional DOMString name);iterable<DOMString>;maplike<DOMString,long>;};", source[doc.interfaces[0].span.start..doc.interfaces[0].span.end]);
    try std.testing.expectEqualStrings("required DOMString name;", source[doc.dictionaries[0].members[0].span.start..doc.dictionaries[0].members[0].span.end]);
    try std.testing.expectEqualStrings("dictionary D{required DOMString name;};", source[doc.dictionaries[0].span.start..doc.dictionaries[0].span.end]);
    try std.testing.expectEqualStrings("enum E{\"x\"};", source[doc.enumerations[0].span.start..doc.enumerations[0].span.end]);
    try std.testing.expectEqualStrings("typedef DOMString T;", source[doc.typedefs[0].span.start..doc.typedefs[0].span.end]);
    try std.testing.expectEqualStrings("callback Cb=undefined(optional DOMString value);", source[doc.callbacks[0].span.start..doc.callbacks[0].span.end]);
    try std.testing.expectEqualStrings("namespace N{undefined ping();};", source[doc.namespaces[0].span.start..doc.namespaces[0].span.end]);
    try std.testing.expectEqualStrings("X includes M;", source[doc.includes[0].span.start..doc.includes[0].span.end]);
}

test "parse empty aggregate defaults" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "dictionary Options { sequence<long> values = []; object config = {}; }; interface X { undefined f(optional sequence<long> values = [], optional object config = {}); }; ");
    try std.testing.expectEqualStrings("[]", doc.dictionaries[0].members[0].default_value.?);
    try std.testing.expectEqualStrings("{}", doc.dictionaries[0].members[1].default_value.?);
    try std.testing.expectEqualStrings("[]", doc.interfaces[0].members[0].operation.arguments[0].default_value.?);
    try std.testing.expectEqualStrings("{}", doc.interfaces[0].members[0].operation.arguments[1].default_value.?);
}

test "parse extended attributes with named argument lists and special literals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "[Constructor(DOMString value), LegacyFactoryFunction=Image(DOMString src), Exposed=(Window,Worker), Reflect=*, Default=-Infinity] interface X {};";
    const doc = try parseDocument(arena.allocator(), source);
    const attrs = doc.interfaces[0].extended_attributes;
    try std.testing.expectEqual(@as(usize, 5), attrs.len);
    try std.testing.expectEqualStrings("(DOMString value)", attrs[0].arguments[0]);
    try std.testing.expectEqualStrings("Image", attrs[1].value.?);
    try std.testing.expectEqualStrings("(DOMString src)", attrs[1].arguments[0]);
    try std.testing.expectEqualStrings("Window", attrs[2].arguments[0]);
    try std.testing.expectEqualStrings("Worker", attrs[2].arguments[1]);
    try std.testing.expectEqualStrings("*", attrs[3].value.?);
    try std.testing.expectEqualStrings("-Infinity", attrs[4].value.?);
}

test "parse balanced extended attribute arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "[Custom=(foo / bar, [nested=(x)], {value=(y)})] interface X {}; ");
    try std.testing.expectEqualStrings("(foo / bar, [nested=(x)], {value=(y)})", doc.interfaces[0].extended_attributes[0].arguments[0]);
}

test "parse unrestricted floating types and legacy caller operations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Numeric { unrestricted float sample(unrestricted double value); legacycaller any call(optional any value); }; ");
    try std.testing.expectEqualStrings("unrestricted float", doc.interfaces[0].members[0].operation.result.name);
    try std.testing.expectEqualStrings("unrestricted double", doc.interfaces[0].members[0].operation.arguments[0].ty.name);
    try std.testing.expectEqualStrings("legacycaller", doc.interfaces[0].members[1].operation.special.?);
}

test "parse unnamed and special operations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Callable { undefined (DOMString value); getter undefined (unsigned long index); }; ");
    try std.testing.expectEqualStrings("", doc.interfaces[0].members[0].operation.name);
    try std.testing.expectEqualStrings("getter", doc.interfaces[0].members[1].operation.special.?);
}

test "parse current generic and buffer-related type forms" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface Types { attribute Promise<DOMString> promise; attribute record<DOMString, long> records; attribute FrozenArray<unrestricted double> frozen; attribute ObservableArray<ArrayBuffer> observed; attribute (ArrayBuffer or ArrayBufferView)? unionValue; }; ";
    const doc = try parseDocument(arena.allocator(), source);
    try std.testing.expectEqualStrings("Promise", doc.interfaces[0].members[0].attribute.ty.name);
    try std.testing.expectEqual(@as(usize, 2), doc.interfaces[0].members[1].attribute.ty.generic_args.len);
    try std.testing.expectEqualStrings("unrestricted double", doc.interfaces[0].members[2].attribute.ty.generic_args[0].name);
    try std.testing.expectEqualStrings("ArrayBuffer", doc.interfaces[0].members[3].attribute.ty.generic_args[0].name);
    try std.testing.expect(doc.interfaces[0].members[4].attribute.ty.nullable);
    try std.testing.expectEqual(@as(usize, 2), doc.interfaces[0].members[4].attribute.ty.union_types.len);
}

test "parse current WebIDL member and attribute grammar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "[Exposed=(Window,Worker), SecureContext] interface Example : Parent { " ++
        "[SameObject] readonly attribute DOMString value; " ++
        "stringifier; stringifier attribute DOMString text; stringifier DOMString toString(); " ++
        "constructor(optional DOMString name = \"\"); " ++
        "async_iterable<DOMString>(optional boolean includeEmpty); " ++
        "readonly maplike<DOMString, Promise<Example>>; setlike<long>; }; " ++
        "interface mixin Features { const long LIMIT = -Infinity; undefined run([Clamp] optional long value = -Infinity); }; " ++
        "partial interface mixin Features { DOMString label(); }; Example includes Features; " ++
        "callback interface Callback { undefined invoke(); };";
    const doc = try parseDocument(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 4), doc.interfaces.len);
    try std.testing.expect(doc.interfaces[0].extended_attributes.len == 2);
    try std.testing.expect(doc.interfaces[0].members[1].operation.special != null);
    try std.testing.expect(doc.interfaces[0].members[3].operation.special != null);
    try std.testing.expect(doc.interfaces[0].members[5].iterable.async);
    try std.testing.expectEqual(@as(usize, 1), doc.interfaces[0].members[5].iterable.arguments.len);
    try std.testing.expect(doc.interfaces[0].members[6].maplike.readonly);
    try std.testing.expectEqualStrings("DOMString", doc.interfaces[0].members[6].maplike.key.name);
    try std.testing.expectEqual(@as(usize, 1), doc.interfaces[0].members[6].maplike.value.generic_args.len);
    try std.testing.expect(doc.interfaces[1].mixin);
    try std.testing.expect(doc.interfaces[3].callback);
}

test "parse readonly stringifier attributes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Stringifiable { stringifier readonly attribute DOMString name; }; ");
    const attr = doc.interfaces[0].members[0].attribute;
    try std.testing.expect(attr.stringifier);
    try std.testing.expect(attr.readonly);
}

test "parse keyword argument names and buffer-related types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        "interface Keywords { " ++
        "undefined f(long attribute, long callback, long const, long constructor, long deleter, long dictionary, long enum, " ++
        "long getter, long includes, long inherit, long interface, long iterable, long maplike, long mixin, long namespace, " ++
        "long partial, long readonly, long required, long setlike, long setter, long static, long stringifier, long typedef, long unrestricted); " ++
        "attribute [Clamp] ArrayBuffer buffer; attribute DataView view; attribute Int8Array i8; attribute Int16Array i16; " ++
        "attribute Int32Array i32; attribute Uint8Array u8; attribute Uint8ClampedArray u8c; attribute Uint16Array u16; " ++
        "attribute Uint32Array u32; attribute Float32Array f32; attribute Float64Array f64; attribute BigInt64Array i64; " ++
        "attribute BigUint64Array u64; attribute ArrayBufferView viewUnion; attribute BufferSource source; }; ";
    const doc = try parseDocument(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 24), doc.interfaces[0].members[0].operation.arguments.len);
    try std.testing.expectEqualStrings("attribute", doc.interfaces[0].members[0].operation.arguments[0].name);
    try std.testing.expectEqualStrings("long", doc.interfaces[0].members[0].operation.arguments[1].ty.name);
}

test "reject legacy two-token async iterable spelling" {
    try std.testing.expectError(error.UnexpectedToken, parse("interface X { async iterable<long>; }; "));
}

test "parse inherited attributes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Legacy { inherit attribute DOMString value; }; ");
    try std.testing.expect(doc.interfaces[0].members[0].attribute.inherit);
    try std.testing.expectEqualStrings("value", doc.interfaces[0].members[0].attribute.name);
}

test "unescape leading underscore in identifiers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface _interface { attribute DOMString _value; }; ");
    try std.testing.expectEqualStrings("interface", doc.interfaces[0].name);
    try std.testing.expectEqualStrings("value", doc.interfaces[0].members[0].attribute.name);
}

test "reject incomplete definitions" {
    try std.testing.expectError(error.UnexpectedToken, parse("interface X { attribute long x;"));
    try std.testing.expectError(error.UnsupportedSyntax, parse("implements A B;"));
}

test "enum values must be string literals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.UnexpectedToken, parseDocument(arena.allocator(), "enum Color { red };"));
}

test "scanner and parser accept decimal edge forms and special literals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), "interface Numbers { const double a = .5; const double b = -Infinity; const double c = NaN; }; ");
    try std.testing.expectEqualStrings(".5", doc.interfaces[0].members[0].constant.value);
    try std.testing.expectEqualStrings("-Infinity", doc.interfaces[0].members[1].constant.value);
}

test "diagnostics recover across multiple malformed definitions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const source = "implements A B; interface Good {}; enum Bad { red }; interface GoodAgain {};";
    try std.testing.expectError(error.UnsupportedSyntax, parseDocumentWithDiagnostics(arena.allocator(), source, &report, "broken.idl"));
    try std.testing.expectEqual(@as(usize, 2), report.items.items.len);
    try std.testing.expectEqualStrings("broken.idl", report.items.items[0].path.?);
    try std.testing.expect(report.items.items[1].offset > report.items.items[0].offset);
}

fn allocationFailureParse(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    _ = try parseDocument(arena.allocator(), "interface X { sequence<long> values(optional DOMString value); }; dictionary Options { required boolean enabled; };");
}

test "parser releases arena-owned allocations on every induced failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailureParse, .{});
}
