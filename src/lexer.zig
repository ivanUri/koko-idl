//! Allocation-free, source-backed WebIDL scanner.
const std = @import("std");

pub const Kind = enum { identifier, string, number, punctuation, eof };
pub const Token = struct {
    kind: Kind,
    lexeme: []const u8,
    offset: usize,
    line: usize,
    column: usize,
};

pub const Error = error{ InvalidCharacter, UnterminatedComment, UnterminatedString, InvalidEscape, InvalidNumber };

pub const Scanner = struct {
    source: []const u8,
    index: usize = 0,
    line: usize = 1,
    column: usize = 1,

    pub fn init(source: []const u8) Scanner {
        return .{ .source = source };
    }

    fn advance(self: *Scanner) u8 {
        const c = self.source[self.index];
        self.index += 1;
        if (c == '\n') {
            self.line += 1;
            self.column = 1;
        } else {
            self.column += 1;
        }
        return c;
    }

    fn peek(self: *const Scanner, lookahead: usize) u8 {
        if (lookahead >= self.source.len - self.index) return 0;
        return self.source[self.index + lookahead];
    }

    fn isIdentStart(c: u8) bool {
        return std.ascii.isAlphabetic(c) or c == '_';
    }

    fn isIdentContinue(c: u8) bool {
        return isIdentStart(c) or std.ascii.isDigit(c) or c == '-';
    }

    pub fn next(self: *Scanner) Error!Token {
        while (self.index < self.source.len) {
            const c = self.peek(0);
            if (std.ascii.isWhitespace(c)) {
                _ = self.advance();
            } else if (c == '/' and self.peek(1) == '/') {
                while (self.index < self.source.len and self.peek(0) != '\n') _ = self.advance();
            } else if (c == '/' and self.peek(1) == '*') {
                _ = self.advance();
                _ = self.advance();
                var closed = false;
                while (self.index < self.source.len) {
                    if (self.peek(0) == '*' and self.peek(1) == '/') {
                        _ = self.advance();
                        _ = self.advance();
                        closed = true;
                        break;
                    }
                    _ = self.advance();
                }
                if (!closed) return error.UnterminatedComment;
            } else break;
        }

        const start = self.index;
        const line = self.line;
        const column = self.column;
        if (start == self.source.len) return .{ .kind = .eof, .lexeme = "", .offset = start, .line = line, .column = column };

        const c = self.peek(0);
        var kind: Kind = undefined;
        if (isIdentStart(c)) {
            kind = .identifier;
            _ = self.advance();
            while (isIdentContinue(self.peek(0))) _ = self.advance();
        } else if (std.ascii.isDigit(c) or
            (c == '.' and std.ascii.isDigit(self.peek(1))) or
            (c == '-' and (std.ascii.isDigit(self.peek(1)) or (self.peek(1) == '.' and std.ascii.isDigit(self.peek(2))))))
        {
            kind = .number;
            if (c == '-') _ = self.advance();
            if (self.peek(0) == '0' and (self.peek(1) == 'x' or self.peek(1) == 'X')) {
                _ = self.advance();
                _ = self.advance();
                const hex_start = self.index;
                while (std.ascii.isHex(self.peek(0))) _ = self.advance();
                if (self.index == hex_start) return error.InvalidNumber;
            } else {
                const integer_start = self.index;
                while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
                if (self.peek(0) == '.') {
                    _ = self.advance();
                    while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
                }
                if (self.index == integer_start) return error.InvalidNumber;
                if (self.peek(0) == 'e' or self.peek(0) == 'E') {
                    _ = self.advance();
                    if (self.peek(0) == '+' or self.peek(0) == '-') _ = self.advance();
                    const exponent_start = self.index;
                    while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
                    if (self.index == exponent_start) return error.InvalidNumber;
                }
            }
        } else if (c == '"') {
            kind = .string;
            _ = self.advance();
            var closed = false;
            while (self.index < self.source.len) {
                if (self.peek(0) == '"') {
                    _ = self.advance();
                    closed = true;
                    break;
                }
                if (self.peek(0) == '\\') {
                    _ = self.advance();
                    if (self.index == self.source.len) return error.UnterminatedString;
                    if (self.peek(0) == '\n' or self.peek(0) == '\r') return error.InvalidEscape;
                    _ = self.advance();
                    continue;
                }
                if (self.peek(0) == '\n' or self.peek(0) == '\r') return error.InvalidEscape;
                _ = self.advance();
            }
            if (!closed) return error.UnterminatedString;
        } else if (c == '.' and self.peek(1) == '.' and self.peek(2) == '.') {
            kind = .punctuation;
            _ = self.advance();
            _ = self.advance();
            _ = self.advance();
        } else if (std.mem.indexOfScalar(u8, "{}();,?[]=<>:|&=+-", c) != null) {
            kind = .punctuation;
            _ = self.advance();
        } else {
            return error.InvalidCharacter;
        }
        return .{ .kind = kind, .lexeme = self.source[start..self.index], .offset = start, .line = line, .column = column };
    }
};

test "scanner tracks source spans and ignores comments" {
    var scanner = Scanner.init("// x\ninterface Foo { /* y */ attribute DOMString title; };");
    const first = try scanner.next();
    try std.testing.expectEqualStrings("interface", first.lexeme);
    try std.testing.expectEqual(@as(usize, 2), first.line);
    try std.testing.expectEqualStrings("Foo", (try scanner.next()).lexeme);
}

test "scanner rejects incomplete tokens" {
    var scanner = Scanner.init("/*");
    try std.testing.expectError(error.UnterminatedComment, scanner.next());
    var string_scanner = Scanner.init("\"abc");
    try std.testing.expectError(error.UnterminatedString, string_scanner.next());
}

test "scanner handles WebIDL numeric forms, ellipsis and escaped strings" {
    var scanner = Scanner.init("-1.25e+2 0x2a ... \"a\\\"b\"");
    try std.testing.expectEqualStrings("-1.25e+2", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("0x2a", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("...", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("\"a\\\"b\"", (try scanner.next()).lexeme);
}

test "scanner rejects malformed exponents and hexadecimal numbers" {
    var exponent = Scanner.init("1e+");
    try std.testing.expectError(error.InvalidNumber, exponent.next());
    var hexadecimal = Scanner.init("0x");
    try std.testing.expectError(error.InvalidNumber, hexadecimal.next());
}
