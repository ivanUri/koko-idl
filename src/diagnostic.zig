//! Structured diagnostics shared by the CLI and embedding callers.
const std = @import("std");
const lexer = @import("lexer.zig");

pub const Severity = enum { failure, warning, note };
pub const Code = enum {
    unexpected_token,
    invalid_character,
    invalid_number,
    unterminated_comment,
    unterminated_string,
    invalid_escape,
    unsupported_syntax,
    resource_limit,
    semantic_error,
};

pub const Diagnostic = struct {
    severity: Severity = .failure,
    code: Code,
    message: []const u8,
    path: ?[]const u8 = null,
    /// Name of the offending definition. Borrows the input source.
    subject: ?[]const u8 = null,
    offset: usize = 0,
    line: usize = 1,
    column: usize = 1,
};

pub const Report = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(Diagnostic) = .empty,

    pub fn init(allocator: std.mem.Allocator) Report {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Report) void {
        self.items.deinit(self.allocator);
    }

    pub fn add(self: *Report, diagnostic: Diagnostic) !void {
        try self.items.append(self.allocator, diagnostic);
    }

    pub fn addError(self: *Report, path: ?[]const u8, token: lexer.Token, code: Code, message: []const u8) !void {
        try self.add(.{ .code = code, .message = message, .path = path, .offset = token.offset, .line = token.line, .column = token.column });
    }

    fn jsonString(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) !void {
        try out.append(allocator, '"');
        for (value) |byte| {
            switch (byte) {
                '"' => try out.appendSlice(allocator, "\\\""),
                '\\' => try out.appendSlice(allocator, "\\\\"),
                '\n' => try out.appendSlice(allocator, "\\n"),
                '\r' => try out.appendSlice(allocator, "\\r"),
                '\t' => try out.appendSlice(allocator, "\\t"),
                else => try out.append(allocator, byte),
            }
        }
        try out.append(allocator, '"');
    }

    /// Caller owns the returned JSON buffer.
    pub fn toJson(self: *const Report, allocator: std.mem.Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        try out.appendSlice(allocator, "[\n");
        for (self.items.items, 0..) |item, i| {
            if (i != 0) try out.appendSlice(allocator, ",\n");
            try out.appendSlice(allocator, "  {\"severity\":");
            try jsonString(&out, allocator, if (item.severity == .failure) "error" else @tagName(item.severity));
            try out.appendSlice(allocator, ",\"code\":");
            try jsonString(&out, allocator, @tagName(item.code));
            try out.appendSlice(allocator, ",\"message\":");
            try jsonString(&out, allocator, item.message);
            if (item.path) |path| {
                try out.appendSlice(allocator, ",\"path\":");
                try jsonString(&out, allocator, path);
            }
            if (item.subject) |subject| {
                try out.appendSlice(allocator, ",\"subject\":");
                try jsonString(&out, allocator, subject);
            }
            var numbers: [128]u8 = undefined;
            const suffix = try std.fmt.bufPrint(&numbers, ",\"offset\":{d},\"line\":{d},\"column\":{d}}}", .{ item.offset, item.line, item.column });
            try out.appendSlice(allocator, suffix);
        }
        try out.appendSlice(allocator, "\n]");
        return out.toOwnedSlice(allocator);
    }
};

pub fn codeFor(err: anyerror) Code {
    return switch (err) {
        error.UnexpectedToken => .unexpected_token,
        error.InvalidCharacter => .invalid_character,
        error.InvalidNumber => .invalid_number,
        error.UnterminatedComment => .unterminated_comment,
        error.UnterminatedString => .unterminated_string,
        error.InvalidEscape => .invalid_escape,
        error.UnsupportedSyntax, error.NestingTooDeep => .unsupported_syntax,
        error.TooManyDefinitions, error.TooManyTokens, error.SourceTooLarge, error.ResourceLimit, error.OutputTooLarge => .resource_limit,
        else => .semantic_error,
    };
}

test "diagnostics serialize deterministically as JSON" {
    var report = Report.init(std.testing.allocator);
    defer report.deinit();
    const token: lexer.Token = .{ .kind = .eof, .lexeme = "", .offset = 0, .line = 1, .column = 1 };
    try report.addError("input.idl", token, .invalid_character, "invalid character");
    const json = try report.toJson(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings("[\n  {\"severity\":\"error\",\"code\":\"invalid_character\",\"message\":\"invalid character\",\"path\":\"input.idl\",\"offset\":0,\"line\":1,\"column\":1}\n]", json);
}
