const std = @import("std");
const codegen = @import("codegen.zig");
const conversion = @import("conversion.zig");
const ir = @import("ir.zig");
const parser = @import("parser.zig");
const runtime = @import("runtime.zig");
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

fn classifyWithPageAllocator(source: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    exerciseParserSemantic(arena.allocator(), source) catch return false;
    return true;
}

fn generate(_: void, smith: *std.testing.Smith) !void {
    var buffer: [4096]u8 = undefined;
    const length = smith.slice(&buffer);
    exerciseWithPageAllocator(buffer[0..length]);
}

test "fuzz lexer parser and semantic analyzer" {
    try std.testing.fuzz({}, generate, .{});
}

const StressSummary = struct {
    iterations: usize = 0,
    accepted: usize = 0,
    rejected: usize = 0,
    digest: u64 = 14695981039346656037,
};

fn runMalformedStress() StressSummary {
    var summary = StressSummary{};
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
        const accepted_case = classifyWithPageAllocator(buffer[0..length]);
        summary.iterations += 1;
        if (accepted_case) summary.accepted += 1 else summary.rejected += 1;
        summary.digest ^= @as(u64, @intCast(length + iteration));
        summary.digest *%= 1099511628211;
        summary.digest ^= if (accepted_case) 1 else 0;
    }
    return summary;
}

test "deterministic malformed-input stress has stable classification" {
    const first = runMalformedStress();
    const second = runMalformedStress();
    try std.testing.expectEqual(@as(usize, 2000), first.iterations);
    try std.testing.expectEqual(first.iterations, second.iterations);
    try std.testing.expectEqual(first.accepted, second.accepted);
    try std.testing.expectEqual(first.rejected, second.rejected);
    try std.testing.expectEqual(first.digest, second.digest);
    std.debug.print("malformed-stress iterations={d} accepted={d} rejected={d} digest={d}\n", .{ first.iterations, first.accepted, first.rejected, first.digest });
    try std.testing.expect(first.rejected > 0);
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
    std.debug.print("mutation-corpus cases={d} accepted={d} rejected={d} digest={d}\n", .{ first.accepted + first.rejected, first.accepted, first.rejected, first.digest });
    try std.testing.expect(first.rejected > 0);
}

const ReferenceHostState = struct {
    number: f64 = 257.0,
};

const ReferenceHost = struct {
    fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        _ = userdata;
        return .number;
    }

    fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        const state: *ReferenceHostState = @ptrCast(@alignCast(userdata));
        return state.number;
    }

    fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
        return &.{};
    }

    fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
        return error.Unsupported;
    }

    fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
        return error.Unsupported;
    }
};

