const std = @import("std");
const parser = @import("parser.zig");
const semantic = @import("semantic.zig");

fn exercise(source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const document = parser.parseDocument(arena.allocator(), source) catch return;
    _ = semantic.analyze(document) catch return;
}

fn generate(_: void, smith: *std.testing.Smith) !void {
    var buffer: [4096]u8 = undefined;
    const length = smith.slice(&buffer);
    try exercise(buffer[0..length]);
}

test "fuzz lexer parser and semantic analyzer" {
    try std.testing.fuzz({}, generate, .{});
}

test "deterministic malformed-input stress" {
    var state: u64 = 0x4d595df4d0f33173;
    var buffer: [1024]u8 = undefined;
    for (0..2000) |iteration| {
        const length = iteration % (buffer.len + 1);
        for (buffer[0..length]) |*byte| {
            state ^= state << 7;
            state ^= state >> 9;
            state ^= state << 8;
            byte.* = @truncate(state);
        }
        try exercise(buffer[0..length]);
    }
}
