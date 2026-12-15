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

    fn isAsciiLetter(c: u8) bool {
        return (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z');
    }

    fn beginsIdentifier(self: *const Scanner) bool {
        const c = self.peek(0);
        return isAsciiLetter(c) or
            ((c == '_' or c == '-') and isAsciiLetter(self.peek(1)));
    }

    fn isIdentContinue(c: u8) bool {
        return isAsciiLetter(c) or std.ascii.isDigit(c) or c == '_' or c == '-';
    }

    fn consumeExponent(self: *Scanner) void {
        if (self.peek(0) != 'e' and self.peek(0) != 'E') return;
        var lookahead: usize = 1;
        if (self.peek(lookahead) == '+' or self.peek(lookahead) == '-') lookahead += 1;
        if (!std.ascii.isDigit(self.peek(lookahead))) return;
        _ = self.advance();
        if (self.peek(0) == '+' or self.peek(0) == '-') _ = self.advance();
        while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
    }

    fn consumeNumber(self: *Scanner) void {
        if (self.peek(0) == '-') _ = self.advance();

        if (self.peek(0) == '0' and (self.peek(1) == 'x' or self.peek(1) == 'X') and
            std.ascii.isHex(self.peek(2)))
        {
            _ = self.advance();
            _ = self.advance();
            while (std.ascii.isHex(self.peek(0))) _ = self.advance();
            return;
        }

        if (self.peek(0) == '.') {
            _ = self.advance();
            while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
            consumeExponent(self);
            return;
        }

        if (self.peek(0) == '0') {
            _ = self.advance();
            while (self.peek(0) >= '0' and self.peek(0) <= '7') _ = self.advance();
        } else {
            while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
        }

        if (self.peek(0) == '.') {
            _ = self.advance();
            while (std.ascii.isDigit(self.peek(0))) _ = self.advance();
        }
        consumeExponent(self);
    }

    pub fn next(self: *Scanner) Error!Token {
        while (self.index < self.source.len) {
            const c = self.peek(0);
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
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
        if (self.beginsIdentifier()) {
            kind = .identifier;
            if (c == '_' or c == '-') _ = self.advance();
            _ = self.advance();
            while (isIdentContinue(self.peek(0))) _ = self.advance();
        } else if (std.ascii.isDigit(c) or
            (c == '.' and std.ascii.isDigit(self.peek(1))) or
            (c == '-' and (std.ascii.isDigit(self.peek(1)) or (self.peek(1) == '.' and std.ascii.isDigit(self.peek(2))))))
        {
            kind = .number;
            self.consumeNumber();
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
                _ = self.advance();
            }
            if (!closed) return error.UnterminatedString;
        } else if (c == '.' and self.peek(1) == '.' and self.peek(2) == '.') {
            kind = .punctuation;
            _ = self.advance();
            _ = self.advance();
            _ = self.advance();
        } else {
            kind = .punctuation;
            _ = self.advance();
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

test "scanner handles WebIDL numeric forms, ellipsis and strings" {
    var scanner = Scanner.init("-1.25e+2 0x2a 077 ... \"a\\\\b\"");
    try std.testing.expectEqualStrings("-1.25e+2", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("0x2a", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("077", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("...", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("\"a\\\\b\"", (try scanner.next()).lexeme);
}

test "scanner uses lexical longest-match boundaries" {
    var scanner = Scanner.init("-name 08 1e+ 0x");
    try std.testing.expectEqualStrings("-name", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("0", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("8", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("1", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("e", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("+", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("0", (try scanner.next()).lexeme);
    try std.testing.expectEqualStrings("x", (try scanner.next()).lexeme);
}

test "scanner follows whitespace, string and other productions" {
    var whitespace = Scanner.init("\x0bfoo");
    try std.testing.expectEqual(Kind.punctuation, (try whitespace.next()).kind);
    try std.testing.expectEqualStrings("foo", (try whitespace.next()).lexeme);

    var string = Scanner.init("\"line\n\\\"\"");
    try std.testing.expectEqualStrings("\"line\n\\\"", (try string.next()).lexeme);

    var other = Scanner.init("@!");
    try std.testing.expectEqualStrings("@", (try other.next()).lexeme);
    try std.testing.expectEqualStrings("!", (try other.next()).lexeme);
}
