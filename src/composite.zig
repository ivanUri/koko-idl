//! Engine-neutral collection and union conversion primitives.
//!
//! The adapter owns JavaScript observability (Get, iterator calls, exceptions,
//! and engine handles). This module owns native allocation, conversion order,
//! iterator closing on abrupt completion, and resource limits.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Error = runtime.Error || error{ ResourceLimit, NoUnionBranch };

pub const DictionaryField = struct {
    name: runtime.PropertyKey,
    required: bool = false,
    default_value: ?runtime.Value = null,
    assign: *const fn (context: *anyopaque, value: runtime.Value) Error!void,
};

/// Convert an IDL dictionary while preserving WebIDL's observable rules:
/// null/undefined are empty dictionaries, primitive values are rejected, and
/// each declared member is read exactly once in declaration order. The field
/// callback performs the member-specific conversion and assignment, keeping
/// engine handles out of this module.
pub fn dictionary(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
) Error!void {
    const input_kind = try adapter.typeOf(adapter.userdata, input);
    const empty = input_kind == .undefined or input_kind == .null;
    if (!empty and input_kind != .object and input_kind != .function) return error.TypeError;

    for (fields) |field| {
        const raw: runtime.Value = if (empty) .{ .handle = input.handle } else try adapter.get(adapter.userdata, input, field.name);
        const raw_kind = try adapter.typeOf(adapter.userdata, raw);
        if (raw_kind == .undefined) {
            if (field.default_value) |default_value| {
                try field.assign(context, default_value);
            } else if (field.required) {
                return error.RequiredMemberMissing;
            }
            continue;
        }
        try field.assign(context, raw);
    }
}

pub fn sequence(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
) Error![]T {
    const iterator = try runtime.getIterator(adapter, input);
    var items: std.ArrayList(T) = .empty;
    var completed = false;
    errdefer {
        if (!completed) runtime.iteratorClose(adapter, iterator) catch {};
        items.deinit(allocator);
    }
    while (true) {
        const step = try runtime.iteratorNext(adapter, iterator);
        if (step.done) {
            completed = true;
            return items.toOwnedSlice(allocator);
        }
        if (items.items.len == max_items) return error.ResourceLimit;
        // Convert exactly once. If conversion throws, errdefer performs the
        // required IteratorClose while preserving the original error.
        try items.append(allocator, try convert(adapter, step.value, allocator));
    }
}

pub fn UnionBranch(comptime T: type) type {
    return struct {
        probe: *const fn (*const runtime.Adapter, runtime.Value) bool,
        convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    };
}

/// Branch probes must be non-observable type checks. Once a branch matches,
/// conversion runs once and no later candidate is attempted.
pub fn unionValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    branches: []const UnionBranch(T),
) Error!T {
    for (branches) |branch| {
        if (branch.probe(adapter, value)) return branch.convert(adapter, value, allocator);
    }
    return error.NoUnionBranch;
}

test "sequence conversion closes only on abrupt completion" {
    const State = struct { next: usize = 0, closed: bool = false };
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
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 3) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed = true;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return @intCast(state.next);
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
    const values = try sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 8);
    defer std.testing.allocator.free(values);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, values);
    try std.testing.expect(!state.closed);
}

test "dictionary conversion gets fields once in declaration order and applies defaults" {
    const Cell = struct { kind: runtime.ValueKind, tag: u8 = 0 };
    const State = struct {
        object: Cell = .{ .kind = .object },
        first: Cell = .{ .kind = .number, .tag = 7 },
        missing: Cell = .{ .kind = .undefined },
        default_value: Cell = .{ .kind = .number, .tag = 9 },
        gets: [3][]const u8 = undefined,
        get_count: usize = 0,
        assigned: [2]u8 = .{ 0, 0 },
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets[state.get_count] = key;
            state.get_count += 1;
            if (std.mem.eql(u8, key, "first")) return .{ .handle = @ptrCast(&state.first) };
            return .{ .handle = @ptrCast(&state.missing) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assignFirst(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[0] = cell.tag;
        }
        fn assignDefault(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[1] = cell.tag;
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
    const fields = [_]DictionaryField{
        .{ .name = "first", .assign = Mock.assignFirst },
        .{ .name = "second", .default_value = .{ .handle = @ptrCast(&state.default_value) }, .assign = Mock.assignDefault },
        .{ .name = "third", .assign = Mock.assignDefault },
    };
    try dictionary(&adapter, .{ .handle = @ptrCast(&state.object) }, @ptrCast(&state), &fields);
    try std.testing.expectEqual(@as(usize, 3), state.get_count);
    try std.testing.expectEqualStrings("first", state.gets[0]);
    try std.testing.expectEqualStrings("second", state.gets[1]);
    try std.testing.expectEqualStrings("third", state.gets[2]);
    try std.testing.expectEqual(@as(u8, 7), state.assigned[0]);
    try std.testing.expectEqual(@as(u8, 9), state.assigned[1]);
}

test "dictionary conversion rejects primitive input and missing required members" {
    const Cell = struct { kind: runtime.ValueKind };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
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
        fn assign(_: *anyopaque, _: runtime.Value) Error!void {
            return;
        }
    };
    var number = Cell{ .kind = .number };
    var object = Cell{ .kind = .object };
    var missing = Cell{ .kind = .undefined };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&object), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const field = [_]DictionaryField{.{ .name = "required", .required = true, .assign = Mock.assign }};
    try std.testing.expectError(error.TypeError, dictionary(&adapter, .{ .handle = @ptrCast(&number) }, @ptrCast(&object), &field));
    const missing_adapter = runtime.Adapter{ .userdata = @ptrCast(&missing), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    try std.testing.expectError(error.RequiredMemberMissing, dictionary(&missing_adapter, .{ .handle = @ptrCast(&missing) }, @ptrCast(&object), &field));
}
