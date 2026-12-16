//! Runtime-neutral adapter contracts used by generated bindings.
//! No JavaScript engine types or ownership rules are embedded here.
const std = @import("std");

pub const Error = error{ TypeError, Exception, OutOfMemory, Unsupported, RequiredMemberMissing };
pub const ValueKind = enum { undefined, null, boolean, number, bigint, string, object, function, symbol };
pub const Value = struct { handle: *anyopaque };
pub const PropertyKey = []const u8;
pub const Lifetime = enum { borrowed, owned, shared, engine_managed, context_bound };
/// A property key keeps symbols opaque while allowing string keys to remain
/// runtime-neutral byte slices. The adapter supplies the host's canonical
/// representation for string property names.
pub const OwnPropertyKey = union(enum) {
    string: PropertyKey,
    symbol: Value,
};

pub const BufferSourceKind = enum { array_buffer, array_buffer_view };

/// A host-provided byte range for Web IDL `ArrayBuffer`/`ArrayBufferView`
/// conversion. `bytes` is the accessible range, not a copy owned by this
/// layer. A host must keep it valid for the declared lifetime and use `release`
/// to unpin or free host storage when the caller is finished.
pub const BufferSource = struct {
    kind: BufferSourceKind,
    bytes: []u8,
    byte_offset: usize = 0,
    byte_length: usize = 0,
    lifetime: Lifetime = .borrowed,
    detached: bool = false,
    shared: bool = false,
    release: ?*const fn (userdata: *anyopaque, source: *const BufferSource) void = null,
};

/// The ordered result of an adapter's [[OwnPropertyKeys]] operation. Unless a
/// release hook is supplied, the keys are borrowed and must be consumed before
/// another adapter operation can invalidate them. A release hook is called at
/// most once by `releaseOwnPropertyKeys` and is responsible for host-owned
/// storage or handles.
pub const OwnPropertyKeys = struct {
    keys: []const OwnPropertyKey,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, keys: []const OwnPropertyKey) void = null,
};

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
    /// The callback must preserve the host's [[OwnPropertyKeys]] order and
    /// return both String and Symbol keys without deduplicating or reordering
    /// them in this layer. Missing host capability is explicit Unsupported.
    ownPropertyKeys: ?*const fn (userdata: *anyopaque, object: Value) Error!OwnPropertyKeys = null,
    /// Return a byte range for an ArrayBuffer or ArrayBufferView. The callback
    /// must preserve detached/shared state and the lifetime needed to keep the
    /// range valid. Missing host capability is explicit Unsupported.
    bufferSource: ?*const fn (userdata: *anyopaque, value: Value) Error!BufferSource = null,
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

/// Enumerate own keys through the host's [[OwnPropertyKeys]] operation. The
/// adapter owns JavaScript observability; this helper only forwards the
/// ordered, opaque result and never attempts to emulate a JavaScript object.
pub fn ownPropertyKeys(adapter: *const Adapter, object: Value) Error!OwnPropertyKeys {
    const enumerate = adapter.ownPropertyKeys orelse return error.Unsupported;
    return enumerate(adapter.userdata, object);
}

/// Release an own-key result supplied with a host cleanup hook. Clearing the
/// result makes repeated cleanup harmless and prevents a defer path from
/// releasing the same engine-owned storage twice.
pub fn releaseOwnPropertyKeys(adapter: *const Adapter, keys: *OwnPropertyKeys) void {
    if (keys.release) |release| release(adapter.userdata, keys.keys);
    keys.* = .{ .keys = &.{} };
}

/// Check the bounded invariants of a host-provided byte range. Detached
/// sources intentionally remain representable, but cannot expose bytes. An
/// ArrayBuffer has no view offset; an ArrayBufferView may have one even when
/// its current byte length is zero.
pub fn validateBufferSource(source: BufferSource) Error!void {
    if (source.detached) {
        if (source.bytes.len != 0 or source.byte_length != 0) return error.TypeError;
        return;
    }
    if (source.bytes.len != source.byte_length) return error.TypeError;
    if (source.kind == .array_buffer and source.byte_offset != 0) return error.TypeError;
    if (source.byte_offset > std.math.maxInt(usize) - source.byte_length) return error.TypeError;
}

/// Convert through the host's bounded BufferSource capability without
/// guessing whether an opaque value is an ArrayBuffer or a view. A malformed
/// result is released before its error is returned; a valid result remains
/// owned by the caller until `releaseBufferSource` is called.
pub fn toBufferSource(adapter: *const Adapter, value: Value) Error!BufferSource {
    const convert = adapter.bufferSource orelse return error.Unsupported;
    var source = try convert(adapter.userdata, value);
    errdefer releaseBufferSource(adapter, &source);
    try validateBufferSource(source);
    return source;
}

