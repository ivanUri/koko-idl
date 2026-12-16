//! Runtime-neutral adapter contracts used by generated bindings.
//! No JavaScript engine types or ownership rules are embedded here.
const std = @import("std");

pub const Error = error{ TypeError, Exception, OutOfMemory, Unsupported, RequiredMemberMissing };
pub const ValueKind = enum { undefined, null, boolean, number, bigint, string, object, function, symbol };
pub const Value = struct { handle: *anyopaque };
pub const PropertyKey = []const u8;
pub const Lifetime = enum { borrowed, owned, shared, engine_managed, context_bound };
pub const IteratorStep = struct { value: Value, done: bool };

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
    const close = adapter.iteratorClose orelse return error.Unsupported;
    return close(adapter.userdata, iterator);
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
