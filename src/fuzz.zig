const std = @import("std");
const codegen = @import("codegen.zig");
const ir = @import("ir.zig");
const parser = @import("parser.zig");
const semantic = @import("semantic.zig");

fn exerciseParserSemantic(allocator: std.mem.Allocator, source: []const u8) !void {
    const document = try parser.parseDocument(allocator, source);
    try semantic.analyze(document);
}

fn exerciseCompilerPipeline(allocator: std.mem.Allocator, source: []const u8) !void {
    const document = try parser.parseDocument(allocator, source);
    try semantic.analyze(document);
    const module = try ir.lower(allocator, document);
    _ = try codegen.generateIR(allocator, module);
}

fn exerciseWithPageAllocator(source: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    exerciseParserSemantic(arena.allocator(), source) catch return;
}

fn generate(_: void, smith: *std.testing.Smith) !void {
    var buffer: [4096]u8 = undefined;
    const length = smith.slice(&buffer);
    exerciseWithPageAllocator(buffer[0..length]);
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
        exerciseWithPageAllocator(buffer[0..length]);
    }
}

const CorpusExpectation = enum { accepted, rejected };

const CorpusCase = struct {
    source: []const u8,
    expectation: CorpusExpectation,
};

const deterministic_corpus = [_]CorpusCase{
    .{ .source = "interface Stable { readonly attribute DOMString name; long add(long a, long b); };", .expectation = .accepted },
    .{ .source = "dictionary Options { boolean enabled = true; sequence<DOMString> labels; };", .expectation = .accepted },
    .{ .source = "interface Base {}; interface Child : Base {};", .expectation = .accepted },
    .{ .source = "enum Color { \"red\", \"blue\" }; typedef long Count; interface Values { Count get(); };", .expectation = .accepted },
    .{ .source = "interface Broken {", .expectation = .rejected },
    .{ .source = "enum Color { red };", .expectation = .rejected },
    .{ .source = "interface Duplicate { long value(); long value(); };", .expectation = .rejected },
    .{ .source = "interface Child : Missing {};", .expectation = .rejected },
    .{ .source = "dictionary Bad { required DOMString name = \"x\"; };", .expectation = .rejected },
};

fn accepts(source: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    exerciseParserSemantic(arena.allocator(), source) catch return false;
    return true;
}

fn nextState(state: *u64) u64 {
    state.* ^= state.* << 7;
    state.* ^= state.* >> 9;
    state.* ^= state.* << 8;
    return state.*;
}

fn mutate(template: []const u8, index: usize, buffer: []u8) []const u8 {
    const length = @min(template.len, buffer.len);
    @memcpy(buffer[0..length], template[0..length]);
    if (length == 0) return buffer[0..0];

    var state: u64 = 0x9e3779b97f4a7c15 ^ @as(u64, @intCast(index));
    const mutations = 1 + index % 4;
    for (0..mutations) |_| {
        const random = nextState(&state);
        const position = @as(usize, @intCast(random % length));
        buffer[position] = @truncate(random >> 32);
    }
    return buffer[0..length];
}

const MutationSummary = struct {
    accepted: usize = 0,
    rejected: usize = 0,
    digest: u64 = 0,
};

fn runMutationBatch() MutationSummary {
    var summary = MutationSummary{};
    var buffer: [768]u8 = undefined;
    for (0..256) |index| {
        const template = deterministic_corpus[index % deterministic_corpus.len].source;
        const source = mutate(template, index, &buffer);
        const accepted_case = accepts(source);
        if (accepted_case) summary.accepted += 1 else summary.rejected += 1;
        summary.digest ^= @as(u64, @intCast(source.len + index));
        summary.digest *%= 1099511628211;
        summary.digest ^= if (accepted_case) 1 else 0;
    }
    return summary;
}

test "deterministic stability corpus covers parser semantic IR and codegen" {
    for (deterministic_corpus) |case| {
        const first = accepts(case.source);
        const second = accepts(case.source);
        try std.testing.expectEqual(first, second);
        try std.testing.expectEqual(case.expectation == .accepted, first);
        if (first) {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            try exerciseCompilerPipeline(arena.allocator(), case.source);
        }
    }
}

test "deterministic mutation corpus is repeatable and exercises failures" {
    const first = runMutationBatch();
    const second = runMutationBatch();
    try std.testing.expectEqual(first.accepted, second.accepted);
    try std.testing.expectEqual(first.rejected, second.rejected);
    try std.testing.expectEqual(first.digest, second.digest);
    try std.testing.expect(first.rejected > 0);
}

fn allocationFailurePipeline(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    try exerciseCompilerPipeline(arena.allocator(), "interface Stable { long add(long a, long b); }; dictionary Options { sequence<DOMString> labels; };");
}

test "full compiler pipeline releases allocations on induced failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailurePipeline, .{});
}