/// Release a host-provided BufferSource at most once and clear the descriptor
/// so deferred cleanup cannot release the same backing store twice.
pub fn releaseBufferSource(adapter: *const Adapter, source: *BufferSource) void {
    const release = source.release;
    source.release = null;
    if (release) |cleanup| cleanup(adapter.userdata, source);
    source.* = .{
        .kind = .array_buffer,
        .bytes = &.{},
        .byte_offset = 0,
        .byte_length = 0,
        .lifetime = .borrowed,
        .detached = true,
        .shared = false,
        .release = null,
    };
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

test "own property keys preserve ordered strings and opaque symbols" {
    const State = struct {
        calls: usize = 0,
        keys: []const OwnPropertyKey,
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
        fn own(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return .{ .keys = state.keys };
        }
    };

    var symbol_marker: u8 = 0;
    const symbol = Value{ .handle = @ptrCast(&symbol_marker) };
    const ordered = [_]OwnPropertyKey{
        .{ .string = "2" },
        .{ .string = "name" },
        .{ .symbol = symbol },
    };
    var state = State{ .keys = &ordered };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.own,
    };

    const result = try ownPropertyKeys(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 3), result.keys.len);
    try std.testing.expectEqualStrings("2", result.keys[0].string);
    try std.testing.expectEqualStrings("name", result.keys[1].string);
    try std.testing.expectEqual(@intFromPtr(symbol.handle), @intFromPtr(result.keys[2].symbol.handle));
    try std.testing.expectEqual(Lifetime.borrowed, result.lifetime);
}

test "own property keys report unsupported capability and release once" {
    const State = struct {
        released: usize = 0,
        released_len: usize = 0,
        exception_calls: usize = 0,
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
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn own(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return error.Unsupported;
        }
        fn ownError(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return error.Exception;
        }
        fn ownOwned(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return .{
                .keys = &[_]OwnPropertyKey{.{ .string = "owned" }},
                .lifetime = .owned,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, keys: []const OwnPropertyKey) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.released += 1;
            state.released_len = keys.len;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var exception_marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&exception_marker) } };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, ownPropertyKeys(&base, .{ .handle = @ptrCast(&state) }));

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.ownError,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, ownPropertyKeys(&failing, .{ .handle = @ptrCast(&state) }));
    const observation = observeException(&failing, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);

    const owning = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.ownOwned,
    };
    var result = try ownPropertyKeys(&owning, .{ .handle = @ptrCast(&state) });
    releaseOwnPropertyKeys(&owning, &result);
    releaseOwnPropertyKeys(&owning, &result);
    try std.testing.expectEqual(@as(usize, 1), state.released);
    try std.testing.expectEqual(@as(usize, 1), state.released_len);
    try std.testing.expectEqual(@as(usize, 0), result.keys.len);
}

test "buffer source preserves view metadata, lifetime, sharing, and one-shot cleanup" {
    const State = struct {
        calls: usize = 0,
        releases: usize = 0,
        released_length: usize = 0,
        source: BufferSource,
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
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return state.source;
        }
        fn release(userdata: *anyopaque, source: *const BufferSource) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
            state.released_length = source.byte_length;
        }
    };

    var bytes = [_]u8{ 1, 2, 3, 4 };
    var state = State{ .source = .{
        .kind = .array_buffer_view,
        .bytes = &bytes,
        .byte_offset = 8,
        .byte_length = bytes.len,
        .lifetime = .shared,
        .shared = true,
        .release = Mock.release,
    } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
    };

    var result = try toBufferSource(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(BufferSourceKind.array_buffer_view, result.kind);
    try std.testing.expectEqualSlices(u8, &bytes, result.bytes);
    try std.testing.expectEqual(@as(usize, 8), result.byte_offset);
    try std.testing.expectEqual(@as(usize, 4), result.byte_length);
    try std.testing.expectEqual(Lifetime.shared, result.lifetime);
    try std.testing.expect(result.shared);
    try std.testing.expect(!result.detached);

    releaseBufferSource(&adapter, &result);
    releaseBufferSource(&adapter, &result);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 4), state.released_length);
    try std.testing.expect(result.detached);
    try std.testing.expectEqual(@as(usize, 0), result.bytes.len);
    try std.testing.expectEqual(@as(usize, 0), result.byte_length);
}

test "buffer source keeps detached state representable and cleans malformed results" {
    const State = struct {
        releases: usize = 0,
        source: BufferSource,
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
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.source;
        }
        fn release(userdata: *anyopaque, _: *const BufferSource) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
    };

    var bytes = [_]u8{ 9, 8 };
    var state = State{ .source = .{
        .kind = .array_buffer_view,
        .bytes = &bytes,
        .byte_length = bytes.len,
        .detached = true,
        .release = Mock.release,
    } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
    };

    try std.testing.expectError(error.TypeError, toBufferSource(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.source = .{
        .kind = .array_buffer_view,
        .bytes = &.{},
        .byte_offset = 12,
        .byte_length = 0,
        .lifetime = .engine_managed,
        .detached = true,
        .shared = true,
        .release = Mock.release,
    };
    var detached = try toBufferSource(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expect(detached.detached);
    try std.testing.expect(detached.shared);
    try std.testing.expectEqual(Lifetime.engine_managed, detached.lifetime);
    try std.testing.expectEqual(@as(usize, 12), detached.byte_offset);
    releaseBufferSource(&adapter, &detached);
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "buffer source reports unsupported capability and preserves exception identity" {
    const State = struct {
        calls: usize = 0,
        exception_calls: usize = 0,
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
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&marker) } };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, toBufferSource(&base, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 0), state.calls);

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, toBufferSource(&failing, .{ .handle = @ptrCast(&state) }));
    const observation = observeException(&failing, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);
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
