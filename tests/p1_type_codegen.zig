//! Standalone P1 Type Mapping and Codegen acceptance tests.
//!
//! These tests intentionally exercise the public, engine-neutral contracts
//! from outside the implementation files.  They are evidence for cleanup and
//! failure behavior, not a second implementation or a mock-engine conformance
//! claim.

const std = @import("std");
const koko_idl = @import("koko_idl");
const binding_codegen = koko_idl.binding_codegen;
const codegen = koko_idl.codegen;
const conversion = koko_idl.conversion;
const ir = koko_idl.ir;
const parser = koko_idl.parser;
const runtime = koko_idl.runtime;

test "P1-TYPE--004 sequence failure closes once and destroys partial ownership" {
    const State = struct {
        next_count: usize = 0,
        converted: usize = 0,
        closed: usize = 0,
        destroyed: usize = 0,
        marker: u8 = 0,
    };
    const Mock = struct {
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

        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }

        fn next(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.next_count += 1;
            if (state.next_count > 2) return .{ .value = value, .done = true };
            return .{ .value = value, .done = false };
        }

        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).closed += 1;
        }

        fn convert(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) conversion.ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.converted += 1;
            if (state.converted == 2) return error.Exception;
            return 7;
        }

        fn destroy(userdata: *const runtime.Adapter, _: *i32, _: std.mem.Allocator) void {
            (@as(*State, @ptrCast(@alignCast(userdata.userdata)))).destroyed += 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorClose = Mock.close,
    };
    const input = runtime.Value{ .handle = @ptrCast(&state.marker) };

    try std.testing.expectError(
        error.Exception,
        conversion.sequenceValueWithDestroy(i32, std.testing.allocator, &adapter, input, Mock.convert, 4, Mock.destroy),
    );
    try std.testing.expectEqual(@as(usize, 2), state.converted);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
    try std.testing.expectEqual(@as(usize, 1), state.closed);
}

test "P1-TYPE--004 record failure releases snapshot and all converted keys" {
    const State = struct {
        values: usize = 0,
        destroyed_keys: usize = 0,
        snapshot_releases: usize = 0,
        marker: u8 = 0,
    };
    const Mock = struct {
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
            return .{ .handle = undefined };
        }

        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }

        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) conversion.ConversionError!conversion.RecordKeySnapshot {
            return .{ .keys = &.{ "first", "second" }, .context = userdata, .release = releaseSnapshot };
        }

        fn releaseSnapshot(context: *anyopaque, _: std.mem.Allocator) conversion.ConversionError!void {
            (@as(*State, @ptrCast(@alignCast(context)))).snapshot_releases += 1;
        }

        fn convertKey(_: *const runtime.Adapter, key: runtime.PropertyKey, allocator: std.mem.Allocator) conversion.ConversionError![]u8 {
            return allocator.dupe(u8, key);
        }

        fn equal(left: *const []u8, right: *const []u8) bool {
            return std.mem.eql(u8, left.*, right.*);
        }

        fn convertValue(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) conversion.ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.values += 1;
            if (state.values == 2) return error.Exception;
            return 11;
        }

        fn destroyKey(userdata: *const runtime.Adapter, key: *[]u8, allocator: std.mem.Allocator) void {
            (@as(*State, @ptrCast(@alignCast(userdata.userdata)))).destroyed_keys += 1;
            allocator.free(key.*);
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const record_adapter = conversion.RecordAdapter{ .adapter = &adapter, .enumerate = Mock.enumerate };
    const input = runtime.Value{ .handle = @ptrCast(&state.marker) };

    try std.testing.expectError(
        error.Exception,
        conversion.recordValueWithDestroy(
            []u8,
            i32,
            std.testing.allocator,
            &record_adapter,
            input,
            Mock.convertKey,
            Mock.equal,
            Mock.convertValue,
            4,
            Mock.destroyKey,
            null,
        ),
    );
    try std.testing.expectEqual(@as(usize, 2), state.destroyed_keys);
    try std.testing.expectEqual(@as(usize, 1), state.snapshot_releases);
}

test "P1-TYPE--004 mapValue dispatches enum and callback function mappings" {
    const State = struct { marker: u8 = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .function;
        }

        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }

        fn string(_: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            return allocator.dupe(u16, &.{ 'o', 'k' });
        }

        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }

        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }

        fn isCallable(_: *anyopaque, _: runtime.Value) runtime.Error!bool {
            return true;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.isCallable,
    };
    const input = runtime.Value{ .handle = @ptrCast(&state.marker) };
    const allowed = [_][]const u16{ &.{ 'n', 'o' }, &.{ 'o', 'k' } };
    var enumeration = try conversion.mapValue(&adapter, input, std.testing.allocator, .{ .enumeration = &allowed }, &.{});
    defer enumeration.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(@as(usize, 1), enumeration.enumeration);

    var callback = try conversion.mapValue(&adapter, input, std.testing.allocator, .callback_function, &.{});
    defer callback.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(input.handle, callback.value.handle);
}

test "P1-CODEG-001 generated contracts are byte-identical for pinned input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const document = try parser.parseDocument(arena.allocator(), "interface Stable { long value(DOMString name); }; dictionary Options { long count; };");
    const module = try ir.lower(arena.allocator(), document);
    const first = try codegen.generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(first);
    const second = try codegen.generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
}

test "P1-CODEG-003 emits executable maplike shapes explicitly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const document = try parser.parseDocument(arena.allocator(), "interface MapSurface { maplike<DOMString, long>; };");
    const module = try ir.lower(arena.allocator(), document);
    const generated = try binding_codegen.generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "maplike_get") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".allows_undefined = true") != null);
}
