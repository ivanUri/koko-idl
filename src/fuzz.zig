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
    const first = try codegen.generateIR(allocator, module);
    const second = try codegen.generateIR(allocator, module);
    try std.testing.expectEqualSlices(u8, first, second);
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

fn absorbDigest(digest: *u64, bytes: []const u8) void {
    digest.* ^= @as(u64, @intCast(bytes.len));
    digest.* *%= 1099511628211;
    for (bytes) |byte| {
        digest.* ^= @as(u64, byte);
        digest.* *%= 1099511628211;
    }
}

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
        absorbDigest(&summary.digest, buffer[0..length]);
        summary.digest ^= @as(u64, @intCast(iteration));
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
        absorbDigest(&summary.digest, source);
        summary.digest ^= @as(u64, @intCast(index));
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

    // Accepted mutations must also survive lowering and code generation. This
    // catches inputs that remain semantically valid while corrupting source
    // metadata or generated output.
    var buffer: [768]u8 = undefined;
    var compiled: usize = 0;
    for (0..256) |index| {
        const template = deterministic_corpus[index % deterministic_corpus.len].source;
        const source = mutate(template, index, &buffer);
        if (!accepts(source)) continue;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        try exerciseCompilerPipeline(arena.allocator(), source);
        compiled += 1;
    }
    try std.testing.expectEqual(first.accepted, compiled);
}

const AsyncLifecycleSummary = struct {
    iterations: usize = 0,
    queued: usize = 0,
    stale_completions: usize = 0,
    finished: usize = 0,
    digest: u64 = 14695981039346656037,
};

const AsyncLifecycleHost = struct {
    fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        return .object;
    }

    fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        return 0;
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

fn runAsyncLifecycleStress() runtime.Error!AsyncLifecycleSummary {
    var summary = AsyncLifecycleSummary{};
    var marker: u8 = 0;
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&marker),
        .typeOf = AsyncLifecycleHost.typeOf,
        .toNumber = AsyncLifecycleHost.number,
        .toStringUtf16 = AsyncLifecycleHost.string,
        .get = AsyncLifecycleHost.get,
        .call = AsyncLifecycleHost.call,
    };
    const target = runtime.Value{ .handle = @ptrCast(&marker) };
    var promises: [3]u8 = .{ 1, 2, 3 };
    for (0..256) |index| {
        var state = try runtime.createDefaultAsyncIteratorState(&adapter, target, switch (index % 3) {
            0 => .key,
            1 => .value,
            else => .key_value,
        });
        const first = runtime.Value{ .handle = @ptrCast(&promises[0]) };
        const second = runtime.Value{ .handle = @ptrCast(&promises[1]) };
        const final = runtime.Value{ .handle = @ptrCast(&promises[2]) };
        if (try runtime.beginDefaultAsyncIteratorOperation(&adapter, &state, first) != .started) return error.TypeError;
        if (index % 2 == 0) {
            summary.queued += 1;
            if (try runtime.beginDefaultAsyncIteratorOperation(&adapter, &state, second) != .queued) return error.TypeError;
            if (runtime.completeDefaultAsyncIteratorOperation(&state, first, false)) |_| {
                return error.TypeError;
            } else |err| if (err != error.TypeError) return err;
            summary.stale_completions += 1;
            try runtime.completeDefaultAsyncIteratorOperation(&state, second, index % 4 == 0);
        } else {
            try runtime.rejectDefaultAsyncIteratorOperation(&state, first);
        }
        if (!state.is_finished) {
            if (try runtime.beginDefaultAsyncIteratorOperation(&adapter, &state, final) != .started) return error.TypeError;
            try runtime.completeDefaultAsyncIteratorOperation(&state, final, true);
        }
        if (!state.is_finished) return error.TypeError;
        if (try runtime.beginDefaultAsyncIteratorOperation(&adapter, &state, first) != .finished) return error.TypeError;
        summary.iterations += 1;
        summary.finished += @intFromBool(state.is_finished);
        summary.digest ^= @as(u64, @intCast(index));
        summary.digest *%= 1099511628211;
        summary.digest ^= @as(u64, @backingInt(state.kind));
        summary.digest *%= 1099511628211;
    }
    return summary;
}

