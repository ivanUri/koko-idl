//! Runtime-neutral adapter contracts used by generated bindings.
//! No JavaScript engine types or ownership rules are embedded here.
const std = @import("std");

pub const Error = error{ TypeError, Exception, OutOfMemory, Unsupported, RequiredMemberMissing };
pub const ValueKind = enum { undefined, null, boolean, number, bigint, string, object, function, symbol };
pub const Value = struct { handle: *anyopaque };
pub const PropertyKey = []const u8;
pub const Lifetime = enum { borrowed, owned, shared, engine_managed, context_bound };
pub const IteratorStep = struct { value: Value, done: bool };
pub const IteratorCloseResult = enum { closed, no_return };
pub const IteratorCompletion = enum { normal, abrupt };
pub const ExceptionObservation = struct { code: Error, value: ?Value };

pub const Adapter = struct {
    userdata: *anyopaque,
    typeOf: *const fn (userdata: *anyopaque, value: Value) Error!ValueKind,
    toNumber: *const fn (userdata: *anyopaque, value: Value) Error!f64,
    toStringUtf16: *const fn (userdata: *anyopaque, value: Value, allocator: std.mem.Allocator) Error![]u16,
    get: *const fn (userdata: *anyopaque, object: Value, key: PropertyKey) Error!Value,
    call: *const fn (userdata: *anyopaque, function: Value, this_value: Value, arguments: []const Value) Error!Value,
    toBoolean: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    getIterator: ?*const fn (userdata: *anyopaque, value: Value) Error!Value = null,
    iteratorNext: ?*const fn (userdata: *anyopaque, iterator: Value) Error!IteratorStep = null,
    iteratorClose: ?*const fn (userdata: *anyopaque, iterator: Value) Error!void = null,
    /// Preferred close hook. `no_return` models an iterator whose return
    /// method is absent; that is a successful IteratorClose, not an adapter
    /// failure. The legacy `iteratorClose` hook remains supported for hosts
    /// that already provide a close operation without this distinction.
    iteratorCloseResult: ?*const fn (userdata: *anyopaque, iterator: Value, completion: IteratorCompletion) Error!IteratorCloseResult = null,
    exceptionValue: ?*const fn (userdata: *anyopaque) ?Value = null,
};

/// A borrowed value remains valid only until the adapter operation returns.
/// Code that retains a value must use an engine-specific handle implementation.
pub const BorrowedValue = struct {
    value: Value,
    adapter: *const Adapter,
    lifetime: Lifetime = .borrowed,
};

/// Generated code can depend on this small contract without importing V8,
/// koko-core, Node.js, or a browser object model.
pub fn isObject(adapter: *const Adapter, value: Value) Error!bool {
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .object, .function => true,
        else => false,
    };
}

pub fn toNumber(adapter: *const Adapter, value: Value) Error!f64 {
    return adapter.toNumber(adapter.userdata, value);
}

pub fn toStringUtf16(adapter: *const Adapter, value: Value, allocator: std.mem.Allocator) Error![]u16 {
    return adapter.toStringUtf16(adapter.userdata, value, allocator);
}

pub fn toBoolean(adapter: *const Adapter, value: Value) Error!bool {
    const convert = adapter.toBoolean orelse return error.Unsupported;
    return convert(adapter.userdata, value);
}

pub fn getIterator(adapter: *const Adapter, value: Value) Error!Value {
    const get = adapter.getIterator orelse return error.Unsupported;
    return get(adapter.userdata, value);
}

pub fn iteratorNext(adapter: *const Adapter, iterator: Value) Error!IteratorStep {
    const next = adapter.iteratorNext orelse return error.Unsupported;
    return next(adapter.userdata, iterator);
}

pub fn iteratorClose(adapter: *const Adapter, iterator: Value) Error!void {
    _ = try iteratorCloseResult(adapter, iterator, .normal);
}

