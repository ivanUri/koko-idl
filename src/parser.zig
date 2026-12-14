//! Strict, allocation-free syntax validation for a tiny initial WebIDL slice.
//! This is NOT a complete WHATWG Web IDL parser.
const std = @import("std");
const lexer = @import("lexer.zig");

pub const Error = lexer.Error || error{ UnexpectedToken, UnsupportedSyntax, TooManyDefinitions };
pub const Summary = struct {
    interfaces: usize = 0,
    attributes: usize = 0,
    operations: usize = 0,
};

const Parser = struct {
    scanner: lexer.Scanner,
    current: lexer.Token,

    fn init(source: []const u8) Error!Parser {
        var scanner = lexer.Scanner.init(source);
        const current = try scanner.next();
        return .{ .scanner = scanner, .current = current };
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

    fn identifier(self: *Parser) Error!void {
        if (self.current.kind != .identifier) return error.UnexpectedToken;
        try self.take();
    }

    fn typeName(self: *Parser) Error!void {
        if (self.matches("unsigned")) try self.take();
        if (self.matches("long")) {
            try self.take();
            if (self.matches("long")) try self.take();
        } else if (self.matches("short") or self.matches("boolean") or self.matches("byte") or
            self.matches("octet") or self.matches("float") or self.matches("double") or
            self.matches("DOMString") or self.matches("USVString") or self.matches("ByteString") or
            self.matches("undefined"))
        {
            try self.take();
        } else return error.UnsupportedSyntax;
        if (self.matches("?")) try self.take();
    }

    fn member(self: *Parser, summary: *Summary) Error!void {
        if (self.matches("readonly")) try self.take();
        if (self.matches("attribute")) {
            try self.take();
            try self.typeName();
            try self.identifier();
            try self.expect(";");
            summary.attributes += 1;
            return;
        }

        try self.typeName();
        try self.identifier();
        try self.expect("(");
        if (!self.matches(")")) {
            while (true) {
                try self.typeName();
                try self.identifier();
                if (!self.matches(",")) break;
                try self.take();
            }
        }
        try self.expect(")");
        try self.expect(";");
        summary.operations += 1;
    }

    fn document(self: *Parser) Error!Summary {
        var summary: Summary = .{};
        while (self.current.kind != .eof) {
            if (summary.interfaces >= 100000) return error.TooManyDefinitions;
            try self.expect("interface");
            try self.identifier();
            try self.expect("{");
            while (!self.matches("}")) {
                if (self.current.kind == .eof) return error.UnexpectedToken;
                try self.member(&summary);
            }
            try self.expect("}");
            try self.expect(";");
            summary.interfaces += 1;
        }
        return summary;
    }
};

pub fn parse(source: []const u8) Error!Summary {
    var p = try Parser.init(source);
    return p.document();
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
}
