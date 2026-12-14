//! Strict, source-backed frontend for an intentionally limited WebIDL subset.
//! Unsupported constructs return explicit errors; never silently skip them.
const std = @import("std");
const lexer = @import("lexer.zig");
const ast = @import("ast.zig");

pub const Error = lexer.Error || error{ UnexpectedToken, UnsupportedSyntax, TooManyDefinitions, OutOfMemory };
pub const Summary = struct {
    interfaces: usize = 0,
    attributes: usize = 0,
    operations: usize = 0,
};

const Parser = struct {
    scanner: lexer.Scanner,
    current: lexer.Token,
    allocator: std.mem.Allocator,

    fn init(allocator: std.mem.Allocator, source: []const u8) Error!Parser {
        var scanner = lexer.Scanner.init(source);
        const current = try scanner.next();
        return .{ .scanner = scanner, .current = current, .allocator = allocator };
    }

    fn take(self: *Parser) Error!void {
        self.current = try self.scanner.next();
    }

    fn matches(self: *const Parser, literal: []const u8) bool {
        return std.mem.eql(u8, self.current.lexeme, literal);
    }

    fn expect(self: *Parser, literal: []const u8) Error!void {
        if (!self.matches(literal)) return error.UnexpectedToken;
        try self.take();
    }

    fn identifier(self: *Parser) Error![]const u8 {
        if (self.current.kind != .identifier) return error.UnexpectedToken;
        const result = self.current.lexeme;
        try self.take();
        return result;
    }

    fn parseType(self: *Parser) Error!ast.Type {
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
        } else if (self.matches("short") or self.matches("boolean") or self.matches("byte") or
            self.matches("octet") or self.matches("float") or self.matches("double") or
            self.matches("DOMString") or self.matches("USVString") or self.matches("ByteString") or
            self.matches("undefined"))
        {
            name = self.current.lexeme;
            try self.take();
        } else return error.UnsupportedSyntax;
        const nullable = self.matches("?");
        if (nullable) try self.take();
        return .{ .name = name, .nullable = nullable };
    }

    fn parseMember(self: *Parser) Error!ast.Member {
        const readonly = self.matches("readonly");
        if (readonly) try self.take();
        if (self.matches("attribute")) {
            try self.take();
            const ty = try self.parseType();
            const name = try self.identifier();
            try self.expect(";");
            return .{ .attribute = .{ .name = name, .ty = ty, .readonly = readonly } };
        }
        if (readonly) return error.UnexpectedToken;
        const result = try self.parseType();
        const name = try self.identifier();
        try self.expect("(");
        var args: std.ArrayList(ast.Argument) = .empty;
        if (!self.matches(")")) {
            while (true) {
                const ty = try self.parseType();
                const arg_name = try self.identifier();
                try args.append(self.allocator, .{ .name = arg_name, .ty = ty });
                if (!self.matches(",")) break;
                try self.take();
            }
        }
        try self.expect(")");
        try self.expect(";");
        return .{ .operation = .{ .name = name, .result = result, .arguments = try args.toOwnedSlice(self.allocator) } };
    }

    fn parseInterface(self: *Parser) Error!ast.Interface {
        try self.expect("interface");
        const name = try self.identifier();
        try self.expect("{");
        var members: std.ArrayList(ast.Member) = .empty;
        while (!self.matches("}")) {
            if (self.current.kind == .eof) return error.UnexpectedToken;
            try members.append(self.allocator, try self.parseMember());
        }
        try self.expect("}");
        try self.expect(";");
        return .{ .name = name, .members = try members.toOwnedSlice(self.allocator) };
    }

    fn document(self: *Parser) Error!ast.Document {
        var interfaces: std.ArrayList(ast.Interface) = .empty;
        while (self.current.kind != .eof) {
            if (interfaces.items.len >= 100000) return error.TooManyDefinitions;
            try interfaces.append(self.allocator, try self.parseInterface());
        }
        return .{ .interfaces = try interfaces.toOwnedSlice(self.allocator) };
    }
};

/// Caller must retain source bytes for the lifetime of the AST and release
/// AST allocations using the supplied allocator (an arena is recommended).
pub fn parseDocument(allocator: std.mem.Allocator, source: []const u8) Error!ast.Document {
    var p = try Parser.init(allocator, source);
    return p.document();
}

/// Backwards-compatible summary API for first-milestone CLI.
pub fn parse(source: []const u8) Error!Summary {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(), source);
    var s = Summary{ .interfaces = doc.interfaces.len };
    for (doc.interfaces) |iface| {
        for (iface.members) |member| switch (member) {
            .attribute => s.attributes += 1,
            .operation => s.operations += 1,
        };
    }
    return s;
}

test "parse a typed source-backed AST" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(),
        "interface Calculator { readonly attribute long count; long add(long a, long b); };");
    try std.testing.expectEqual(@as(usize, 1), doc.interfaces.len);
    try std.testing.expectEqualStrings("Calculator", doc.interfaces[0].name);
    try std.testing.expectEqualStrings("count", doc.interfaces[0].members[0].attribute.name);
    try std.testing.expect(doc.interfaces[0].members[0].attribute.readonly);
    try std.testing.expectEqualStrings("long", doc.interfaces[0].members[1].operation.result.name);
    try std.testing.expectEqual(@as(usize, 2), doc.interfaces[0].members[1].operation.arguments.len);
}

test "parse simple interface with operations and attributes" {
    const s = try parse("interface Calculator { readonly attribute long count; long add(long a, long b); };");
    try std.testing.expectEqual(@as(usize, 1), s.interfaces);
    try std.testing.expectEqual(@as(usize, 1), s.attributes);
    try std.testing.expectEqual(@as(usize, 1), s.operations);
}

test "reject unsupported syntax instead of silently skipping" {
    try std.testing.expectError(error.UnexpectedToken, parse("dictionary Foo {};"));
    try std.testing.expectError(error.UnexpectedToken, parse("interface X { attribute long x;"));
    try std.testing.expectError(error.UnsupportedSyntax, parse("interface X { sequence<long> f(); };"));
    try std.testing.expectError(error.UnexpectedToken, parse("interface X { readonly long f(); };"));
}