/// Close an iterator while preserving the distinction between a missing
/// `return` method and an unavailable adapter operation. This mirrors the
/// engine-neutral part of Web IDL's IteratorClose contract: a missing return
/// method is success, while an adapter that cannot perform close is explicit
/// `Unsupported`.
pub fn iteratorCloseResult(adapter: *const Adapter, iterator: Value, completion: IteratorCompletion) Error!IteratorCloseResult {
    if (adapter.iteratorCloseResult) |close| {
        return close(adapter.userdata, iterator, completion);
    }
    if (adapter.iteratorClose) |close| {
        try close(adapter.userdata, iterator);
        return .closed;
    }
    return error.Unsupported;
}

/// Run close for a completion and preserve the original abrupt error. A close
/// error replaces a normal completion, but does not replace an already
/// abrupt completion. Missing adapter support remains visible as
/// `Unsupported`, because it is not equivalent to a JavaScript iterator with
/// no `return` method.
pub fn iteratorClosePreserving(comptime T: type, adapter: *const Adapter, iterator: Value, completion: Error!T) Error!T {
    const value = completion catch |original| {
        _ = iteratorCloseResult(adapter, iterator, .abrupt) catch |close_error| {
            if (close_error == error.Unsupported) return error.Unsupported;
            return original;
        };
        return original;
    };
    _ = try iteratorCloseResult(adapter, iterator, .normal);
    return value;
}

/// Read the adapter's current exception identity without introducing an
/// engine-specific exception type into the compiler runtime.
pub fn exceptionValue(adapter: *const Adapter) ?Value {
    const observe = adapter.exceptionValue orelse return null;
    return observe(adapter.userdata);
}

/// Pair an adapter operation error with the exception identity exposed by the
/// host. The callback is sampled exactly once, after the operation has
/// failed, so callers can preserve identity without re-running the operation.
pub fn observeException(adapter: *const Adapter, code: Error) ExceptionObservation {
    return .{ .code = code, .value = exceptionValue(adapter) };
}

test "adapter contract keeps object inspection runtime-neutral" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
    };
    var state: u8 = 0;
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expect(try isObject(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectError(error.Unsupported, toBoolean(&adapter, .{ .handle = @ptrCast(&state) }));
    const borrowed: BorrowedValue = .{ .value = .{ .handle = @ptrCast(&state) }, .adapter = &adapter };
    try std.testing.expectEqual(Lifetime.borrowed, borrowed.lifetime);
}

test "iterator close reports missing return without treating it as adapter failure" {
    const State = struct {
        calls: usize = 0,
        completion: IteratorCompletion = .normal,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: Value, completion: IteratorCompletion) Error!IteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            state.completion = completion;
            return .no_return;
        }
    };

    var state = State{};
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .iteratorCloseResult = Mock.close,
    };
    const iterator = Value{ .handle = @ptrCast(&state) };

    try std.testing.expectEqual(IteratorCloseResult.no_return, try iteratorCloseResult(&adapter, iterator, .normal));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(IteratorCompletion.normal, state.completion);
    try iteratorClose(&adapter, iterator);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
}

test "iterator close preserves abrupt completion but reports normal close failures" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(_: *anyopaque, _: Value) Error!void {
            return error.Exception;
        }
    };

    var state: u8 = 0;
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .iteratorClose = Mock.close,
    };
    const iterator = Value{ .handle = @ptrCast(&state) };
    try std.testing.expectError(error.Exception, iteratorClosePreserving(u8, &adapter, iterator, @as(Error!u8, 7)));
    try std.testing.expectError(error.TypeError, iteratorClosePreserving(u8, &adapter, iterator, @as(Error!u8, error.TypeError)));

    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, iteratorClosePreserving(u8, &unsupported, iterator, @as(Error!u8, error.TypeError)));
}

test "exception observation preserves adapter identity and samples once" {
    const State = struct {
        calls: usize = 0,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Exception;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return state.exception;
        }
    };

    var marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&marker) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .exceptionValue = Mock.exception,
    };
    const observation = observeException(&adapter, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expect(observation.value != null);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.calls);

    const no_exception = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expect(observeException(&no_exception, error.Exception).value == null);
}