test "deterministic async iterator lifecycle stress rejects stale completion and preserves finish state" {
    const first = try runAsyncLifecycleStress();
    const second = try runAsyncLifecycleStress();
    try std.testing.expectEqual(first.iterations, second.iterations);
    try std.testing.expectEqual(first.queued, second.queued);
    try std.testing.expectEqual(first.stale_completions, second.stale_completions);
    try std.testing.expectEqual(first.finished, second.finished);
    try std.testing.expectEqual(first.digest, second.digest);
    try std.testing.expectEqual(@as(usize, 256), first.iterations);
    try std.testing.expectEqual(@as(usize, 128), first.queued);
    try std.testing.expectEqual(first.queued, first.stale_completions);
    try std.testing.expectEqual(first.iterations, first.finished);
    std.debug.print("async-lifecycle iterations={d} queued={d} stale={d} finished={d} digest={d}\n", .{ first.iterations, first.queued, first.stale_completions, first.finished, first.digest });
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

const DifferentialHostState = struct {
    kind: runtime.ValueKind,
    number_value: f64,
    boolean_value: bool,
    callable: bool,
    string_value: []const u16,
    property_value: runtime.Value,
    call_result: runtime.Value,
    call_count: usize = 0,
    collection_size: usize = 0,
    collection_entries: []const runtime.KeyedCollectionEntry,
    lookup_value: runtime.Value,
    lookup_releases: usize = 0,
    item_releases: usize = 0,
    set_calls: usize = 0,
    add_calls: usize = 0,
    delete_calls: usize = 0,
    clear_calls: usize = 0,
    for_each_calls: usize = 0,
};

const DifferentialHost = struct {
    fn state(userdata: *anyopaque) *DifferentialHostState {
        return @ptrCast(@alignCast(userdata));
    }

    fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        return state(userdata).kind;
    }

    fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        return state(userdata).number_value;
    }

    fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
        return allocator.dupe(u16, state(userdata).string_value) catch error.OutOfMemory;
    }

    fn get(userdata: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
        return state(userdata).property_value;
    }

    fn getProperty(userdata: *anyopaque, _: runtime.Value, _: runtime.OwnPropertyKey) runtime.Error!runtime.PropertyResult {
        return .{ .value = state(userdata).property_value };
    }

    fn call(userdata: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
        const host = state(userdata);
        host.call_count += 1;
        return host.call_result;
    }

    fn toBoolean(userdata: *anyopaque, _: runtime.Value) runtime.Error!bool {
        return state(userdata).boolean_value;
    }

    fn isCallable(userdata: *anyopaque, _: runtime.Value) runtime.Error!bool {
        return state(userdata).callable;
    }

    fn collectionSize(userdata: *anyopaque, _: runtime.KeyedCollectionKind, _: runtime.Value) runtime.Error!usize {
        return state(userdata).collection_size;
    }

    fn releaseLookup(userdata: *anyopaque, _: *const runtime.KeyedCollectionLookup) void {
        state(userdata).lookup_releases += 1;
    }

    fn collectionGet(userdata: *anyopaque, _: runtime.Value, _: runtime.Value) runtime.Error!runtime.KeyedCollectionLookup {
        return .{ .found = true, .value = state(userdata).lookup_value, .release = releaseLookup };
    }

    fn collectionHas(_: *anyopaque, _: runtime.KeyedCollectionKind, _: runtime.Value, _: runtime.Value) runtime.Error!bool {
        return true;
    }

    fn collectionSet(userdata: *anyopaque, _: runtime.Value, _: runtime.Value, _: runtime.Value) runtime.Error!void {
        state(userdata).set_calls += 1;
    }

    fn collectionAdd(userdata: *anyopaque, _: runtime.Value, _: runtime.Value) runtime.Error!void {
        state(userdata).add_calls += 1;
    }

    fn collectionDelete(userdata: *anyopaque, _: runtime.KeyedCollectionKind, _: runtime.Value, _: runtime.Value) runtime.Error!bool {
        state(userdata).delete_calls += 1;
        return true;
    }

    fn collectionClear(userdata: *anyopaque, _: runtime.KeyedCollectionKind, _: runtime.Value) runtime.Error!void {
        state(userdata).clear_calls += 1;
    }

    fn releaseItems(userdata: *anyopaque, _: []const runtime.KeyedCollectionEntry) void {
        state(userdata).item_releases += 1;
    }

    fn collectionItems(userdata: *anyopaque, kind: runtime.KeyedCollectionKind, _: runtime.Value, iteration: runtime.KeyedCollectionIteration) runtime.Error!runtime.KeyedCollectionItems {
        const host = state(userdata);
        return .{ .kind = kind, .iteration = iteration, .entries = host.collection_entries, .release = releaseItems };
    }

    fn collectionForEach(userdata: *anyopaque, _: runtime.KeyedCollectionKind, _: runtime.Value, _: runtime.Value, _: ?runtime.Value) runtime.Error!void {
        state(userdata).for_each_calls += 1;
    }
};