test "reference differential matrix keeps parser semantic conversion and runtime independent" {
    const reference_cases = [_]struct {
        source: []const u8,
        accepted: bool,
    }{
        .{ .source = "interface Stable { long add(long a, long b); };", .accepted = true },
        .{ .source = "dictionary Options { boolean enabled = true; };", .accepted = true },
        .{ .source = "interface Broken {", .accepted = false },
        .{ .source = "enum Color { red };", .accepted = false },
    };
    for (reference_cases) |case| {
        try std.testing.expectEqual(case.accepted, accepts(case.source));
        if (case.accepted) {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            try exerciseCompilerPipeline(arena.allocator(), case.source);
        }
    }

    var state = ReferenceHostState{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = ReferenceHost.typeOf,
        .toNumber = ReferenceHost.number,
        .toStringUtf16 = ReferenceHost.string,
        .get = ReferenceHost.get,
        .call = ReferenceHost.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };
    try std.testing.expect(!try runtime.isObject(&adapter, value));
    try std.testing.expectEqual(state.number, try runtime.toNumber(&adapter, value));
    const converted = try conversion.numericValue(&adapter, value, .{ .integer = .{ .target = .byte, .mode = .modulo } });
    switch (converted) {
        .byte => |number| try std.testing.expectEqual(@as(i8, 1), number),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectError(error.Unsupported, conversion.objectValue(&adapter, value));
}

const DifferentialCase = struct {
    name: []const u8,
    source: []const u8,
    parse_ok: bool,
    semantic_ok: bool,
};

// These expectations are authored independently of the implementation.  A
// successful parse is not treated as a successful semantic analysis, and a
// semantic rejection must never be silently converted into an IR/codegen
// success.  The matrix intentionally includes both parser and semantic
// failures so each stage is exercised at its own boundary.
const differential_cases = [_]DifferentialCase{
    .{ .name = "interface", .source = "interface Stable { long add(long a, long b); };", .parse_ok = true, .semantic_ok = true },
    .{ .name = "dictionary", .source = "dictionary Options { boolean enabled = true; sequence<DOMString> labels; };", .parse_ok = true, .semantic_ok = true },
    .{ .name = "enum and typedef", .source = "enum Color { \"red\", \"blue\" }; typedef long Count; interface Values { Count get(); };", .parse_ok = true, .semantic_ok = true },
    .{ .name = "inheritance", .source = "interface Base {}; interface Child : Base {};", .parse_ok = true, .semantic_ok = true },
    .{ .name = "duplicate member", .source = "interface Duplicate { long value(); long value(); };", .parse_ok = true, .semantic_ok = false },
    .{ .name = "unknown parent", .source = "interface Child : Missing {};", .parse_ok = true, .semantic_ok = false },
    .{ .name = "required default", .source = "dictionary Bad { required DOMString name = \"x\"; };", .parse_ok = true, .semantic_ok = false },
    .{ .name = "unterminated interface", .source = "interface Broken {", .parse_ok = false, .semantic_ok = false },
    .{ .name = "unquoted enum", .source = "enum Color { red };", .parse_ok = false, .semantic_ok = false },
};

test "independent differential matrix covers every compiler stage" {
    for (differential_cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            try std.testing.expect(!case.parse_ok);
            try std.testing.expect(err != error.OutOfMemory);
            continue;
        };
        try std.testing.expect(case.parse_ok);

        semantic.analyze(document) catch |err| {
            try std.testing.expect(!case.semantic_ok);
            try std.testing.expect(err != error.OutOfMemory);
            continue;
        };
        try std.testing.expect(case.semantic_ok);

        const module = ir.lower(arena.allocator(), document) catch |err| {
            std.debug.print("differential case={s} IR error={s}\n", .{ case.name, @errorName(err) });
            return err;
        };
        const first = try codegen.generateIR(arena.allocator(), module);
        const second = try codegen.generateIR(arena.allocator(), module);
        try std.testing.expectEqualSlices(u8, first, second);
        try std.testing.expect(first.len > 0);
    }
}

test "independent numeric conversion vectors preserve normative modulo results" {
    const vectors = [_]struct { input: f64, expected: i8 }{
        .{ .input = 0, .expected = 0 },
        .{ .input = 257, .expected = 1 },
        .{ .input = -257, .expected = -1 },
        .{ .input = 128, .expected = -128 },
        .{ .input = -129, .expected = 127 },
    };
    var state = ReferenceHostState{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = ReferenceHost.typeOf,
        .toNumber = ReferenceHost.number,
        .toStringUtf16 = ReferenceHost.string,
        .get = ReferenceHost.get,
        .call = ReferenceHost.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };
    for (vectors) |vector| {
        state.number = vector.input;
        const converted = try conversion.numericValue(&adapter, value, .{ .integer = .{ .target = .byte, .mode = .modulo } });
        switch (converted) {
            .byte => |number| try std.testing.expectEqual(vector.expected, number),
            else => return error.TestUnexpectedResult,
        }
    }
}

fn allocationFailurePipeline(allocator: std.mem.Allocator, source: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    try exerciseCompilerPipeline(arena.allocator(), source);
}

test "full compiler pipeline releases allocations on induced failure" {
    const sources = [_][]const u8{
        "interface Stable { long add(long a, long b); }; dictionary Options { sequence<DOMString> labels; };",
        "enum Color { \"red\", \"blue\" }; typedef long Count; interface Values { Count get(); };",
        "interface Base {}; interface Child : Base {};",
    };
    for (sources) |source| {
        try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailurePipeline, .{source});
    }
}
