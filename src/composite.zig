//! Engine-neutral collection and union conversion primitives.
//!
//! The adapter owns JavaScript observability (Get, iterator calls, exceptions,
//! and engine handles). This module owns native allocation, conversion order,
//! iterator closing on abrupt completion, and resource limits.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Error = runtime.Error || error{ ResourceLimit, NoUnionBranch };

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