test "independent differential matrix covers remaining semantic conversion and runtime contracts" {
    const semantic_cases = [_]struct { source: []const u8, accepted: bool }{
        .{ .source = "[Exposed=Window] interface X {};", .accepted = true },
        .{ .source = "callback Handler = undefined(); interface X { undefined use(Handler value); };", .accepted = true },
        .{ .source = "dictionary Options { any objectValue = {}; any sequenceValue = []; };", .accepted = true },
        .{ .source = "interface X { iterable<DOMString>; };", .accepted = true },
        .{ .source = "interface X { async_iterable<long>; };", .accepted = true },
        .{ .source = "interface X { attribute Promise<DOMString> pending; };", .accepted = false },
        .{ .source = "interface X { undefined f(object value); undefined f(sequence<long> value); };", .accepted = false },
        .{ .source = "dictionary Options { long value; }; interface X { undefined use(Options? value); };", .accepted = false },
        .{ .source = "interface X { [Reflect=foo] attribute DOMString title; };", .accepted = false },
        .{ .source = "interface Map { maplike<DOMString, long>; Map set(DOMString key, long value); boolean delete(DOMString key); undefined clear(); };", .accepted = true },
    };
    for (semantic_cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            try std.testing.expect(!case.accepted);
            try std.testing.expect(err != error.OutOfMemory);
            continue;
        };
        semantic.analyze(document) catch |err| {
            try std.testing.expect(!case.accepted);
            try std.testing.expect(err != error.OutOfMemory);
            continue;
        };
        try std.testing.expect(case.accepted);
    }

    var marker: u8 = 0;
    const object = runtime.Value{ .handle = @ptrCast(&marker) };
    const function = runtime.Value{ .handle = @ptrCast(&marker) };
    const entries = [_]runtime.KeyedCollectionEntry{
        .{ .key = object, .value = function },
        .{ .key = function, .value = object },
    };
    var host = DifferentialHostState{
        .kind = .number,
        .number_value = 257,
        .boolean_value = true,
        .callable = true,
        .string_value = &[_]u16{ 'b', 'l', 'u', 'e' },
        .property_value = function,
        .call_result = object,
        .collection_size = entries.len,
        .collection_entries = &entries,
        .lookup_value = function,
    };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&host),
        .typeOf = DifferentialHost.typeOf,
        .toNumber = DifferentialHost.number,
        .toStringUtf16 = DifferentialHost.string,
        .get = DifferentialHost.get,
        .getProperty = DifferentialHost.getProperty,
        .call = DifferentialHost.call,
        .toBoolean = DifferentialHost.toBoolean,
        .isCallable = DifferentialHost.isCallable,
        .keyedCollectionSize = DifferentialHost.collectionSize,
        .keyedCollectionGet = DifferentialHost.collectionGet,
        .keyedCollectionHas = DifferentialHost.collectionHas,
        .keyedCollectionSet = DifferentialHost.collectionSet,
        .keyedCollectionAdd = DifferentialHost.collectionAdd,
        .keyedCollectionDelete = DifferentialHost.collectionDelete,
        .keyedCollectionClear = DifferentialHost.collectionClear,
        .keyedCollectionItems = DifferentialHost.collectionItems,
        .keyedCollectionForEach = DifferentialHost.collectionForEach,
    };

    host.number_value = 257;
    try std.testing.expectEqual(@as(i8, 1), try conversion.integerValue(i8, &adapter, object, .modulo));
    host.number_value = -129;
    try std.testing.expectEqual(@as(i8, 127), try conversion.integerValue(i8, &adapter, object, .modulo));
    host.kind = .string;
    try std.testing.expectEqual(@as(usize, 1), try conversion.enumerationValue(&adapter, object, std.testing.allocator, &[_][]const u16{ &[_]u16{ 'r', 'e', 'd' }, &[_]u16{ 'b', 'l', 'u', 'e' } }));
    host.kind = .boolean;
    try std.testing.expect(try conversion.booleanValue(&adapter, object));
    host.kind = .object;
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr((try conversion.objectValue(&adapter, object)).handle));
    host.kind = .function;
    try std.testing.expectEqual(@intFromPtr(function.handle), @intFromPtr((try conversion.callbackFunctionValue(&adapter, function)).handle));
    host.kind = .null;
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr((try conversion.dictionaryValue(&adapter, object)).handle));
    try std.testing.expectError(error.TypeError, conversion.objectValue(&adapter, object));

    host.kind = .object;
    const special = runtime.OperationDescriptor{ .key = .{ .string = "toJSON" }, .candidates = &[_]runtime.OverloadCandidate{.{ .min_arguments = 0, .max_arguments = 0, .specificity = 1 }}, .kind = .to_json };
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr((try runtime.invokeSpecialOperation(&adapter, object, special, &.{})).handle));
    try std.testing.expectEqual(@as(usize, 1), host.call_count);
    const ordinary = runtime.OperationDescriptor{ .key = .{ .string = "call" }, .candidates = special.candidates };
    try std.testing.expectError(error.TypeError, runtime.invokeSpecialOperation(&adapter, object, ordinary, &.{}));

    try std.testing.expectEqual(entries.len, try runtime.keyedCollectionSize(&adapter, .maplike, object));
    var lookup = try runtime.keyedCollectionGet(&adapter, .maplike, object, function);
    try std.testing.expect(lookup.found);
    runtime.releaseKeyedCollectionLookup(&adapter, &lookup);
    try std.testing.expectEqual(@as(usize, 1), host.lookup_releases);
    try std.testing.expect(try runtime.keyedCollectionHas(&adapter, .maplike, object, function));
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr((try runtime.keyedCollectionSet(&adapter, .maplike, object, function, object)).handle));
    try std.testing.expectEqual(@as(usize, 1), host.set_calls);
    var map_keys = try runtime.keyedCollectionKeys(&adapter, .maplike, object);
    try std.testing.expectEqual(runtime.KeyedCollectionIteration.keys, map_keys.iteration);
    try std.testing.expectEqual(@as(usize, 2), map_keys.entries.len);
    runtime.releaseKeyedCollectionItems(&adapter, &map_keys);
    host.collection_entries = &[_]runtime.KeyedCollectionEntry{.{ .key = object, .value = object }};
    var set_iterator = try runtime.keyedCollectionIterator(&adapter, .setlike, object);
    try std.testing.expectEqual(runtime.KeyedCollectionIteration.values, set_iterator.iteration);
    runtime.releaseKeyedCollectionItems(&adapter, &set_iterator);
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr((try runtime.keyedCollectionAdd(&adapter, .setlike, object, object)).handle));
    try std.testing.expectEqual(@as(usize, 1), host.add_calls);
    try std.testing.expect(try runtime.keyedCollectionDelete(&adapter, .setlike, object, object));
    try runtime.keyedCollectionClear(&adapter, .setlike, object);
    try runtime.keyedCollectionForEach(&adapter, .setlike, object, function, null);
    try std.testing.expectEqual(@as(usize, 1), host.delete_calls);
    try std.testing.expectEqual(@as(usize, 1), host.clear_calls);
    try std.testing.expectEqual(@as(usize, 1), host.for_each_calls);
    try std.testing.expectEqual(@as(usize, 2), host.item_releases);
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
        "callback Handler = undefined(); interface Events { undefined listen(Handler callback); };",
        "interface Keyed { maplike<DOMString, long>; };",
    };
    for (sources) |source| {
        try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailurePipeline, .{source});
    }
}
