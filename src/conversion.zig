//! Runtime-neutral conversion of already-coerced ECMAScript numbers.
//! Reference: https://webidl.spec.whatwg.org/#es-integer-types
//! Modulo uses IEEE-754 decomposition rather than floating-point remainder.
const std = @import("std");
const runtime = @import("runtime.zig");
const strings = @import("strings.zig");
const composite = @import("composite.zig");
pub const BigInt = @import("bigint.zig").BigInt;

pub const Mode = enum { modulo, clamp, enforce_range };
pub const Error = runtime.Error;
pub const ConversionError = runtime.Error || error{
    ResourceLimit,
    NoUnionBranch,
    DuplicateRecordKey,
    InvalidRecordKeys,
    InvalidDictionaryOrder,
    InvalidDictionaryCleanup,
};

/// The integer targets covered by the Web IDL numeric conversion matrix.
/// The adapter exposes ECMAScript Numbers, so arbitrary-precision BigInt is
/// rejected explicitly. Modulo conversion uses the full target width, while
/// Clamp and EnforceRange use Web IDL's 2^53-1 safe-integer domain for 64-bit
/// targets because the host value is an ECMAScript Number.
pub const IntegerTarget = enum {
    byte,
    octet,
    short,
    unsigned_short,
    long,
    unsigned_long,
    long_long,
    unsigned_long_long,
};

pub const FloatingTarget = enum {
    float,
    unrestricted_float,
    double,
    unrestricted_double,
};

pub const NumericTarget = union(enum) {
    integer: struct { target: IntegerTarget, mode: Mode },
    floating: FloatingTarget,
    bigint,
};

/// A borrowed arbitrary-precision integer supplied by a host ToNumeric or
/// ToBigInt capability. Limbs are little-endian magnitude limbs; an empty
/// slice is the canonical zero. The conversion layer copies the limbs before
/// returning, so a host may release this view as soon as the callback returns.
pub const BigIntView = struct {
    negative: bool = false,
    limbs: []const u64 = &.{},
    release_context: ?*anyopaque = null,
    release: ?*const fn (context: *anyopaque, view: *const BigIntView) void = null,
};

/// An owned, engine-neutral arbitrary-precision integer. This is deliberately
/// a magnitude representation rather than f64: no precision is lost and no
/// engine handle is retained after conversion.
/// The result of ECMAScript ToNumeric. A Number remains a scalar f64; a
/// BigInt remains arbitrary precision and is never routed through ToNumber.
pub const NumericInput = union(enum) {
    number: f64,
    bigint: BigIntView,
};

/// Optional numeric capabilities layered on top of the backwards-compatible
/// runtime.Adapter. Hosts that only implement ToNumber leave both callbacks
/// null. ToNumeric is used for numeric IDL targets; ToBigInt is intentionally a
/// separate capability because Web IDL bigint conversion must not accept a
/// Number merely because ToNumeric is available.
pub const NumericCapabilities = struct {
    adapter: *const runtime.Adapter,
    toNumeric: ?*const fn (userdata: *anyopaque, value: runtime.Value) Error!NumericInput = null,
    toBigInt: ?*const fn (userdata: *anyopaque, value: runtime.Value) Error!BigIntView = null,
};

/// Host capability used by conversions whose WebIDL algorithm performs
/// ECMAScript ToObject.  The legacy runtime adapter intentionally does not
/// synthesize wrapper objects, so callers must opt into this operation when a
/// host can provide the required boxing semantics.
pub const ObjectCapabilities = struct {
    adapter: *const runtime.Adapter,
    toObject: ?*const fn (userdata: *anyopaque, value: runtime.Value) Error!runtime.Value = null,
};

/// Convert the general scalar WebIDL mappings without retaining an engine
/// handle. `any` is a borrowed pass-through; generated bindings that need a
/// longer lifetime must retain it through their host-specific ownership API.
pub fn anyValue(value: runtime.Value) runtime.Value {
    return value;
}

/// The WebIDL `undefined` mapping always produces the host's undefined
/// sentinel, regardless of the source value. The existing adapter has no
/// constructor for that sentinel, so it is an explicit host capability rather
/// than an unsafe attempt to reinterpret the input value.
pub const UndefinedCapabilities = struct {
    adapter: *const runtime.Adapter,
    undefined: ?*const fn (userdata: *anyopaque) Error!runtime.Value = null,
};

pub fn undefinedValue(capabilities: *const UndefinedCapabilities, value: runtime.Value) Error!runtime.Value {
    _ = value;
    const create = capabilities.undefined orelse return error.Unsupported;
    return create(capabilities.adapter.userdata);
}

/// Boolean conversion delegates to the host's ECMAScript ToBoolean operation.
/// This is deliberately not inferred from ValueKind: objects, including empty
/// objects, are truthy and only the host can apply proxy/engine semantics.
pub fn booleanValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!bool {
    return runtime.toBoolean(adapter, value);
}

/// Convert to the WebIDL `object` type when the value is already an object or
/// function. Primitive boxing is a separate capability because this package
/// cannot manufacture a host object or retain its lifetime on its own.
pub fn objectValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .object, .function => value,
        .null, .undefined => error.TypeError,
        else => error.Unsupported,
    };
}

/// Complete object conversion for hosts that expose ECMAScript ToObject.
/// Null/undefined still throw before the host callback, while a malformed
/// callback result is rejected instead of being accepted as an opaque scalar.
pub fn objectValueWithCapabilities(capabilities: *const ObjectCapabilities, value: runtime.Value) Error!runtime.Value {
    const kind = try capabilities.adapter.typeOf(capabilities.adapter.userdata, value);
    switch (kind) {
        .object, .function => return value,
        .null, .undefined => return error.TypeError,
        else => {},
    }
    const to_object = capabilities.toObject orelse return error.Unsupported;
    const boxed = try to_object(capabilities.adapter.userdata, value);
    if (!(try runtime.isObject(capabilities.adapter, boxed))) return error.TypeError;
    return boxed;
}

/// Symbol conversion is a type assertion. A string with the same spelling is
/// not interchangeable with a Symbol and must not be coerced here.
pub fn symbolValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    if (try adapter.typeOf(adapter.userdata, value) != .symbol) return error.TypeError;
    return value;
}

/// A host/IDL interface matcher is the only authority for cross-realm and
/// proxy-aware interface identity. The value is returned unchanged on a match
/// so generated bindings can retain it according to their own lifetime rules.
pub const InterfaceMatcher = *const fn (userdata: *anyopaque, value: runtime.Value) Error!bool;

pub fn interfaceValue(adapter: *const runtime.Adapter, value: runtime.Value, matches: InterfaceMatcher) Error!runtime.Value {
    if (!(try matches(adapter.userdata, value))) return error.TypeError;
    return value;
}

/// Callback function conversion requires host callability; checking only
/// ValueKind would incorrectly reject callable proxies and could incorrectly
/// accept non-callable objects. Callback *interfaces* use object conversion
/// instead: their members are invoked through the interface object and the
/// object itself is not required to be callable.
pub fn callbackFunctionValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    if (!(try runtime.isCallable(adapter, value))) return error.TypeError;
    return value;
}

/// A callback interface is an object-valued interface. A function is also an
/// object for this purpose, but an ordinary non-callable object must remain a
/// valid callback-interface value.
pub fn callbackInterfaceValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    if (!(try runtime.isObject(adapter, value))) return error.TypeError;
    return value;
}

/// Enumeration conversion performs ToString once and compares UTF-16 code
/// units exactly. The returned index is stable even when two allowed labels
/// have different lengths; no case folding or Unicode normalization is done.
pub fn enumerationValue(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    allowed: []const []const u16,
) Error!usize {
    const input = try runtime.toStringUtf16(adapter, value, allocator);
    defer allocator.free(input);
    for (allowed, 0..) |candidate, index| {
        if (std.mem.eql(u16, input, candidate)) return index;
    }
    return error.TypeError;
}

/// Dictionary conversion accepts null/undefined as the empty dictionary and
/// otherwise follows ToObject. This API returns the exact source/object value;
/// member lookup and defaulting remain the generated binding's responsibility.
pub fn dictionaryValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .null, .undefined, .object, .function => value,
        else => error.Unsupported,
    };
}

pub fn dictionaryValueWithCapabilities(capabilities: *const ObjectCapabilities, value: runtime.Value) Error!runtime.Value {
    const kind = try capabilities.adapter.typeOf(capabilities.adapter.userdata, value);
    return switch (kind) {
        .null, .undefined, .object, .function => value,
        else => objectValueWithCapabilities(capabilities, value),
    };
}

/// A runtime-neutral result for the complete scalar Number conversion matrix.
/// The value is owned by the caller as a plain Zig scalar; no engine handle is
/// retained. BigInt is deliberately not represented here because the adapter
/// has no ToBigInt/ToNumeric capability and a f64 cannot preserve its value.
pub const NumericValue = union(enum) {
    byte: i8,
    octet: u8,
    short: i16,
    unsigned_short: u16,
    long: i32,
    unsigned_long: u32,
    long_long: i64,
    unsigned_long_long: u64,
    float: f32,
    unrestricted_float: f32,
    double: f64,
    unrestricted_double: f64,
    bigint: BigInt,
};

/// A conversion-owned BufferSource result.  The byte range and detached/shared
/// state are supplied by the host; this wrapper makes the ownership boundary
/// explicit and guarantees that a successful conversion can be released once
/// without retaining an engine value in the conversion layer.
pub const BufferSourceValue = struct {
    adapter: *const runtime.Adapter,
    source: runtime.BufferSource,
    released: bool = false,

    pub fn deinit(self: *BufferSourceValue) void {
        if (self.released) return;
        self.released = true;
        runtime.releaseBufferSource(self.adapter, &self.source);
    }
};

/// A conversion-owned Promise result.  PromiseResolve/thenable adoption and
/// scheduling stay in the host capability; conversion only validates and
/// transfers the host-owned resolution to the caller.
pub const PromiseValue = struct {
    adapter: *const runtime.Adapter,
    resolution: runtime.PromiseResolution,
    released: bool = false,

    pub fn deinit(self: *PromiseValue) void {
        if (self.released) return;
        self.released = true;
        runtime.releasePromiseResolution(self.adapter, &self.resolution);
    }
};

/// BufferSource conversion policy is explicit because Web IDL's
/// `AllowSharedBufferSource` typedef changes only the shared-memory rule; it
/// does not make detached backing stores usable. The host still owns the
/// actual ArrayBuffer/ArrayBufferView classification and byte range.
pub const BufferSourcePolicy = struct {
    allow_shared: bool = false,
    allow_resizable: bool = false,
    /// Kept for source compatibility with early hosts. Detached backing
    /// stores are never valid WebIDL BufferSource inputs, so this flag is
    /// intentionally ignored by the conversion algorithm.
    allow_detached: bool = false,
};

/// A conversion-facing view of an extended attribute.  The parser/IR owns the
/// spelling; this small borrowed representation keeps conversion policy
/// independent from the AST and lets generated bindings pass attributes
/// through without reparsing literals.
pub const ExtendedAttribute = struct {
    name: []const u8,
    value: ?[]const u8 = null,
};

pub fn hasExtendedAttribute(attributes: []const ExtendedAttribute, name: []const u8) bool {
    for (attributes) |attribute| if (std.mem.eql(u8, attribute.name, name)) return true;
    return false;
}

pub fn extendedAttributeValue(attributes: []const ExtendedAttribute, name: []const u8) ?[]const u8 {
    for (attributes) |attribute| {
        if (std.mem.eql(u8, attribute.name, name)) return attribute.value;
    }
    return null;
}

/// Resolve attributes that alter conversion algorithms.  Semantic analysis
/// remains responsible for rejecting attributes on the wrong declaration;
/// this layer only applies attributes that are already valid for a value.
pub fn stringPolicyForAttributes(
    attributes: []const ExtendedAttribute,
    fallback: strings.DomStringPolicy,
) strings.DomStringPolicy {
    return if (hasExtendedAttribute(attributes, "LegacyNullToEmptyString"))
        .legacy_null_to_empty
    else
        fallback;
}

pub fn numericModeForAttributes(attributes: []const ExtendedAttribute, fallback: Mode) Mode {
    if (hasExtendedAttribute(attributes, "EnforceRange")) return .enforce_range;
    if (hasExtendedAttribute(attributes, "Clamp")) return .clamp;
    return fallback;
}

pub fn bufferSourcePolicyForAttributes(
    attributes: []const ExtendedAttribute,
    fallback: BufferSourcePolicy,
) BufferSourcePolicy {
    var policy = fallback;
    if (hasExtendedAttribute(attributes, "AllowShared") or hasExtendedAttribute(attributes, "AllowSharedBufferSource")) policy.allow_shared = true;
    if (hasExtendedAttribute(attributes, "AllowResizable") or hasExtendedAttribute(attributes, "AllowResizableBufferSource")) policy.allow_resizable = true;
    return policy;
}

/// A default argument is either a borrowed constant JavaScript value or a
/// factory that creates one in the current realm.  The conversion layer does
/// not retain either value; a factory result is consumed immediately by the
/// supplied converter, preserving exception identity and acquisition order.
pub const DefaultValue = union(enum) {
    value: runtime.Value,
    factory: struct {
        context: *anyopaque,
        create: *const fn (*const runtime.Adapter, *anyopaque) Error!runtime.Value,
    },
};

pub const ConversionPolicy = struct {
    nullable: bool = false,
    optional: bool = false,
    default_value: ?DefaultValue = null,
    extended_attributes: []const ExtendedAttribute = &.{},
    string_policy: strings.DomStringPolicy = .normal,
    buffer_source: BufferSourcePolicy = .{},
    max_items: usize = std.math.maxInt(usize),
};

/// An optional argument is distinct from a converted JavaScript `undefined`.
/// This distinction is required for defaulted arguments: only an omitted
/// argument selects the default, while an explicitly supplied `undefined`
/// still goes through the declared type's conversion algorithm.
pub fn Optional(comptime T: type) type {
    return union(enum) {
        omitted,
        value: T,
    };
}

/// The complete engine-neutral JavaScript type-mapping dispatch surface. The
/// target carries only semantic choices; host-sensitive operations use the
/// explicit capabilities passed to `mapValue`.
pub const TypeMappingTarget = union(enum) {
    any,
    undefined,
    boolean,
    numeric: NumericTarget,
    dom_string,
    usv_string,
    byte_string,
    object,
    symbol,
    interface: InterfaceMatcher,
    callback_interface,
    callback_function,
    dictionary,
    enumeration: []const []const u16,
    promise,
    buffer_source: BufferSourcePolicy,
};

pub const TypeMappingCapabilities = struct {
    numeric: ?*const NumericCapabilities = null,
    object: ?*const ObjectCapabilities = null,
    undefined: ?*const UndefinedCapabilities = null,
    /// Extended attributes such as LegacyNullToEmptyString affect the scalar
    /// string conversion, not the target type itself. Carry the policy at
    /// this capability boundary so generated mapping tables do not need a
    /// second ad-hoc string dispatch path.
    string_policy: strings.DomStringPolicy = .normal,
};

pub const TypeMappingValue = union(enum) {
    null: void,
    value: runtime.Value,
    boolean: bool,
    numeric: NumericValue,
    string: strings.StringValue,
    enumeration: usize,
    promise: PromiseValue,
    buffer_source: BufferSourceValue,

    pub fn deinit(self: *TypeMappingValue, allocator: std.mem.Allocator, adapter: *const runtime.Adapter) void {
        switch (self.*) {
            .string => |*string| strings.releaseStringValue(allocator, string),
            .numeric => |*numeric| releaseNumericValue(numeric),
            .promise => |*promise| promise.deinit(),
            .buffer_source => |*source| source.deinit(),
            else => {},
        }
        _ = adapter;
        self.* = .{ .value = undefined };
    }
};

pub fn bufferSourceValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    policy: BufferSourcePolicy,
) Error!BufferSourceValue {
    var source = try runtime.toBufferSource(adapter, value);
    errdefer runtime.releaseBufferSource(adapter, &source);
    if (source.shared and !policy.allow_shared) return error.TypeError;
    if (source.resizable and !policy.allow_resizable) return error.TypeError;
    _ = policy.allow_detached;
    if (source.detached) return error.TypeError;
    return .{ .adapter = adapter, .source = source };
}

pub fn bufferSourceValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!BufferSourceValue {
    return bufferSourceValueWithPolicy(adapter, value, .{});
}

pub fn promiseValue(adapter: *const runtime.Adapter, value: runtime.Value) Error!PromiseValue {
    return .{ .adapter = adapter, .resolution = try runtime.resolvePromise(adapter, value) };
}

/// An owned async-iterable request stream.  Async iterator methods return
/// promises, so conversion cannot synchronously inspect or convert their
/// results.  This wrapper owns only the iterator protocol boundary: every
/// requested promise is owned by its caller, while `close`/`deinit` guarantee
/// that the iterator is closed at most once and that an unobserved close
/// promise is released.
pub const AsyncSequence = struct {
    adapter: *const runtime.Adapter,
    iterator: runtime.Value,
    closed: bool = false,

    pub fn init(adapter: *const runtime.Adapter, input: runtime.Value) ConversionError!AsyncSequence {
        return .{ .adapter = adapter, .iterator = try runtime.getAsyncIterator(adapter, input) };
    }

    /// Request one async iterator result.  The returned PromiseResolution is
    /// transferred to the caller and must be released after observation.
    pub fn next(self: *AsyncSequence) ConversionError!runtime.PromiseResolution {
        if (self.closed) return error.TypeError;
        return runtime.asyncIteratorNext(self.adapter, self.iterator);
    }

    /// Close the iterator exactly once.  The returned close promise, when
    /// present, is transferred to the caller just like `next`'s result.
    pub fn close(self: *AsyncSequence, completion: runtime.IteratorCompletion) ConversionError!runtime.AsyncIteratorCloseResult {
        if (self.closed) return .{ .status = .no_return };
        self.closed = true;
        return runtime.asyncIteratorClose(self.adapter, self.iterator, completion);
    }

    /// Abruptly close an unclosed iterator and release any close promise.  A
    /// host close failure cannot be reported from a destructor, but the
    /// iterator is still marked closed so cleanup is never retried.
    pub fn deinit(self: *AsyncSequence) void {
        if (self.closed) return;
        self.closed = true;
        var result = runtime.asyncIteratorClose(self.adapter, self.iterator, .abrupt) catch return;
        runtime.releaseAsyncIteratorClose(self.adapter, &result);
    }
};

/// A small reverse-order cleanup ledger for conversion algorithms.  It is
/// intentionally independent of an engine handle: callers register native
/// ownership only after acquisition, and rollback clears the ledger before
/// invoking user cleanup so re-entrant cleanup cannot run an action twice.
pub const CleanupTransaction = struct {
    allocator: std.mem.Allocator,
    actions: std.ArrayList(Action) = .empty,

    pub const Action = struct {
        context: *anyopaque,
        cleanup: *const fn (context: *anyopaque) void,
    };

    pub fn init(allocator: std.mem.Allocator) CleanupTransaction {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *CleanupTransaction) void {
        self.rollback();
        self.actions.deinit(self.allocator);
    }

    pub fn deferCleanup(self: *CleanupTransaction, context: *anyopaque, cleanup: *const fn (*anyopaque) void) ConversionError!void {
        self.actions.append(self.allocator, .{ .context = context, .cleanup = cleanup }) catch |err| {
            // Registration is the ownership hand-off.  If the ledger cannot
            // grow, release the just-acquired resource immediately instead
            // of returning OutOfMemory with an untracked allocation alive.
            cleanup(context);
            return err;
        };
    }

    pub fn commit(self: *CleanupTransaction) void {
        self.actions.clearRetainingCapacity();
    }

    pub fn rollback(self: *CleanupTransaction) void {
        while (self.actions.items.len != 0) {
            const index = self.actions.items.len - 1;
            const action = self.actions.items[index];
            self.actions.shrinkRetainingCapacity(index);
            action.cleanup(action.context);
        }
    }
};

/// Nullable conversion is deliberately a wrapper around a caller-supplied
/// conversion algorithm.  `null` and `undefined` become the nullable null
/// value without invoking the inner converter; every other value is converted
/// exactly once and its error is returned unchanged.
pub fn Nullable(comptime T: type) type {
    return union(enum) {
        null,
        value: T,
    };
}

pub fn nullableValue(
    comptime T: type,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    allocator: std.mem.Allocator,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
) ConversionError!Nullable(T) {
    return switch (try adapter.typeOf(adapter.userdata, input)) {
        .null, .undefined => .null,
        else => .{ .value = try convert(adapter, input, allocator) },
    };
}

pub fn nullableValueWithPolicy(
    comptime T: type,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    allocator: std.mem.Allocator,
    policy: *const ConversionPolicy,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
) ConversionError!Nullable(T) {
    if (!policy.nullable) return .{ .value = try convert(adapter, input, allocator) };
    return nullableValue(T, adapter, input, allocator, convert);
}

pub fn optionalValue(
    comptime T: type,
    adapter: *const runtime.Adapter,
    input: ?runtime.Value,
    allocator: std.mem.Allocator,
    policy: *const ConversionPolicy,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
) ConversionError!Optional(T) {
    if (input) |provided| return .{ .value = try convert(adapter, provided, allocator) };
    if (policy.default_value) |default| {
        const raw = switch (default) {
            .value => |value| value,
            .factory => |factory| try factory.create(adapter, factory.context),
        };
        return .{ .value = try convert(adapter, raw, allocator) };
    }
    if (!policy.optional) return error.TypeError;
    return .omitted;
}

pub fn defaultValue(
    comptime T: type,
    adapter: *const runtime.Adapter,
    allocator: std.mem.Allocator,
    policy: *const ConversionPolicy,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
) ConversionError!T {
    const result = try optionalValue(T, adapter, null, allocator, policy, convert);
    return switch (result) {
        .value => |value| value,
        .omitted => error.TypeError,
    };
}

pub fn destroyOptional(
    comptime T: type,
    adapter: *const runtime.Adapter,
    value: *Optional(T),
    allocator: std.mem.Allocator,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
) void {
    const moved = value.*;
    value.* = .omitted;
    switch (moved) {
        .omitted => {},
        .value => |inner| {
            var owned = inner;
            if (destroy) |drop| drop(adapter, &owned, allocator);
        },
    }
}

pub fn destroyNullable(comptime T: type, adapter: *const runtime.Adapter, value: *Nullable(T), allocator: std.mem.Allocator, destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void) void {
    const moved = value.*;
    value.* = .null;
    switch (moved) {
        .null => {},
        .value => |inner| {
            var owned = inner;
            if (destroy) |drop| drop(adapter, &owned, allocator);
        },
    }
}

/// Union branch selection is kept explicit because WebIDL semantic analysis
/// has already established distinguishability.  A matching branch is selected
/// once; conversion errors are not treated as a reason to probe another branch
/// or retry an observable adapter operation.
pub fn UnionBranch(comptime T: type) type {
    return struct {
        matches: *const fn (*const runtime.Adapter, runtime.Value) ConversionError!bool,
        convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
        destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void = null,
    };
}

pub fn UnionResult(comptime T: type) type {
    return struct {
        branch: usize,
        value: T,
    };
}

pub fn unionValue(
    comptime T: type,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    allocator: std.mem.Allocator,
    branches: []const UnionBranch(T),
) ConversionError!UnionResult(T) {
    for (branches, 0..) |branch, index| {
        if (!(try branch.matches(adapter, input))) continue;
        return .{ .branch = index, .value = try branch.convert(adapter, input, allocator) };
    }
    return error.NoUnionBranch;
}

pub fn destroyUnionResult(comptime T: type, adapter: *const runtime.Adapter, branches: []const UnionBranch(T), result: *UnionResult(T), allocator: std.mem.Allocator) void {
    const branch = result.branch;
    var value = result.value;
    result.* = undefined;
    if (branch < branches.len) if (branches[branch].destroy) |drop| drop(adapter, &value, allocator);
}

/// Convert a synchronous iterable into owned native items.  The iterator is
/// closed on both normal and abrupt completion.  A conversion or allocation
/// failure keeps the original error while all already-owned items are dropped
/// in reverse order.
pub fn sequenceValueWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
) ConversionError![]T {
    const iterator = try runtime.getIterator(adapter, input);
    var items: std.ArrayList(T) = .empty;
    var close_needed = true;
    var ownership_transferred = false;
    errdefer {
        if (close_needed) _ = runtime.iteratorCloseResult(adapter, iterator, .abrupt) catch {};
        if (!ownership_transferred) {
            var index = items.items.len;
            while (index != 0) {
                index -= 1;
                if (destroy) |drop| drop(adapter, &items.items[index], allocator);
            }
            items.deinit(allocator);
        }
    }

    while (true) {
        const step = try runtime.iteratorNext(adapter, iterator);
        if (step.done) {
            // Normal completion is terminal. If the host's explicit close
            // operation reports an exception, do not re-enter it from the
            // errdefer path as an abrupt close; that would duplicate an
            // observable host operation and could release the iterator twice.
            close_needed = false;
            _ = try runtime.iteratorCloseResult(adapter, iterator, .normal);
            const result = try items.toOwnedSlice(allocator);
            ownership_transferred = true;
            return result;
        }
        if (items.items.len >= max_items) return error.ResourceLimit;
        var item = try convert(adapter, step.value, allocator);
        items.append(allocator, item) catch |err| {
            if (destroy) |drop| drop(adapter, &item, allocator);
            return err;
        };
    }
}

pub fn sequenceValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
    max_items: usize,
) ConversionError![]T {
    return sequenceValueWithDestroy(T, allocator, adapter, input, convert, max_items, null);
}

pub fn sequenceValueWithPolicy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!T,
    policy: *const ConversionPolicy,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
) ConversionError![]T {
    return sequenceValueWithDestroy(T, allocator, adapter, input, convert, policy.max_items, destroy);
}

/// The record-specific adapter contract supplies an ordered snapshot of own
/// enumerable string keys.  Keeping this callback local avoids pretending that
/// a generic [[OwnPropertyKeys]] result contains enumerability information.
pub const RecordKeySnapshot = struct {
    keys: []const runtime.PropertyKey,
    context: *anyopaque,
    release: *const fn (*anyopaque, std.mem.Allocator) ConversionError!void,
};

pub const RecordAdapter = struct {
    adapter: *const runtime.Adapter,
    enumerate: *const fn (*anyopaque, runtime.Value, std.mem.Allocator, usize) ConversionError!RecordKeySnapshot,
};

pub fn RecordEntry(comptime K: type, comptime V: type) type {
    return struct { key: K, value: V };
}

fn destroyRecordEntry(comptime K: type, comptime V: type, adapter: *const runtime.Adapter, entry: *RecordEntry(K, V), allocator: std.mem.Allocator, destroy_key: ?*const fn (*const runtime.Adapter, *K, std.mem.Allocator) void, destroy_value: ?*const fn (*const runtime.Adapter, *V, std.mem.Allocator) void) void {
    if (destroy_value) |drop| drop(adapter, &entry.value, allocator);
    if (destroy_key) |drop| drop(adapter, &entry.key, allocator);
}

pub fn recordValueWithDestroy(
    comptime K: type,
    comptime V: type,
    allocator: std.mem.Allocator,
    record_adapter: *const RecordAdapter,
    input: runtime.Value,
    key_convert: *const fn (*const runtime.Adapter, runtime.PropertyKey, std.mem.Allocator) ConversionError!K,
    key_equal: *const fn (*const K, *const K) bool,
    value_convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!V,
    max_entries: usize,
    destroy_key: ?*const fn (*const runtime.Adapter, *K, std.mem.Allocator) void,
    destroy_value: ?*const fn (*const runtime.Adapter, *V, std.mem.Allocator) void,
) ConversionError![]RecordEntry(K, V) {
    const adapter = record_adapter.adapter;
    const kind = try adapter.typeOf(adapter.userdata, input);
    if (kind != .object and kind != .function) return error.TypeError;
    var snapshot = try record_adapter.enumerate(record_adapter.adapter.userdata, input, allocator, max_entries);
    var snapshot_released = false;
    var entries: std.ArrayList(RecordEntry(K, V)) = .empty;
    var transferred = false;
    errdefer {
        if (!transferred) {
            var index = entries.items.len;
            while (index != 0) {
                index -= 1;
                destroyRecordEntry(K, V, adapter, &entries.items[index], allocator, destroy_key, destroy_value);
            }
            entries.deinit(allocator);
        }
        if (!snapshot_released) {
            snapshot_released = true;
            _ = snapshot.release(snapshot.context, allocator) catch {};
        }
    }
    if (snapshot.keys.len > max_entries) return error.ResourceLimit;

    for (snapshot.keys, 0..) |property_key, index| {
        for (snapshot.keys[0..index]) |previous| if (std.mem.eql(u8, previous, property_key)) return error.DuplicateRecordKey;
        var key = try key_convert(adapter, property_key, allocator);
        const value = blk: {
            // A generic property result may pin an engine handle or a proxy
            // temporary. Keep it alive through value conversion and release it
            // before the next observable record operation. The legacy `get`
            // path remains valid for hosts without the richer capability.
            if (adapter.getProperty) |get_property| {
                var property = get_property(adapter.userdata, input, .{ .string = property_key }) catch |err| {
                    if (destroy_key) |drop| drop(adapter, &key, allocator);
                    return err;
                };
                defer runtime.releasePropertyResult(adapter, &property);
                break :blk value_convert(adapter, property.value, allocator) catch |err| {
                    if (destroy_key) |drop| drop(adapter, &key, allocator);
                    return err;
                };
            }
            const raw = adapter.get(adapter.userdata, input, property_key) catch |err| {
                if (destroy_key) |drop| drop(adapter, &key, allocator);
                return err;
            };
            break :blk value_convert(adapter, raw, allocator) catch |err| {
                if (destroy_key) |drop| drop(adapter, &key, allocator);
                return err;
            };
        };
        var entry = RecordEntry(K, V){ .key = key, .value = value };
        var existing: ?usize = null;
        for (entries.items, 0..) |*previous, previous_index| if (key_equal(&previous.key, &entry.key)) {
            existing = previous_index;
            break;
        };
        if (existing) |existing_index| {
            destroyRecordEntry(K, V, adapter, &entries.items[existing_index], allocator, destroy_key, destroy_value);
            entries.items[existing_index] = entry;
        } else {
            entries.append(allocator, entry) catch |err| {
                destroyRecordEntry(K, V, adapter, &entry, allocator, destroy_key, destroy_value);
                return err;
            };
        }
    }
    snapshot_released = true;
    try snapshot.release(snapshot.context, allocator);
    const result = try entries.toOwnedSlice(allocator);
    transferred = true;
    return result;
}

pub fn recordValue(
    comptime K: type,
    comptime V: type,
    allocator: std.mem.Allocator,
    record_adapter: *const RecordAdapter,
    input: runtime.Value,
    key_convert: *const fn (*const runtime.Adapter, runtime.PropertyKey, std.mem.Allocator) ConversionError!K,
    key_equal: *const fn (*const K, *const K) bool,
    value_convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!V,
    max_entries: usize,
) ConversionError![]RecordEntry(K, V) {
    return recordValueWithDestroy(K, V, allocator, record_adapter, input, key_convert, key_equal, value_convert, max_entries, null, null);
}

pub fn recordValueWithPolicy(
    comptime K: type,
    comptime V: type,
    allocator: std.mem.Allocator,
    record_adapter: *const RecordAdapter,
    input: runtime.Value,
    key_convert: *const fn (*const runtime.Adapter, runtime.PropertyKey, std.mem.Allocator) ConversionError!K,
    key_equal: *const fn (*const K, *const K) bool,
    value_convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) ConversionError!V,
    policy: *const ConversionPolicy,
    destroy_key: ?*const fn (*const runtime.Adapter, *K, std.mem.Allocator) void,
    destroy_value: ?*const fn (*const runtime.Adapter, *V, std.mem.Allocator) void,
) ConversionError![]RecordEntry(K, V) {
    return recordValueWithDestroy(
        K,
        V,
        allocator,
        record_adapter,
        input,
        key_convert,
        key_equal,
        value_convert,
        policy.max_items,
        destroy_key,
        destroy_value,
    );
}

fn releaseBigIntView(view: *const BigIntView) void {
    if (view.release) |release| {
        if (view.release_context) |context| release(context, view);
    }
}

fn copyBigInt(allocator: std.mem.Allocator, view: BigIntView) Error!BigInt {
    defer releaseBigIntView(&view);
    // Hosts may expose a non-minimal little-endian magnitude. Normalize
    // redundant most-significant zero limbs instead of rejecting an otherwise
    // valid ToBigInt result. This also canonicalizes negative zero below.
    var limb_count = view.limbs.len;
    while (limb_count != 0 and view.limbs[limb_count - 1] == 0) limb_count -= 1;
    const limbs = try allocator.dupe(u64, view.limbs[0..limb_count]);
    return .{
        .negative = view.negative and limbs.len != 0,
        .limbs = limbs,
        .allocator = allocator,
    };
}

/// Release an owned NumericValue. Calling this twice is safe for BigInt
/// results, which makes defer-based cleanup robust across union dispatch.
pub fn releaseNumericValue(value: *NumericValue) void {
    switch (value.*) {
        .bigint => |*bigint| bigint.deinit(),
        else => {},
    }
}

/// The current adapter exposes `ToNumber` but no `ToBigInt`/`ToNumeric`
/// capability.  Refuse BigInt before asking the host for a Number so a host
/// cannot accidentally narrow an arbitrary-precision value through f64.
fn rejectUnsupportedNumericKind(adapter: *const runtime.Adapter, value: runtime.Value) Error!void {
    if (try adapter.typeOf(adapter.userdata, value) == .bigint) return error.Unsupported;
}

/// Applies ECMAScript ToNumber through the runtime-neutral adapter, then runs
/// the pinned WebIDL integer conversion algorithm.
pub fn integerValue(comptime T: type, adapter: *const runtime.Adapter, value: runtime.Value, mode: Mode) Error!T {
    try rejectUnsupportedNumericKind(adapter, value);
    return integer(T, try runtime.toNumber(adapter, value), mode);
}

pub fn integer(comptime T: type, x: f64, mode: Mode) Error!T {
    const info = @typeInfo(T).int;
    const U = switch (info.bits) {
        8 => u8,
        16 => u16,
        32 => u32,
        64 => u64,
        else => @compileError("unsupported IDL integer"),
    };
    if (info.bits != 8 and info.bits != 16 and info.bits != 32 and info.bits != 64) @compileError("unsupported IDL integer");
    if (mode == .modulo) {
        const raw: u64 = @bitCast(x);
        const exponent: i32 = @as(i32, @intCast((raw >> 52) & 2047)) - 1023;
        if (exponent < 0 or exponent == 1024) return 0;
        const significand = (raw & 0x000fffffffffffff) | 0x0010000000000000;
        const shift = exponent - 52;
        const magnitude: u64 = if (shift >= info.bits) 0 else if (shift >= 0)
            significand << @as(u6, @intCast(shift))
        else
            significand >> @as(u6, @intCast(-shift));
        const low: U = @intCast(magnitude & @as(u64, std.math.maxInt(U)));
        return @bitCast(if (raw >> 63 != 0) @as(U, 0) -% low else low);
    }
    // Web IDL deliberately narrows the bounded Number domain for 64-bit IDL
    // integers.  A JavaScript Number cannot distinguish adjacent integers
    // above 2^53-1, so Clamp and EnforceRange use the safe-integer bounds even
    // though modulo conversion still uses the complete 64-bit width below.
    const is_signed = info.signedness == .signed;
    const is_wide = info.bits == 64;
    const safe_integer: f64 = 9007199254740991.0; // 2^53 - 1
    const hi: f64 = if (is_wide) safe_integer else @floatFromInt(std.math.maxInt(T));
    const lo: f64 = if (is_wide) (if (is_signed) -safe_integer else 0) else if (is_signed) @floatFromInt(std.math.minInt(T)) else 0;
    if (mode == .enforce_range) {
        if (!std.math.isFinite(x)) return error.TypeError;
        const integral = @trunc(x);
        if (integral < lo or integral > hi) return error.TypeError;
        return @intFromFloat(integral);
    }
    if (std.math.isNan(x)) return 0;
    const bounded = @max(lo, @min(hi, x));
    const base = @floor(bounded);
    const delta = bounded - base;
    const integral = @trunc(base);
    const is_odd = @floor(integral / 2.0) * 2.0 != integral;
    const rounded = if (delta > 0.5 or (delta == 0.5 and is_odd)) base + 1 else base;
    return @intFromFloat(rounded);
}

fn normalizeFloating(comptime T: type, source: f64, converted: T) T {
    if (std.math.isNan(converted)) return switch (T) {
        f32 => @bitCast(@as(u32, 0x7fc00000)),
        f64 => @bitCast(@as(u64, 0x7ff8000000000000)),
        else => unreachable,
    };

    // A narrowing cast normally preserves this sign, but spelling out the
    // Web IDL rule keeps it stable across hosts and makes subnormal underflow
    // to -0 part of the conversion contract rather than an implementation
    // accident.
    const source_is_negative = (@as(u64, @bitCast(source)) >> 63) != 0;
    if (converted == 0 and source_is_negative) return switch (T) {
        f32 => @bitCast(@as(u32, 0x80000000)),
        f64 => @bitCast(@as(u64, 0x8000000000000000)),
        else => unreachable,
    };
    return converted;
}

pub fn floating(comptime T: type, x: f64, restricted: bool) Error!T {
    if (T != f32 and T != f64) @compileError("unsupported IDL float");
    const converted: T = @floatCast(x);
    if (restricted and !std.math.isFinite(converted)) return error.TypeError;
    return normalizeFloating(T, x, converted);
}

/// Applies ECMAScript ToNumber through the adapter before converting to a
/// restricted or unrestricted WebIDL floating-point value.
pub fn floatingValue(comptime T: type, adapter: *const runtime.Adapter, value: runtime.Value, restricted: bool) Error!T {
    try rejectUnsupportedNumericKind(adapter, value);
    return floating(T, try runtime.toNumber(adapter, value), restricted);
}

/// Convert one adapter value through the complete scalar Number matrix.
/// `ToNumber` is sampled exactly once, then the selected Web IDL algorithm is
/// applied without consulting or retaining any engine-specific state.
pub fn numericValue(adapter: *const runtime.Adapter, value: runtime.Value, target: NumericTarget) Error!NumericValue {
    if (target == .bigint) return error.Unsupported;
    try rejectUnsupportedNumericKind(adapter, value);
    const x = try runtime.toNumber(adapter, value);
    return numberValue(x, target);
}

fn numberValue(x: f64, target: NumericTarget) Error!NumericValue {
    return switch (target) {
        .integer => |config| switch (config.target) {
            .byte => .{ .byte = try integer(i8, x, config.mode) },
            .octet => .{ .octet = try integer(u8, x, config.mode) },
            .short => .{ .short = try integer(i16, x, config.mode) },
            .unsigned_short => .{ .unsigned_short = try integer(u16, x, config.mode) },
            .long => .{ .long = try integer(i32, x, config.mode) },
            .unsigned_long => .{ .unsigned_long = try integer(u32, x, config.mode) },
            .long_long => .{ .long_long = try integer(i64, x, config.mode) },
            .unsigned_long_long => .{ .unsigned_long_long = try integer(u64, x, config.mode) },
        },
        .floating => |kind| switch (kind) {
            .float => .{ .float = try floating(f32, x, true) },
            .unrestricted_float => .{ .unrestricted_float = try floating(f32, x, false) },
            .double => .{ .double = try floating(f64, x, true) },
            .unrestricted_double => .{ .unrestricted_double = try floating(f64, x, false) },
        },
        .bigint => unreachable,
    };
}

/// Host capability for the IDL-to-JavaScript numeric algorithms.  Number
/// values are passed as ECMAScript Numbers; an IDL bigint is passed as a
/// borrowed magnitude view so the host can construct its engine BigInt without
/// this layer retaining an engine handle or transferring ownership of the
/// native limbs.
pub const NumericToJsCapabilities = struct {
    userdata: *anyopaque,
    createNumber: *const fn (userdata: *anyopaque, value: f64) Error!runtime.Value,
    createBigInt: ?*const fn (userdata: *anyopaque, value: BigIntView) Error!runtime.Value = null,
};

fn numericNumber(value: NumericValue) f64 {
    return switch (value) {
        .byte => |item| @floatFromInt(item),
        .octet => |item| @floatFromInt(item),
        .short => |item| @floatFromInt(item),
        .unsigned_short => |item| @floatFromInt(item),
        .long => |item| @floatFromInt(item),
        .unsigned_long => |item| @floatFromInt(item),
        .long_long => |item| @floatFromInt(item),
        .unsigned_long_long => |item| @floatFromInt(item),
        .float => |item| @floatCast(item),
        .unrestricted_float => |item| @floatCast(item),
        .double => |item| item,
        .unrestricted_double => |item| item,
        .bigint => unreachable,
    };
}

/// Apply the Web IDL numeric-to-JavaScript mapping.  Numeric IDL values use
/// the host Number constructor, while bigint remains arbitrary precision and
/// uses the separate BigInt constructor.  A host exception is returned
/// unchanged; no fallback through Number is permitted for bigint.
pub fn numericToJs(
    capabilities: *const NumericToJsCapabilities,
    value: *const NumericValue,
) Error!runtime.Value {
    return switch (value.*) {
        .bigint => |bigint| blk: {
            const create = capabilities.createBigInt orelse return error.Unsupported;
            break :blk create(capabilities.userdata, .{
                .negative = bigint.negative,
                .limbs = bigint.limbs,
            });
        },
        else => capabilities.createNumber(capabilities.userdata, numericNumber(value.*)),
    };
}

fn toNumericInput(capabilities: *const NumericCapabilities, value: runtime.Value) Error!NumericInput {
    if (capabilities.toNumeric) |to_numeric| return to_numeric(capabilities.adapter.userdata, value);
    try rejectUnsupportedNumericKind(capabilities.adapter, value);
    return .{ .number = try runtime.toNumber(capabilities.adapter, value) };
}

/// Convert through a host ToNumeric/ToBigInt extension without changing the
/// legacy Adapter contract. For scalar targets, a BigInt result is preserved
/// as an owned BigInt exactly as required by Web IDL's numeric-or-bigint
/// conversion algorithm. A direct bigint target uses ToBigInt only.
pub fn numericValueWithCapabilities(
    capabilities: *const NumericCapabilities,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    target: NumericTarget,
) Error!NumericValue {
    if (target == .bigint) {
        const to_bigint = capabilities.toBigInt orelse return error.Unsupported;
        return .{ .bigint = try copyBigInt(allocator, try to_bigint(capabilities.adapter.userdata, value)) };
    }

    return switch (try toNumericInput(capabilities, value)) {
        .number => |x| numberValue(x, target),
        .bigint => |view| {
            // WebIDL number conversions use ToNumber and must not narrow a
            // BigInt through f64.  ToBigInt is reserved for the explicit
            // bigint target above; still release the borrowed ToNumeric view
            // before reporting the type error.
            defer releaseBigIntView(&view);
            return error.TypeError;
        },
    };
}

/// Dispatch one Web IDL JavaScript type mapping without falling back to
/// ValueKind guesses. Every operation is routed through the same scalar,
/// string, object, collection, Promise, and BufferSource primitives exposed by
/// this module, so generated bindings get one consistent cleanup boundary.
pub fn mapValue(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    target: TypeMappingTarget,
    capabilities: *const TypeMappingCapabilities,
) Error!TypeMappingValue {
    return switch (target) {
        .any => .{ .value = anyValue(value) },
        .undefined => .{ .value = try undefinedValue(capabilities.undefined orelse return error.Unsupported, value) },
        .boolean => .{ .boolean = try booleanValue(adapter, value) },
        .numeric => |numeric| .{ .numeric = if (capabilities.numeric) |numeric_capabilities|
            try numericValueWithCapabilities(numeric_capabilities, value, allocator, numeric)
        else
            try numericValue(adapter, value, numeric) },
        .dom_string => .{ .string = try strings.stringValueWithPolicy(adapter, value, allocator, .dom_string, capabilities.string_policy) },
        .usv_string => .{ .string = try strings.stringValueWithPolicy(adapter, value, allocator, .usv_string, capabilities.string_policy) },
        .byte_string => .{ .string = try strings.stringValueWithPolicy(adapter, value, allocator, .byte_string, capabilities.string_policy) },
        .object => .{ .value = if (capabilities.object) |object_capabilities|
            try objectValueWithCapabilities(object_capabilities, value)
        else
            try objectValue(adapter, value) },
        .symbol => .{ .value = try symbolValue(adapter, value) },
        .interface => |matches| .{ .value = try interfaceValue(adapter, value, matches) },
        .callback_interface => .{ .value = try callbackInterfaceValue(adapter, value) },
        .callback_function => .{ .value = try callbackFunctionValue(adapter, value) },
        .dictionary => .{ .value = if (capabilities.object) |object_capabilities|
            try dictionaryValueWithCapabilities(object_capabilities, value)
        else
            try dictionaryValue(adapter, value) },
        .enumeration => |allowed| .{ .enumeration = try enumerationValue(adapter, value, allocator, allowed) },
        .promise => .{ .promise = try promiseValue(adapter, value) },
        .buffer_source => |policy| .{ .buffer_source = try bufferSourceValueWithPolicy(adapter, value, policy) },
    };
}

/// Apply declaration-level conversion policy before dispatching the common
/// mapping table.  This is the single policy gate for nested/generated
/// bindings: attributes never trigger a second conversion or a fallback path.
pub fn mapValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    target: TypeMappingTarget,
    capabilities: *const TypeMappingCapabilities,
    policy: *const ConversionPolicy,
) Error!TypeMappingValue {
    if (policy.nullable) switch (try adapter.typeOf(adapter.userdata, value)) {
        .null, .undefined => return .{ .null = {} },
        else => {},
    };

    var effective_capabilities = capabilities.*;
    effective_capabilities.string_policy = stringPolicyForAttributes(
        policy.extended_attributes,
        if (policy.string_policy == .normal) capabilities.string_policy else policy.string_policy,
    );

    var effective_target = target;
    switch (effective_target) {
        .numeric => |*numeric| switch (numeric.*) {
            .integer => |*integer_target| integer_target.mode = numericModeForAttributes(policy.extended_attributes, integer_target.mode),
            else => {},
        },
        .buffer_source => |*buffer_policy| {
            buffer_policy.allow_shared = buffer_policy.allow_shared or policy.buffer_source.allow_shared;
            buffer_policy.allow_resizable = buffer_policy.allow_resizable or policy.buffer_source.allow_resizable;
            buffer_policy.allow_detached = buffer_policy.allow_detached or policy.buffer_source.allow_detached;
            buffer_policy.* = bufferSourcePolicyForAttributes(policy.extended_attributes, buffer_policy.*);
        },
        else => {},
    }
    return mapValue(adapter, value, allocator, effective_target, &effective_capabilities);
}

/// Optional mapping keeps omission separate from an explicit JavaScript value
/// and applies defaults before entering the type mapping table.  A default
/// factory result is consumed exactly once and is never retained by this
/// layer after `mapValueWithPolicy` returns.
pub fn mapOptionalValue(
    adapter: *const runtime.Adapter,
    input: ?runtime.Value,
    allocator: std.mem.Allocator,
    target: TypeMappingTarget,
    capabilities: *const TypeMappingCapabilities,
    policy: *const ConversionPolicy,
) Error!Optional(TypeMappingValue) {
    const provided = input orelse {
        if (policy.default_value) |default| {
            const raw = switch (default) {
                .value => |value| value,
                .factory => |factory| try factory.create(adapter, factory.context),
            };
            return .{ .value = try mapValueWithPolicy(adapter, raw, allocator, target, capabilities, policy) };
        }
        if (!policy.optional) return error.TypeError;
        return .omitted;
    };
    return .{ .value = try mapValueWithPolicy(adapter, provided, allocator, target, capabilities, policy) };
}

pub fn deinitOptionalMapping(
    value: *Optional(TypeMappingValue),
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
) void {
    const moved = value.*;
    value.* = .omitted;
    switch (moved) {
        .omitted => {},
        .value => |item| {
            var owned = item;
            owned.deinit(allocator, adapter);
        },
    }
}

/// Re-export the dictionary contract from the composite engine so generated
/// conversion plans can keep dictionary inheritance, required members,
/// defaults, and transactional destruction on the same path as sequences and
/// records.  The implementation remains in `composite.zig`; no duplicate
/// member traversal is introduced here.
pub const DictionaryField = composite.DictionaryField;
pub const DictionaryTransaction = composite.DictionaryTransaction;
pub const DictionaryObjectAdapter = composite.DictionaryObjectAdapter;
pub const dictionaryWithTransaction = composite.dictionaryWithTransaction;
pub const dictionaryWithTransactionAndObjectConversion = composite.dictionaryWithTransactionAndObjectConversion;

/// The async composite implementation owns iterator closing and partial-item
/// cleanup.  This alias exposes it from the conversion surface for recursive
/// element converters without creating a second async algorithm.
pub const AsyncIterableAdapter = composite.AsyncIterableAdapter;
pub const asyncSequenceFromIterable = composite.asyncSequenceWithDestroy;

/// Read an IDL attribute through the host's [[Get]]/security boundary and
/// convert its returned JavaScript value exactly once.  The property result
/// remains alive until conversion completes, which is required for hosts that
/// return a borrowed or temporary value handle.
pub fn getAttributeValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    object: runtime.Value,
    attribute: runtime.AttributeDescriptor,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
) Error!T {
    var property = try runtime.getAttribute(adapter, object, attribute);
    defer runtime.releasePropertyResult(adapter, &property);
    return convert(adapter, property.value, allocator);
}

/// Constants use the same result-lifetime rule as attributes, but do not
/// perform an attribute security check.  Generated bindings can therefore
/// share one conversion callback without copying a host value prematurely.
pub fn getConstantValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    object: runtime.Value,
    key: runtime.OwnPropertyKey,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
) Error!T {
    var property = try runtime.getConstant(adapter, object, key);
    defer runtime.releasePropertyResult(adapter, &property);
    return convert(adapter, property.value, allocator);
}

/// Host boundary for reverse sequence, FrozenArray, and ObservableArray
/// conversion.  The host consumes or copies the temporary value slice before
/// returning.  If construction fails, `release` is used to dispose values
/// already produced by the element converters.
pub fn SequenceToJsHost(comptime T: type) type {
    _ = T;
    return struct {
        userdata: *anyopaque,
        create: *const fn (*anyopaque, []const runtime.Value, std.mem.Allocator) Error!runtime.Value,
        release: ?*const fn (*anyopaque, runtime.Value) void = null,
    };
}

pub fn sequenceToJs(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    values: []const T,
    convert: *const fn (*const runtime.Adapter, *const T, std.mem.Allocator) Error!runtime.Value,
    max_items: usize,
    host: *const SequenceToJsHost(T),
) ConversionError!runtime.Value {
    if (values.len > max_items) return error.ResourceLimit;
    const js_values = try allocator.alloc(runtime.Value, values.len);
    var initialized: usize = 0;
    var transferred = false;
    errdefer {
        if (!transferred) if (host.release) |release| {
            var index = initialized;
            while (index != 0) {
                index -= 1;
                release(host.userdata, js_values[index]);
            }
        };
        allocator.free(js_values);
    }
    for (values, js_values) |*value, *output| {
        output.* = try convert(adapter, value, allocator);
        initialized += 1;
    }
    const result = try host.create(host.userdata, js_values, allocator);
    transferred = true;
    return result;
}

pub const JsRecordEntry = struct {
    key: runtime.Value,
    value: runtime.Value,
};

pub const RecordToJsHost = struct {
    userdata: *anyopaque,
    create: *const fn (*anyopaque, []const JsRecordEntry, std.mem.Allocator) Error!runtime.Value,
    release: ?*const fn (*anyopaque, runtime.Value) void = null,
};

pub fn recordToJs(
    comptime K: type,
    comptime V: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    entries: []const RecordEntry(K, V),
    convert_key: *const fn (*const runtime.Adapter, *const K, std.mem.Allocator) Error!runtime.Value,
    convert_value: *const fn (*const runtime.Adapter, *const V, std.mem.Allocator) Error!runtime.Value,
    max_entries: usize,
    host: *const RecordToJsHost,
) ConversionError!runtime.Value {
    if (entries.len > max_entries) return error.ResourceLimit;
    const output = try allocator.alloc(JsRecordEntry, entries.len);
    var initialized: usize = 0;
    var transferred = false;
    errdefer {
        if (!transferred) if (host.release) |release| {
            var index = initialized;
            while (index != 0) {
                index -= 1;
                release(host.userdata, output[index].value);
                release(host.userdata, output[index].key);
            }
        };
        allocator.free(output);
    }
    for (entries, output) |*entry, *target| {
        target.key = try convert_key(adapter, &entry.key, allocator);
        target.value = convert_value(adapter, &entry.value, allocator) catch |err| {
            if (host.release) |release| release(host.userdata, target.key);
            return err;
        };
        initialized += 1;
    }
    const result = try host.create(host.userdata, output, allocator);
    transferred = true;
    return result;
}

pub fn DictionaryToJsField(comptime T: type) type {
    return struct {
        name: runtime.PropertyKey,
        value: T,
    };
}

pub const JsDictionaryField = struct {
    name: runtime.PropertyKey,
    value: runtime.Value,
};

pub const DictionaryToJsHost = struct {
    userdata: *anyopaque,
    create: *const fn (*anyopaque, []const JsDictionaryField, std.mem.Allocator) Error!runtime.Value,
    release: ?*const fn (*anyopaque, runtime.Value) void = null,
};

pub fn dictionaryToJs(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    fields: []const DictionaryToJsField(T),
    convert: *const fn (*const runtime.Adapter, *const T, std.mem.Allocator) Error!runtime.Value,
    max_fields: usize,
    host: *const DictionaryToJsHost,
) ConversionError!runtime.Value {
    if (fields.len > max_fields) return error.ResourceLimit;
    const output = try allocator.alloc(JsDictionaryField, fields.len);
    var initialized: usize = 0;
    var transferred = false;
    errdefer {
        if (!transferred) if (host.release) |release| {
            var index = initialized;
            while (index != 0) {
                index -= 1;
                release(host.userdata, output[index].value);
            }
        };
        allocator.free(output);
    }
    for (fields, output) |field, *target| {
        target.name = field.name;
        target.value = try convert(adapter, &field.value, allocator);
        initialized += 1;
    }
    const result = try host.create(host.userdata, output, allocator);
    transferred = true;
    return result;
}

pub const NullToJsCapabilities = struct {
    userdata: *anyopaque,
    createNull: *const fn (*anyopaque) Error!runtime.Value,
};

pub fn nullableToJs(
    comptime T: type,
    allocator: std.mem.Allocator,
    value: *const Nullable(T),
    capabilities: *const NullToJsCapabilities,
    convert: *const fn (*const T, std.mem.Allocator) Error!runtime.Value,
) Error!runtime.Value {
    return switch (value.*) {
        .null => capabilities.createNull(capabilities.userdata),
        .value => |*inner| convert(inner, allocator),
    };
}

pub const UndefinedToJsCapabilities = struct {
    userdata: *anyopaque,
    createUndefined: *const fn (*anyopaque) Error!runtime.Value,
};

pub fn optionalToJs(
    comptime T: type,
    allocator: std.mem.Allocator,
    value: *const Optional(T),
    capabilities: *const UndefinedToJsCapabilities,
    convert: *const fn (*const T, std.mem.Allocator) Error!runtime.Value,
) Error!runtime.Value {
    return switch (value.*) {
        .omitted => capabilities.createUndefined(capabilities.userdata),
        .value => |*inner| convert(inner, allocator),
    };
}

pub fn UnionToJsBranch(comptime T: type) type {
    return struct {
        convert: *const fn (*const T, std.mem.Allocator) Error!runtime.Value,
    };
}

pub fn unionToJs(
    comptime T: type,
    allocator: std.mem.Allocator,
    value: *const UnionResult(T),
    branches: []const UnionToJsBranch(T),
) Error!runtime.Value {
    if (value.branch >= branches.len) return error.TypeError;
    return branches[value.branch].convert(&value.value, allocator);
}

/// Transfer an adopted Promise to the generated binding.  Marking the
/// resolution released before returning makes a re-entrant destructor safe;
/// `deinit` becomes a no-op after this ownership transfer.
pub fn promiseToJs(value: *PromiseValue) Error!runtime.Value {
    if (value.released) return error.TypeError;
    const promise = value.resolution.promise;
    value.released = true;
    return promise;
}

pub fn callbackFunctionToJs(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    return callbackFunctionValue(adapter, value);
}

pub fn callbackInterfaceToJs(adapter: *const runtime.Adapter, value: runtime.Value) Error!runtime.Value {
    return callbackInterfaceValue(adapter, value);
}

pub fn invokeCallbackFunction(
    adapter: *const runtime.Adapter,
    callback: runtime.Value,
    this_value: runtime.Value,
    arguments: []const runtime.Value,
) Error!runtime.Value {
    return runtime.invokeCallback(adapter, callback, this_value, arguments);
}

pub fn invokeCallbackInterface(
    adapter: *const runtime.Adapter,
    callback: runtime.Value,
    descriptor: runtime.CallbackInterfaceDescriptor,
    arguments: []const runtime.Value,
) Error!runtime.Value {
    return runtime.invokeCallbackInterface(adapter, callback, descriptor, arguments);
}

test "modulo matches integer wrapping across signed boundaries" {
    for (0..1024) |i| {
        const n: i32 = @as(i32, @intCast(i)) - 512;
        const expected: i8 = @truncate(n);
        try std.testing.expectEqual(expected, try integer(i8, @floatFromInt(n), .modulo));
    }
    try std.testing.expectEqual(std.math.maxInt(u64), try integer(u64, -1, .modulo));
    try std.testing.expectEqual(@as(u64, 0), try integer(u64, 0x1p64, .modulo));
    try std.testing.expectEqual(@as(u64, 0), try integer(u64, std.math.inf(f64), .modulo));
}

test "clamp ties and enforce range" {
    try std.testing.expectEqual(@as(i16, -2), try integer(i16, -2.5, .clamp));
    try std.testing.expectEqual(@as(i16, 4), try integer(i16, 3.5, .clamp));
    try std.testing.expectEqual(@as(u8, 255), try integer(u8, 999, .clamp));
    try std.testing.expectEqual(@as(u64, 9007199254740991), try integer(u64, 0x1p53, .clamp));
    try std.testing.expectError(error.TypeError, integer(u64, 0x1p53, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(i8, 128, .enforce_range));
    try std.testing.expectEqual(@as(i8, 127), try integer(i8, 127.5, .enforce_range));
    try std.testing.expectEqual(@as(u8, 0), try integer(u8, -0.5, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(i8, 128.5, .enforce_range));
}

test "64-bit bounded conversion uses the ECMAScript safe-integer boundary" {
    const safe = 9007199254740991.0;
    try std.testing.expectEqual(std.math.minInt(i64), try integer(i64, 0x1p63, .modulo));
    try std.testing.expectEqual(@as(i64, 9007199254740991), try integer(i64, 0x1p63, .clamp));
    try std.testing.expectError(error.TypeError, integer(i64, 0x1p63, .enforce_range));
    try std.testing.expectEqual(@as(i64, -9007199254740991), try integer(i64, -0x1p63, .clamp));
    try std.testing.expectError(error.TypeError, integer(i64, -0x1p63, .enforce_range));
    try std.testing.expectEqual(@as(u64, 0), try integer(u64, 0x1p64, .modulo));
    try std.testing.expectEqual(@as(u64, 9007199254740991), try integer(u64, 0x1p64, .clamp));
    try std.testing.expectError(error.TypeError, integer(u64, 0x1p64, .enforce_range));
    try std.testing.expectEqual(@as(u64, safe), try integer(u64, safe, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(u64, safe + 1.0, .enforce_range));
}

test "integer modes cover every WebIDL width" {
    try std.testing.expectEqual(@as(i8, -126), try integer(i8, 130, .modulo));
    try std.testing.expectEqual(@as(u8, 0), try integer(u8, 256, .modulo));
    try std.testing.expectEqual(@as(i16, 32767), try integer(i16, -32769, .modulo));
    try std.testing.expectEqual(@as(u16, 0), try integer(u16, 65536, .modulo));
    try std.testing.expectEqual(@as(i32, -2147483648), try integer(i32, 0x1p31, .modulo));
    try std.testing.expectEqual(@as(u32, 0), try integer(u32, 0x1p32, .modulo));
    try std.testing.expectEqual(@as(i64, 9007199254740991), try integer(i64, 9007199254740991, .modulo));
    try std.testing.expectEqual(std.math.maxInt(u64), try integer(u64, -1, .modulo));

    try std.testing.expectEqual(@as(i8, 127), try integer(i8, 127.5, .clamp));
    try std.testing.expectEqual(@as(u16, 0), try integer(u16, -0.5, .clamp));
    try std.testing.expectEqual(@as(i32, -2147483648), try integer(i32, -2147483648.5, .clamp));
    try std.testing.expectEqual(@as(u32, 4294967295), try integer(u32, 4294967295.5, .clamp));
    try std.testing.expectEqual(@as(i64, 9007199254740991), try integer(i64, 9007199254740991, .clamp));
    try std.testing.expectEqual(@as(u64, 9007199254740991), try integer(u64, 9007199254740991, .clamp));

    try std.testing.expectEqual(@as(i8, -128), try integer(i8, -128, .enforce_range));
    try std.testing.expectEqual(@as(u8, 255), try integer(u8, 255, .enforce_range));
    try std.testing.expectEqual(@as(i16, -32768), try integer(i16, -32768, .enforce_range));
    try std.testing.expectEqual(@as(u16, 65535), try integer(u16, 65535, .enforce_range));
    try std.testing.expectEqual(@as(i32, -2147483648), try integer(i32, -2147483648, .enforce_range));
    try std.testing.expectEqual(@as(u32, 4294967295), try integer(u32, 4294967295, .enforce_range));
    try std.testing.expectEqual(@as(i64, -9007199254740991), try integer(i64, -9007199254740991, .enforce_range));
    try std.testing.expectEqual(@as(u64, 9007199254740991), try integer(u64, 9007199254740991, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(i16, 32768, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(u32, -1, .enforce_range));
}

test "restricted floats reject overflow and preserve negative zero" {
    try std.testing.expectError(error.TypeError, floating(f32, 1e100, true));
    try std.testing.expectError(error.TypeError, floating(f64, std.math.nan(f64), true));
    try std.testing.expect(std.math.isInf(try floating(f32, 1e100, false)));
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(try floating(f32, -0.0, true))));
}

test "floating conversion covers finite limits, overflow sentinels, and signed zero" {
    const max_f32: f64 = @floatCast(std.math.floatMax(f32));
    try std.testing.expectEqual(@as(u32, @bitCast(std.math.floatMax(f32))), @as(u32, @bitCast(try floating(f32, max_f32, true))));
    try std.testing.expectError(error.TypeError, floating(f32, 0x1p128, true));
    try std.testing.expect(std.math.isInf(try floating(f32, 0x1p128, false)));
    const negative_tiny: f64 = -0x1p-150;
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(try floating(f32, negative_tiny, true))));
}

test "unrestricted floats canonicalize NaN payloads" {
    const f32_input: f32 = @bitCast(@as(u32, 0x7fc12345));
    const f64_input: f64 = @bitCast(@as(u64, 0x7ff0123456789abc));
    try std.testing.expectEqual(@as(u32, 0x7fc00000), @as(u32, @bitCast(try floating(f32, f32_input, false))));
    try std.testing.expectEqual(@as(u64, 0x7ff8000000000000), @as(u64, @bitCast(try floating(f64, f64_input, false))));
}

test "WHATWG #L7029 #L7060 float algorithms round ties, preserve signed zero, and reject restricted non-finite values" {
    const even_midpoint = 1.0 + 0x1p-24;
    const odd_midpoint = 1.0 + 3.0 * 0x1p-24;
    try std.testing.expectEqual(@as(u32, 0x3f800000), @as(u32, @bitCast(try floating(f32, even_midpoint, false))));
    try std.testing.expectEqual(@as(u32, 0x3f800002), @as(u32, @bitCast(try floating(f32, odd_midpoint, false))));
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(try floating(f32, -0x1p-150, false))));
    try std.testing.expectError(error.TypeError, floating(f32, std.math.nan(f64), true));
    try std.testing.expectError(error.TypeError, floating(f32, std.math.inf(f64), true));
    try std.testing.expectError(error.TypeError, floating(f32, -std.math.inf(f64), true));
    try std.testing.expectEqual(@as(u32, 0x7fc00000), @as(u32, @bitCast(try floating(f32, std.math.nan(f64), false))));
    try std.testing.expect(std.math.isInf(try floating(f32, std.math.inf(f64), false)));
    try std.testing.expect(std.math.isInf(try floating(f32, -std.math.inf(f64), false)));
}

test "WHATWG #L7084 unrestricted-float-to-js preserves NaN and infinity through Number construction" {
    const State = struct { value: f64 = 0 };
    const Mock = struct {
        fn create(userdata: *anyopaque, value: f64) Error!runtime.Value {
            (@as(*State, @ptrCast(@alignCast(userdata)))).value = value;
            return .{ .handle = userdata };
        }
    };

    var state = State{};
    const capabilities = NumericToJsCapabilities{ .userdata = @ptrCast(&state), .createNumber = Mock.create };
    var nan_value = NumericValue{ .unrestricted_float = @bitCast(@as(u32, 0x7fc00000)) };
    _ = try numericToJs(&capabilities, &nan_value);
    try std.testing.expect(std.math.isNan(state.value));
    var infinity = NumericValue{ .unrestricted_float = std.math.inf(f32) };
    _ = try numericToJs(&capabilities, &infinity);
    try std.testing.expect(std.math.isInf(state.value));
}

test "adapter-backed numeric conversion calls ToNumber once" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
        }
        fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            const calls: *u32 = @ptrCast(@alignCast(userdata));
            calls.* += 1;
            return 3.5;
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
    var calls: u32 = 0;
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&calls),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&calls) };
    try std.testing.expectEqual(@as(i8, 4), try integerValue(i8, &adapter, value, .clamp));
    try std.testing.expectEqual(@as(u32, 1), calls);
}

test "adapter conversion preserves runtime exceptions" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return error.Exception;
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
    const adapter = runtime.Adapter{
        .userdata = undefined,
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Exception, integerValue(i8, &adapter, .{ .handle = undefined }, .modulo));
}

test "BigInt conversion is explicit Unsupported and never narrowed through ToNumber" {
    const Mock = struct {
        const State = struct { number_calls: u32 = 0 };

        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .bigint;
        }
        fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.number_calls += 1;
            return 1;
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

    var state = Mock.State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };
    try std.testing.expectError(error.Unsupported, integerValue(i32, &adapter, value, .modulo));
    try std.testing.expectError(error.Unsupported, floatingValue(f64, &adapter, value, false));
    try std.testing.expectError(error.Unsupported, numericValue(&adapter, value, .{ .floating = .double }));
    try std.testing.expectEqual(@as(u32, 0), state.number_calls);
}

test "numeric matrix preserves negative zero, NaN policy, and all scalar targets" {
    const Mock = struct {
        const State = struct { number: f64, calls: u32 };

        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
        }
        fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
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

    var state = Mock.State{ .number = -0.0, .calls = 0 };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };

    const integer_targets = [_]IntegerTarget{ .byte, .octet, .short, .unsigned_short, .long, .unsigned_long, .long_long, .unsigned_long_long };
    for (integer_targets) |target| {
        const result = try numericValue(&adapter, value, .{ .integer = .{ .target = target, .mode = .modulo } });
        switch (target) {
            .byte => switch (result) {
                .byte => |n| try std.testing.expectEqual(@as(i8, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .octet => switch (result) {
                .octet => |n| try std.testing.expectEqual(@as(u8, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .short => switch (result) {
                .short => |n| try std.testing.expectEqual(@as(i16, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .unsigned_short => switch (result) {
                .unsigned_short => |n| try std.testing.expectEqual(@as(u16, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .long => switch (result) {
                .long => |n| try std.testing.expectEqual(@as(i32, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .unsigned_long => switch (result) {
                .unsigned_long => |n| try std.testing.expectEqual(@as(u32, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .long_long => switch (result) {
                .long_long => |n| try std.testing.expectEqual(@as(i64, 0), n),
                else => return error.TestUnexpectedResult,
            },
            .unsigned_long_long => switch (result) {
                .unsigned_long_long => |n| try std.testing.expectEqual(@as(u64, 0), n),
                else => return error.TestUnexpectedResult,
            },
        }
    }
    const negative_zero = try numericValue(&adapter, value, .{ .floating = .unrestricted_float });
    switch (negative_zero) {
        .unrestricted_float => |n| try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(n))),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(u32, 9), state.calls);

    state.number = std.math.nan(f64);
    try std.testing.expectError(error.TypeError, numericValue(&adapter, value, .{ .floating = .float }));
    const unrestricted_nan = try numericValue(&adapter, value, .{ .floating = .unrestricted_double });
    switch (unrestricted_nan) {
        .unrestricted_double => |n| try std.testing.expectEqual(@as(u64, 0x7ff8000000000000), @as(u64, @bitCast(n))),
        else => return error.TestUnexpectedResult,
    }
}

test "numeric matrix propagates ToNumber exceptions without retry" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
        }
        fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            const calls: *u32 = @ptrCast(@alignCast(userdata));
            calls.* += 1;
            return error.Exception;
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
    var calls: u32 = 0;
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&calls),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Exception, numericValue(&adapter, .{ .handle = undefined }, .{ .floating = .double }));
    try std.testing.expectEqual(@as(u32, 1), calls);
}

test "ToNumeric rejects BigInt for number targets and releases the host view" {
    const State = struct {
        limbs: [3]u64 = .{ 0xffffffffffffffff, 0x0123456789abcdef, 0x7 },
        releases: usize = 0,
        number_calls: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .bigint;
        }
        fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.number_calls += 1;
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
        fn release(context: *anyopaque, _: *const BigIntView) void {
            const state: *State = @ptrCast(@alignCast(context));
            state.releases += 1;
        }
        fn toNumeric(userdata: *anyopaque, _: runtime.Value) runtime.Error!NumericInput {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .bigint = .{
                .negative = true,
                .limbs = state.limbs[0..],
                .release_context = userdata,
                .release = release,
            } };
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
    const capabilities = NumericCapabilities{ .adapter = &adapter, .toNumeric = Mock.toNumeric };
    try std.testing.expectError(error.TypeError, numericValueWithCapabilities(
        &capabilities,
        .{ .handle = @ptrCast(&state) },
        std.testing.allocator,
        .{ .integer = .{ .target = .long, .mode = .modulo } },
    ));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 0), state.number_calls);
}

test "direct ToBigInt is separate from ToNumeric and preserves zero sign policy" {
    const State = struct { releases: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 4;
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
        fn release(context: *anyopaque, _: *const BigIntView) void {
            const state: *State = @ptrCast(@alignCast(context));
            state.releases += 1;
        }
        fn toBigInt(userdata: *anyopaque, _: runtime.Value) runtime.Error!BigIntView {
            return .{ .negative = true, .limbs = &.{}, .release_context = userdata, .release = release };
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
    const capabilities = NumericCapabilities{ .adapter = &adapter, .toBigInt = Mock.toBigInt };
    var result = try numericValueWithCapabilities(
        &capabilities,
        .{ .handle = @ptrCast(&state) },
        std.testing.allocator,
        .bigint,
    );
    defer releaseNumericValue(&result);

    switch (result) {
        .bigint => |bigint| {
            try std.testing.expect(!bigint.negative);
            try std.testing.expectEqual(@as(usize, 0), bigint.limbs.len);
        },
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectError(
        error.Unsupported,
        numericValue(&adapter, .{ .handle = @ptrCast(&state) }, .bigint),
    );
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7812 and #L7832 normalize non-minimal BigInt magnitudes" {
    const State = struct { releases: usize = 0, limbs: [3]u64 = .{ 7, 0, 0 } };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .number;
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
        fn release(userdata: *anyopaque, _: *const BigIntView) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn toBigInt(userdata: *anyopaque, _: runtime.Value) runtime.Error!BigIntView {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .negative = true, .limbs = state.limbs[0..], .release_context = userdata, .release = release };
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
    const capabilities = NumericCapabilities{ .adapter = &adapter, .toBigInt = Mock.toBigInt };
    var result = try numericValueWithCapabilities(&capabilities, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .bigint);
    defer releaseNumericValue(&result);
    switch (result) {
        .bigint => |bigint| {
            try std.testing.expect(bigint.negative);
            try std.testing.expectEqualSlices(u64, &.{7}, bigint.limbs);
        },
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "BigInt host view is released when owned-copy allocation fails" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) anyerror!void {
            const State = struct { releases: usize = 0, limbs: [2]u64 = .{ 1, 2 } };
            const Mock = struct {
                fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                    return .bigint;
                }
                fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                    return error.Unsupported;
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
                fn release(context: *anyopaque, _: *const BigIntView) void {
                    const state: *State = @ptrCast(@alignCast(context));
                    state.releases += 1;
                }
                fn toBigInt(userdata: *anyopaque, _: runtime.Value) runtime.Error!BigIntView {
                    const state: *State = @ptrCast(@alignCast(userdata));
                    return .{ .limbs = state.limbs[0..], .release_context = userdata, .release = release };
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
            const capabilities = NumericCapabilities{ .adapter = &adapter, .toBigInt = Mock.toBigInt };
            var result = numericValueWithCapabilities(
                &capabilities,
                .{ .handle = @ptrCast(&state) },
                allocator,
                .bigint,
            ) catch |err| {
                try std.testing.expectEqual(@as(usize, 1), state.releases);
                if (err == error.OutOfMemory) return error.OutOfMemory;
                return err;
            };
            defer releaseNumericValue(&result);
            try std.testing.expectEqual(@as(usize, 1), state.releases);
        }
    };

    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}

test "conversion cleanup transaction rolls back in reverse order and commit is final" {
    const State = struct {
        events: [4]u8 = undefined,
        count: usize = 0,
    };
    const Token = struct { state: *State, id: u8 };
    const Mock = struct {
        fn cleanup(context: *anyopaque) void {
            const token: *Token = @ptrCast(@alignCast(context));
            token.state.events[token.state.count] = token.id;
            token.state.count += 1;
        }
    };

    var state = State{};
    var first = Token{ .state = &state, .id = 1 };
    var second = Token{ .state = &state, .id = 2 };
    var transaction = CleanupTransaction.init(std.testing.allocator);
    defer transaction.deinit();
    try transaction.deferCleanup(@ptrCast(&first), Mock.cleanup);
    try transaction.deferCleanup(@ptrCast(&second), Mock.cleanup);
    transaction.rollback();
    try std.testing.expectEqualSlices(u8, &.{ 2, 1 }, state.events[0..state.count]);

    state.count = 0;
    try transaction.deferCleanup(@ptrCast(&first), Mock.cleanup);
    transaction.commit();
    try std.testing.expectEqual(@as(usize, 0), state.count);
}

test "nullable conversion short-circuits null and propagates inner exceptions" {
    const State = struct { kind: runtime.ValueKind, calls: usize = 0 };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).kind;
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
        fn convert(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.calls += 1;
            return error.Exception;
        }
    };
    var state = State{ .kind = .null };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const nullable = try nullableValue(i32, &adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, Mock.convert);
    switch (nullable) {
        .null => {},
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(usize, 0), state.calls);
    state.kind = .number;
    try std.testing.expectError(error.Exception, nullableValue(i32, &adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, Mock.convert));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
}

test "union conversion selects one distinguishable branch without retry" {
    const State = struct { kind: runtime.ValueKind, matches: usize = 0, conversions: usize = 0 };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).kind;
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
        fn matchesNumber(adapter: *const runtime.Adapter, value: runtime.Value) ConversionError!bool {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.matches += 1;
            return try adapter.typeOf(adapter.userdata, value) == .number;
        }
        fn matchesString(adapter: *const runtime.Adapter, value: runtime.Value) ConversionError!bool {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.matches += 1;
            return try adapter.typeOf(adapter.userdata, value) == .string;
        }
        fn convertNumber(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.conversions += 1;
            return 7;
        }
        fn convertString(_: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            return 8;
        }
    };
    var state = State{ .kind = .number };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const branches = [_]UnionBranch(i32){ .{ .matches = Mock.matchesNumber, .convert = Mock.convertNumber }, .{ .matches = Mock.matchesString, .convert = Mock.convertString } };
    const result = try unionValue(i32, &adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, &branches);
    try std.testing.expectEqual(@as(usize, 0), result.branch);
    try std.testing.expectEqual(@as(i32, 7), result.value);
    try std.testing.expectEqual(@as(usize, 1), state.conversions);
    state.kind = .boolean;
    try std.testing.expectError(error.NoUnionBranch, unionValue(i32, &adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, &branches));
}

test "sequence conversion closes iterators and destroys partial results on error" {
    const State = struct {
        next_index: usize = 0,
        close_normal: usize = 0,
        close_abrupt: usize = 0,
        converted: usize = 0,
        destroyed: usize = 0,
        fail: bool = false,
        normal_close_error: bool = false,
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
            if (state.next_index == 3) return .{ .value = value, .done = true };
            state.next_index += 1;
            return .{ .value = value, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.fail) state.close_abrupt += 1 else state.close_normal += 1;
            if (state.normal_close_error) return error.Exception;
        }
        fn convert(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.converted += 1;
            if (state.fail and state.converted == 2) return error.Exception;
            return @intCast(state.converted);
        }
        fn destroy(userdata: *const runtime.Adapter, _: *i32, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.destroyed += 1;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .getIterator = Mock.getIterator, .iteratorNext = Mock.next, .iteratorClose = Mock.close };
    const input = runtime.Value{ .handle = @ptrCast(&state) };
    const items = try sequenceValueWithDestroy(i32, std.testing.allocator, &adapter, input, Mock.convert, 8, Mock.destroy);
    defer std.testing.allocator.free(items);
    try std.testing.expectEqualSlices(i32, &.{ 1, 2, 3 }, items);
    try std.testing.expectEqual(@as(usize, 1), state.close_normal);
    state = .{ .normal_close_error = true };
    try std.testing.expectError(error.Exception, sequenceValueWithDestroy(i32, std.testing.allocator, &adapter, input, Mock.convert, 8, Mock.destroy));
    try std.testing.expectEqual(@as(usize, 1), state.close_normal);
    try std.testing.expectEqual(@as(usize, 0), state.close_abrupt);
    state = .{ .fail = true };
    try std.testing.expectError(error.Exception, sequenceValueWithDestroy(i32, std.testing.allocator, &adapter, input, Mock.convert, 8, Mock.destroy));
    try std.testing.expectEqual(@as(usize, 1), state.close_abrupt);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
}

test "record conversion preserves order, last-value-wins, and snapshot cleanup" {
    const State = struct { get_calls: usize = 0, releases: usize = 0 };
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
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) ConversionError!RecordKeySnapshot {
            return .{ .keys = &.{ "A", "a" }, .context = userdata, .release = release };
        }
        fn release(context: *anyopaque, _: std.mem.Allocator) ConversionError!void {
            const state: *State = @ptrCast(@alignCast(context));
            state.releases += 1;
        }
        fn convertKey(_: *const runtime.Adapter, property_key: runtime.PropertyKey, allocator: std.mem.Allocator) ConversionError![]u8 {
            const result = try allocator.dupe(u8, property_key);
            for (result) |*byte| byte.* = std.ascii.toLower(byte.*);
            return result;
        }
        fn equal(left: *const []u8, right: *const []u8) bool {
            return std.mem.eql(u8, left.*, right.*);
        }
        fn value(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.get_calls += 1;
            return @intCast(state.get_calls);
        }
        fn destroyKey(_: *const runtime.Adapter, converted_key: *[]u8, allocator: std.mem.Allocator) void {
            allocator.free(converted_key.*);
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerate = Mock.enumerate };
    const entries = try recordValueWithDestroy([]u8, i32, std.testing.allocator, &record_adapter, .{ .handle = @ptrCast(&state) }, Mock.convertKey, Mock.equal, Mock.value, 4, Mock.destroyKey, null);
    defer {
        Mock.destroyKey(&adapter, &entries[0].key, std.testing.allocator);
        std.testing.allocator.free(entries);
    }
    try std.testing.expectEqual(@as(usize, 1), entries.len);
    try std.testing.expectEqualSlices(u8, "a", entries[0].key);
    try std.testing.expectEqual(@as(i32, 2), entries[0].value);
    try std.testing.expectEqual(@as(usize, 2), state.get_calls);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "whatwg.algorithm_blocks.record-to-js keeps generic property results alive through value conversion" {
    const State = struct {
        input: u8 = 0,
        raw: u8 = 0,
        live: bool = false,
        releases: usize = 0,
        saw_live: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (value.handle == @as(*anyopaque, @ptrCast(&state.input))) return .object;
            if (value.handle == @as(*anyopaque, @ptrCast(&state.raw))) return .string;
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
        fn getProperty(userdata: *anyopaque, _: runtime.Value, _: runtime.OwnPropertyKey) runtime.Error!runtime.PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.live = true;
            return .{ .value = .{ .handle = @ptrCast(&state.raw) }, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const runtime.PropertyResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.live = false;
            state.releases += 1;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) ConversionError!RecordKeySnapshot {
            return .{ .keys = &.{"value"}, .context = userdata, .release = releaseSnapshot };
        }
        fn releaseSnapshot(_: *anyopaque, _: std.mem.Allocator) ConversionError!void {}
        fn convertKey(_: *const runtime.Adapter, key: runtime.PropertyKey, _: std.mem.Allocator) ConversionError!runtime.PropertyKey {
            return key;
        }
        fn equal(left: *const runtime.PropertyKey, right: *const runtime.PropertyKey) bool {
            return std.mem.eql(u8, left.*, right.*);
        }
        fn convertValue(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.saw_live = state.live;
            return 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.getProperty,
        .call = Mock.call,
    };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerate = Mock.enumerate };
    const entries = try recordValue(
        runtime.PropertyKey,
        u8,
        std.testing.allocator,
        &record_adapter,
        .{ .handle = @ptrCast(&state.input) },
        Mock.convertKey,
        Mock.equal,
        Mock.convertValue,
        1,
    );
    defer std.testing.allocator.free(entries);
    try std.testing.expect(state.saw_live);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "general type mappings preserve identity and require explicit host capabilities" {
    const State = struct {
        kind: runtime.ValueKind = .undefined,
        truthy: bool = false,
        callable: bool = false,
        boxed: bool = false,
        text: []const u16 = &.{ 'o', 'k' },
        interface_match: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (state.boxed) .object else state.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            const state: *State = @ptrCast(@alignCast(userdata));
            return allocator.dupe(u16, state.text);
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn toBoolean(userdata: *anyopaque, _: runtime.Value) runtime.Error!bool {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).truthy;
        }
        fn makeUndefined(userdata: *anyopaque) runtime.Error!runtime.Value {
            return .{ .handle = userdata };
        }
        fn isCallable(userdata: *anyopaque, _: runtime.Value) runtime.Error!bool {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).callable;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn toObject(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.boxed = true;
            return value;
        }
        fn matches(userdata: *anyopaque, _: runtime.Value) Error!bool {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).interface_match;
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
        .toBoolean = Mock.toBoolean,
        .isCallable = Mock.isCallable,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };

    try std.testing.expectEqual(value.handle, anyValue(value).handle);
    const undefined_capabilities = UndefinedCapabilities{ .adapter = &adapter, .undefined = Mock.makeUndefined };
    state.kind = .string;
    try std.testing.expectEqual(value.handle, (try undefinedValue(&undefined_capabilities, value)).handle);
    try std.testing.expectError(error.Unsupported, undefinedValue(&UndefinedCapabilities{ .adapter = &adapter }, value));

    state.truthy = true;
    try std.testing.expect(try booleanValue(&adapter, value));

    try std.testing.expectError(error.Unsupported, objectValue(&adapter, value));
    state.kind = .object;
    try std.testing.expectEqual(value.handle, (try objectValue(&adapter, value)).handle);
    state.kind = .string;
    const object_capabilities = ObjectCapabilities{ .adapter = &adapter, .toObject = Mock.toObject };
    try std.testing.expectEqual(value.handle, (try objectValueWithCapabilities(&object_capabilities, value)).handle);
    try std.testing.expectEqual(value.handle, (try dictionaryValueWithCapabilities(&object_capabilities, value)).handle);

    state.boxed = false;
    state.kind = .symbol;
    try std.testing.expectEqual(value.handle, (try symbolValue(&adapter, value)).handle);
    state.kind = .string;
    try std.testing.expectError(error.TypeError, symbolValue(&adapter, value));

    state.interface_match = true;
    try std.testing.expectEqual(value.handle, (try interfaceValue(&adapter, value, Mock.matches)).handle);
    state.interface_match = false;
    try std.testing.expectError(error.TypeError, interfaceValue(&adapter, value, Mock.matches));

    state.callable = true;
    try std.testing.expectEqual(value.handle, (try callbackFunctionValue(&adapter, value)).handle);
    state.callable = false;
    try std.testing.expectError(error.TypeError, callbackFunctionValue(&adapter, value));
    const mapping_capabilities = TypeMappingCapabilities{ .undefined = &undefined_capabilities };

    // Callback interfaces are object-valued, not callable-valued. This
    // distinction matters for ordinary callback-interface implementations
    // whose methods are exposed as properties on a non-callable object.
    state.kind = .object;
    try std.testing.expectEqual(value.handle, (try callbackInterfaceValue(&adapter, value)).handle);
    try std.testing.expectEqual(value.handle, (try mapValue(&adapter, value, std.testing.allocator, .callback_interface, &mapping_capabilities)).value.handle);
    state.kind = .string;
    try std.testing.expectError(error.TypeError, callbackInterfaceValue(&adapter, value));

    state.text = &.{ 'o', 'k' };
    const allowed = [_][]const u16{ &.{ 'n', 'o' }, &.{ 'o', 'k' } };
    try std.testing.expectEqual(@as(usize, 1), try enumerationValue(&adapter, value, std.testing.allocator, &allowed));
    state.text = &.{ 'N', 'O' };
    try std.testing.expectError(error.TypeError, enumerationValue(&adapter, value, std.testing.allocator, &allowed));

    state.kind = .null;
    try std.testing.expectEqual(value.handle, (try dictionaryValue(&adapter, value)).handle);
    state.kind = .string;
    try std.testing.expectError(error.Unsupported, dictionaryValue(&adapter, value));

    var mapped_any = try mapValue(&adapter, value, std.testing.allocator, .any, &mapping_capabilities);
    defer mapped_any.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(value.handle, mapped_any.value.handle);

    state.kind = .number;
    var mapped_number = try mapValue(&adapter, value, std.testing.allocator, .{ .numeric = .{ .integer = .{ .target = .long, .mode = .enforce_range } } }, &mapping_capabilities);
    defer mapped_number.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(@as(i32, 0), mapped_number.numeric.long);

    state.kind = .string;
    state.text = &.{ 'o', 'k' };
    var mapped_string = try mapValue(&adapter, value, std.testing.allocator, .dom_string, &mapping_capabilities);
    defer mapped_string.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqualSlices(u16, &.{ 'o', 'k' }, mapped_string.string.utf16);

    state.kind = .null;
    const legacy_mapping_capabilities = TypeMappingCapabilities{ .string_policy = .legacy_null_to_empty };
    var mapped_legacy_string = try mapValue(&adapter, value, std.testing.allocator, .dom_string, &legacy_mapping_capabilities);
    defer mapped_legacy_string.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(@as(usize, 0), mapped_legacy_string.string.utf16.len);

    const mapped_allowed = [_][]const u16{&.{ 'o', 'k' }};
    var mapped_enum = try mapValue(&adapter, value, std.testing.allocator, .{ .enumeration = &mapped_allowed }, &mapping_capabilities);
    defer mapped_enum.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(@as(usize, 0), mapped_enum.enumeration);

    state.kind = .object;
    var mapped_object = try mapValue(&adapter, value, std.testing.allocator, .object, &mapping_capabilities);
    defer mapped_object.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(value.handle, mapped_object.value.handle);

    state.callable = true;
    var mapped_callback = try mapValue(&adapter, value, std.testing.allocator, .callback_function, &mapping_capabilities);
    defer mapped_callback.deinit(std.testing.allocator, &adapter);
    try std.testing.expectEqual(value.handle, mapped_callback.value.handle);
}

test "whatwg.js_type_mapping_sections.js-byte and whatwg.algorithm_blocks.js-to-byte use modulo width" {
    try std.testing.expectEqual(@as(i8, -128), try integer(i8, 0x80, .modulo));
    try std.testing.expectEqual(@as(i8, 127), try integer(i8, -0x81, .modulo));
}

test "whatwg.js_type_mapping_sections.js-octet and whatwg.algorithm_blocks.js-to-octet use unsigned modulo" {
    try std.testing.expectEqual(@as(u8, 255), try integer(u8, -1, .modulo));
    try std.testing.expectEqual(@as(u8, 0), try integer(u8, 256, .modulo));
}

test "whatwg.js_type_mapping_sections.js-short and whatwg.algorithm_blocks.js-to-short preserve signed 16-bit bounds" {
    try std.testing.expectEqual(@as(i16, -32768), try integer(i16, 0x8000, .modulo));
    try std.testing.expectEqual(@as(i16, 32767), try integer(i16, -0x8001, .modulo));
}

test "whatwg.js_type_mapping_sections.js-unsigned-short and whatwg.algorithm_blocks.js-to-unsigned-short preserve 16-bit modulo" {
    try std.testing.expectEqual(@as(u16, 65535), try integer(u16, -1, .modulo));
    try std.testing.expectEqual(@as(u16, 0), try integer(u16, 0x10000, .modulo));
}

test "whatwg.js_type_mapping_sections.js-long and whatwg.algorithm_blocks.js-to-long preserve signed 32-bit bounds" {
    try std.testing.expectEqual(@as(i32, -2147483648), try integer(i32, 0x1p31, .modulo));
    try std.testing.expectEqual(@as(i32, 2147483647), try integer(i32, -0x1p31 - 1, .modulo));
}

test "whatwg.js_type_mapping_sections.js-unsigned-long and whatwg.algorithm_blocks.js-to-unsigned-long preserve 32-bit modulo" {
    try std.testing.expectEqual(@as(u32, 0xffffffff), try integer(u32, -1, .modulo));
    try std.testing.expectEqual(@as(u32, 0), try integer(u32, 0x1p32, .modulo));
}

test "whatwg.js_type_mapping_sections.js-long-long and whatwg.algorithm_blocks.js-to-long-long use safe bounded modes" {
    try std.testing.expectEqual(@as(i64, -9007199254740991), try integer(i64, -9007199254740991, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(i64, 9007199254740992, .enforce_range));
}

test "whatwg.js_type_mapping_sections.js-unsigned-long-long and whatwg.algorithm_blocks.js-to-unsigned-long-long use safe unsigned bounds" {
    try std.testing.expectEqual(@as(u64, 9007199254740991), try integer(u64, 9007199254740991, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(u64, -1, .enforce_range));
}

test "whatwg.js_type_mapping_sections.js-float and whatwg.algorithm_blocks.js-to-float reject overflow" {
    try std.testing.expectError(error.TypeError, floating(f32, 0x1p128, true));
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(try floating(f32, -0.0, true))));
}

test "whatwg.js_type_mapping_sections.js-unrestricted-float and whatwg.algorithm_blocks.js-to-unrestricted-float preserve infinity" {
    try std.testing.expect(std.math.isInf(try floating(f32, 0x1p128, false)));
    try std.testing.expectEqual(@as(u32, 0x7fc00000), @as(u32, @bitCast(try floating(f32, std.math.nan(f32), false))));
}

test "whatwg.js_type_mapping_sections.js-double and whatwg.algorithm_blocks.js-to-double reject NaN" {
    try std.testing.expectError(error.TypeError, floating(f64, std.math.nan(f64), true));
    try std.testing.expectEqual(@as(f64, 1.5), try floating(f64, 1.5, true));
}

test "whatwg.js_type_mapping_sections.js-unrestricted-double and whatwg.algorithm_blocks.js-to-unrestricted-double canonicalize NaN" {
    const value = try floating(f64, std.math.nan(f64), false);
    try std.testing.expectEqual(@as(u64, 0x7ff8000000000000), @as(u64, @bitCast(value)));
}

test "whatwg.types.idl-bigint and whatwg.algorithm_blocks.bigint-to-js retain arbitrary precision" {
    const limbs = [_]u64{ 0xffffffffffffffff, 0x0123456789abcdef, 0x7 };
    var bigint = BigInt{ .negative = true, .limbs = try std.testing.allocator.dupe(u64, &limbs), .allocator = std.testing.allocator };
    defer bigint.deinit();
    try std.testing.expect(bigint.negative);
    try std.testing.expectEqualSlices(u64, &limbs, bigint.limbs);
}

test "whatwg.js_type_mapping_sections.js-byte and whatwg.algorithm_blocks.bigint-to-js use distinct host constructors" {
    const State = struct {
        number: f64 = 0,
        number_calls: usize = 0,
        bigint_calls: usize = 0,
        negative: bool = false,
        limbs: [3]u64 = undefined,
        limb_count: usize = 0,
        fail_number: bool = false,
    };
    const Mock = struct {
        fn createNumber(userdata: *anyopaque, value: f64) Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.number_calls += 1;
            if (state.fail_number) return error.Exception;
            state.number = value;
            return .{ .handle = userdata };
        }
        fn createBigInt(userdata: *anyopaque, value: BigIntView) Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.bigint_calls += 1;
            state.negative = value.negative;
            state.limb_count = value.limbs.len;
            @memcpy(state.limbs[0..value.limbs.len], value.limbs);
            return .{ .handle = userdata };
        }
    };

    var state = State{};
    const capabilities = NumericToJsCapabilities{
        .userdata = @ptrCast(&state),
        .createNumber = Mock.createNumber,
        .createBigInt = Mock.createBigInt,
    };
    var number = NumericValue{ .byte = -128 };
    _ = try numericToJs(&capabilities, &number);
    try std.testing.expectEqual(@as(f64, -128), state.number);
    try std.testing.expectEqual(@as(usize, 1), state.number_calls);
    try std.testing.expectEqual(@as(usize, 0), state.bigint_calls);

    const source_limbs = [_]u64{ 0xffffffffffffffff, 0x0123456789abcdef, 0x7 };
    var bigint = NumericValue{ .bigint = .{
        .negative = true,
        .limbs = try std.testing.allocator.dupe(u64, &source_limbs),
        .allocator = std.testing.allocator,
    } };
    defer releaseNumericValue(&bigint);
    _ = try numericToJs(&capabilities, &bigint);
    try std.testing.expectEqual(@as(usize, 1), state.bigint_calls);
    try std.testing.expect(state.negative);
    try std.testing.expectEqualSlices(u64, &source_limbs, state.limbs[0..state.limb_count]);

    state.fail_number = true;
    try std.testing.expectError(error.Exception, numericToJs(&capabilities, &number));
    const no_bigint = NumericToJsCapabilities{ .userdata = @ptrCast(&state), .createNumber = Mock.createNumber };
    try std.testing.expectError(error.Unsupported, numericToJs(&no_bigint, &bigint));
}

test "whatwg.algorithm_blocks.js-to-buffer-source preserves capability state and one-shot cleanup" {
    const State = struct { releases: usize = 0, source: runtime.BufferSource };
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
        fn buffer(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.BufferSource {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).source;
        }
        fn release(userdata: *anyopaque, _: *const runtime.BufferSource) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };
    var bytes = [_]u8{ 1, 2, 3 };
    var state = State{ .source = .{ .kind = .array_buffer_view, .bytes = &bytes, .byte_length = bytes.len, .byte_offset = 4, .release = Mock.release } };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .bufferSource = Mock.buffer };
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(runtime.BufferSourceKind.array_buffer_view, result.source.kind);
    try std.testing.expectEqual(@as(usize, 4), result.source.byte_offset);
    result.deinit();
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "whatwg.algorithm_blocks.js-to-promise preserves host adoption and one-shot cleanup" {
    const State = struct { releases: usize = 0, promise: runtime.Value };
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
        fn resolve(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .promise = state.promise, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };
    var marker: u8 = 0;
    var state = State{ .promise = .{ .handle = @ptrCast(&marker) } };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .promiseResolve = Mock.resolve };
    var result = try promiseValue(&adapter, .{ .handle = @ptrCast(&marker) });
    try std.testing.expectEqual(@intFromPtr(state.promise.handle), @intFromPtr(result.resolution.promise.handle));
    result.deinit();
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "whatwg.js_type_mapping_sections.js-async-iterable and whatwg.js_type_mapping_sections.js-async-sequence-iteration transfer promise ownership" {
    const State = struct { releases: usize = 0, closes: usize = 0, nexts: usize = 0, marker: u8 = 0 };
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
        fn getAsyncIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.nexts += 1;
            return .{ .promise = .{ .handle = @ptrCast(&state.marker) }, .release = release };
        }
        fn close(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closes += 1;
            return .{ .status = .closed, .resolution = .{ .promise = .{ .handle = @ptrCast(&state.marker) }, .release = release } };
        }
        fn release(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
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
        .getAsyncIterator = Mock.getAsyncIterator,
        .asyncIteratorNext = Mock.next,
        .asyncIteratorClose = Mock.close,
    };
    const input = runtime.Value{ .handle = @ptrCast(&state.marker) };
    var sequence = try AsyncSequence.init(&adapter, input);
    var next_result = try sequence.next();
    runtime.releasePromiseResolution(&adapter, &next_result);
    var close_result = try sequence.close(.normal);
    runtime.releaseAsyncIteratorClose(&adapter, &close_result);
    const repeated = try sequence.close(.abrupt);
    try std.testing.expectEqual(runtime.IteratorCloseResult.no_return, repeated.status);
    try std.testing.expectError(error.TypeError, sequence.next());
    sequence.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.nexts);
    try std.testing.expectEqual(@as(usize, 1), state.closes);
    try std.testing.expectEqual(@as(usize, 2), state.releases);

    var abandoned = try AsyncSequence.init(&adapter, input);
    abandoned.deinit();
    abandoned.deinit();
    try std.testing.expectEqual(@as(usize, 2), state.closes);
    try std.testing.expectEqual(@as(usize, 3), state.releases);
}

test "whatwg.algorithm_blocks.async-sequence-to-js closes an abandoned async sequence exactly once" {
    const State = struct { closes: usize = 0, releases: usize = 0, marker: u8 = 0 };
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
        fn getAsyncIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn close(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closes += 1;
            return .{ .status = .closed, .resolution = .{ .promise = .{ .handle = @ptrCast(&state.marker) }, .release = release } };
        }
        fn release(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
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
        .getAsyncIterator = Mock.getAsyncIterator,
        .asyncIteratorClose = Mock.close,
    };
    var sequence = try AsyncSequence.init(&adapter, .{ .handle = @ptrCast(&state.marker) });
    sequence.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.closes);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "whatwg.algorithm_blocks.nullable-to-js and whatwg.js_type_mapping_sections.js-nullable-type destroy owned values once" {
    const State = struct { destroyed: usize = 0, kind: runtime.ValueKind = .number };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).kind;
        }
        fn destroy(userdata: *const runtime.Adapter, _: *i32, _: std.mem.Allocator) void {
            (@as(*State, @ptrCast(@alignCast(userdata.userdata)))).destroyed += 1;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = struct {
            fn call(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                return 0;
            }
        }.call,
        .toStringUtf16 = struct {
            fn call(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
                return &.{};
            }
        }.call,
        .get = struct {
            fn call(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
        }.call,
        .call = struct {
            fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
        }.call,
    };
    const convert = struct {
        fn call(_: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            return 9;
        }
    }.call;
    var result = try nullableValue(i32, &adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, convert);
    destroyNullable(i32, &adapter, &result, std.testing.allocator, Mock.destroy);
    destroyNullable(i32, &adapter, &result, std.testing.allocator, Mock.destroy);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
}

test "whatwg.algorithm_blocks.js-to-buffer-source and whatwg.algorithm_blocks.buffer-source-to-js reject malformed capability results" {
    const State = struct { releases: usize = 0, bytes: [1]u8 = .{1} };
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
        fn buffer(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .kind = .array_buffer_view, .bytes = state.bytes[0..], .byte_length = 2, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const runtime.BufferSource) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .bufferSource = Mock.buffer };
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    const unsupported = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    try std.testing.expectError(error.Unsupported, bufferSourceValue(&unsupported, .{ .handle = @ptrCast(&state) }));
}

test "buffer source policy rejects detached and shared storage before ownership escapes" {
    const State = struct { releases: usize = 0, mode: u8 = 0, bytes: [1]u8 = .{1} };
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
        fn buffer(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{
                .kind = .array_buffer,
                .bytes = if (state.mode == 1) &.{} else state.bytes[0..],
                .byte_length = if (state.mode == 1) 0 else state.bytes.len,
                .detached = state.mode == 1,
                .shared = state.mode == 2,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, _: *const runtime.BufferSource) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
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
        .bufferSource = Mock.buffer,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };
    state.mode = 1;
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, value));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, value, .{ .allow_detached = true }));
    try std.testing.expectEqual(@as(usize, 2), state.releases);
    state.mode = 2;
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, value));
    try std.testing.expectEqual(@as(usize, 3), state.releases);
    var shared = try bufferSourceValueWithPolicy(&adapter, value, .{ .allow_shared = true });
    defer shared.deinit();
    try std.testing.expect(shared.source.shared);
    try std.testing.expectEqual(@as(usize, 3), state.releases);
}

test "whatwg.algorithm_blocks.js-to-promise and whatwg.algorithm_blocks.js-to-buffer-source release owned results exactly once" {
    const State = struct {
        promise_releases: usize = 0,
        buffer_releases: usize = 0,
        bytes: [2]u8 = .{ 0xaa, 0xbb },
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
        fn promise(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.PromiseResolution {
            return .{ .promise = value, .release = releasePromise };
        }
        fn buffer(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .kind = .array_buffer, .bytes = state.bytes[0..], .byte_length = state.bytes.len, .lifetime = .owned, .release = releaseBuffer };
        }
        fn releasePromise(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).promise_releases += 1;
        }
        fn releaseBuffer(userdata: *anyopaque, _: *const runtime.BufferSource) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).buffer_releases += 1;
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
        .promiseResolve = Mock.promise,
        .bufferSource = Mock.buffer,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state.marker) };

    var promise = try promiseValue(&adapter, value);
    promise.deinit();
    promise.deinit();
    var buffer = try bufferSourceValue(&adapter, value);
    buffer.deinit();
    buffer.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.promise_releases);
    try std.testing.expectEqual(@as(usize, 1), state.buffer_releases);
}

test "whatwg.algorithm_blocks.async-sequence-to-js preserves close exception identity and never retries" {
    const State = struct { closes: usize = 0, marker: u8 = 0 };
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
        fn getAsyncIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.PromiseResolution {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.AsyncIteratorCloseResult {
            (@as(*State, @ptrCast(@alignCast(userdata)))).closes += 1;
            return error.Exception;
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
        .getAsyncIterator = Mock.getAsyncIterator,
        .asyncIteratorNext = Mock.next,
        .asyncIteratorClose = Mock.close,
    };
    var sequence = try AsyncSequence.init(&adapter, .{ .handle = @ptrCast(&state.marker) });
    try std.testing.expectError(error.Exception, sequence.close(.abrupt));
    try std.testing.expectEqual(@as(usize, 1), state.closes);
    try std.testing.expectError(error.TypeError, sequence.next());
    sequence.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.closes);
}

test "whatwg.js_type_mapping_sections.js-union and whatwg.algorithm_blocks.js-to-union do not retry a failed selected branch" {
    const State = struct { matches: usize = 0, conversions: usize = 0, marker: u8 = 0 };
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
        fn matches(userdata: *const runtime.Adapter, _: runtime.Value) ConversionError!bool {
            (@as(*State, @ptrCast(@alignCast(userdata.userdata)))).matches += 1;
            return true;
        }
        fn convert(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            (@as(*State, @ptrCast(@alignCast(userdata.userdata)))).conversions += 1;
            return error.Exception;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const branches = [_]UnionBranch(i32){ .{ .matches = Mock.matches, .convert = Mock.convert }, .{ .matches = Mock.matches, .convert = Mock.convert } };
    try std.testing.expectError(error.Exception, unionValue(i32, &adapter, .{ .handle = @ptrCast(&state.marker) }, std.testing.allocator, &branches));
    try std.testing.expectEqual(@as(usize, 1), state.matches);
    try std.testing.expectEqual(@as(usize, 1), state.conversions);
}

test "whatwg.algorithm_blocks.record-to-js releases snapshot and converted keys when value conversion fails" {
    const State = struct { gets: usize = 0, releases: usize = 0, destroyed_keys: usize = 0, marker: u8 = 0 };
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
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) ConversionError!RecordKeySnapshot {
            return .{ .keys = &.{ "first", "second" }, .context = userdata, .release = release };
        }
        fn release(context: *anyopaque, _: std.mem.Allocator) ConversionError!void {
            (@as(*State, @ptrCast(@alignCast(context)))).releases += 1;
        }
        fn convertKey(_: *const runtime.Adapter, key: runtime.PropertyKey, allocator: std.mem.Allocator) ConversionError![]u8 {
            return allocator.dupe(u8, key);
        }
        fn equal(left: *const []u8, right: *const []u8) bool {
            return std.mem.eql(u8, left.*, right.*);
        }
        fn value(userdata: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) ConversionError!i32 {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.gets += 1;
            if (state.gets == 2) return error.Exception;
            return 1;
        }
        fn destroyKey(userdata: *const runtime.Adapter, key: *[]u8, allocator: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(userdata.userdata));
            state.destroyed_keys += 1;
            allocator.free(key.*);
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerate = Mock.enumerate };
    try std.testing.expectError(error.Exception, recordValueWithDestroy([]u8, i32, std.testing.allocator, &record_adapter, .{ .handle = @ptrCast(&state.marker) }, Mock.convertKey, Mock.equal, Mock.value, 4, Mock.destroyKey, null));
    try std.testing.expectEqual(@as(usize, 2), state.gets);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 2), state.destroyed_keys);
}

const NormativeConversionFixture = struct {
    number_value: f64 = 0,
    kind: runtime.ValueKind = .object,
    source: runtime.BufferSource = .{ .kind = .array_buffer, .bytes = &.{}, .byte_length = 0 },
    source_releases: usize = 0,

    fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        return (@as(*NormativeConversionFixture, @ptrCast(@alignCast(userdata)))).kind;
    }

    fn number(userdata: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        return (@as(*NormativeConversionFixture, @ptrCast(@alignCast(userdata)))).number_value;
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

    fn bufferSource(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.BufferSource {
        return (@as(*NormativeConversionFixture, @ptrCast(@alignCast(userdata)))).source;
    }

    fn releaseSource(userdata: *anyopaque, _: *const runtime.BufferSource) void {
        (@as(*NormativeConversionFixture, @ptrCast(@alignCast(userdata)))).source_releases += 1;
    }

    fn adapter(state: *NormativeConversionFixture) runtime.Adapter {
        return .{
            .userdata = @ptrCast(state),
            .typeOf = typeOf,
            .toNumber = number,
            .toStringUtf16 = string,
            .get = get,
            .call = call,
            .bufferSource = bufferSource,
        };
    }
};

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L6974 #L6985 IntegerPart and ConvertToInt preserve integer conversion without floating remainder" {
    try std.testing.expectEqual(@as(i16, -32768), integer(i16, 32768, .modulo));
    try std.testing.expectEqual(@as(u16, 65535), integer(u16, -1, .modulo));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L6985 ConvertToInt applies clamp and enforce-range boundaries" {
    try std.testing.expectEqual(@as(i8, 127), integer(i8, 127.5, .clamp));
    try std.testing.expectEqual(@as(i8, -128), integer(i8, -127.5, .clamp));
    try std.testing.expectError(error.TypeError, integer(i8, 128, .enforce_range));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9211 validates SharedArrayBuffer policy before ownership transfer" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2, 3 };
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_length = bytes.len, .shared = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{}));
    var allowed = try bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_shared = true });
    allowed.deinit();
    try std.testing.expectEqual(@as(usize, 2), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9229 accepts a bounded DataView byte range" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 0, 1, 2, 3, 4, 5 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[1..4], .byte_offset = 1, .byte_length = 3, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(@as(usize, 1), result.source.byte_offset);
    try std.testing.expectEqual(@as(usize, 3), result.source.byte_length);
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9249 accepts typed-array views through the host range contract" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 8, 9, 10, 11 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = bytes.len, .lifetime = .engine_managed, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9293 rejects detached storage even when detached policy is requested" {
    var state = NormativeConversionFixture{};
    state.source = .{ .kind = .array_buffer, .bytes = &.{}, .byte_length = 0, .detached = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_detached = true }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9306 releases malformed byte-length results" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = 1, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9319 rejects an ArrayBuffer with a view offset" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2 };
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_offset = 1, .byte_length = 2, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9335 rejects byte-range arithmetic overflow" {
    const source = runtime.BufferSource{ .kind = .array_buffer_view, .bytes = &.{}, .byte_offset = std.math.maxInt(usize), .byte_length = 1 };
    try std.testing.expectError(error.TypeError, runtime.validateBufferSource(source));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9361 keeps detached sources byte-empty" {
    const valid = runtime.BufferSource{ .kind = .array_buffer_view, .bytes = &.{}, .byte_length = 0, .detached = true };
    try runtime.validateBufferSource(valid);
    var invalid_bytes = [_]u8{1};
    const invalid = runtime.BufferSource{ .kind = .array_buffer_view, .bytes = invalid_bytes[0..], .byte_length = 1, .detached = true };
    try std.testing.expectError(error.TypeError, runtime.validateBufferSource(invalid));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9373 releases a BufferSource exactly once" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{1};
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_length = 1, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    result.deinit();
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9387 accepts an ArrayBuffer with an exact byte range" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 3, 4, 5 };
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_length = 3, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqualSlices(u8, bytes[0..], result.source.bytes);
    result.deinit();
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9403 preserves an ArrayBufferView offset and length" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 0, 1, 2, 3, 4 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[2..4], .byte_offset = 2, .byte_length = 2, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqualSlices(u8, bytes[2..4], result.source.bytes);
    result.deinit();
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9434 routes a valid BufferSource through the unified type mapping" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 6, 7 };
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_length = 2, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var mapped = try mapValue(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .{ .buffer_source = .{} }, &.{});
    defer mapped.deinit(std.testing.allocator, &adapter);
    switch (mapped) {
        .buffer_source => |source| try std.testing.expectEqual(@as(usize, 2), source.source.byte_length),
        else => return error.TestUnexpectedResult,
    }
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9449 rejects detached BufferSource values in unified mapping" {
    var state = NormativeConversionFixture{};
    state.source = .{ .kind = .array_buffer, .bytes = &.{}, .byte_length = 0, .detached = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, mapValue(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .{ .buffer_source = .{} }, &.{}));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9460 reports an unavailable BufferSource host capability explicitly" {
    var state = NormativeConversionFixture{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = NormativeConversionFixture.typeOf, .toNumber = NormativeConversionFixture.number, .toStringUtf16 = NormativeConversionFixture.string, .get = NormativeConversionFixture.get, .call = NormativeConversionFixture.call };
    try std.testing.expectError(error.Unsupported, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8640 maps detached BufferSource state before conversion" {
    var state = NormativeConversionFixture{};
    state.source = .{ .kind = .array_buffer_view, .bytes = &.{}, .byte_length = 0, .detached = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_detached = true }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8655 unwraps a view to its shared backing policy" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2, 3 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = bytes.len, .shared = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    var allowed = try bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_shared = true });
    allowed.deinit();
    try std.testing.expectEqual(@as(usize, 2), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8668 refuses detached transfer input without retaining it" {
    var state = NormativeConversionFixture{};
    state.source = .{ .kind = .array_buffer, .bytes = &.{}, .byte_length = 0, .detached = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8680 releases a malformed transfer range before reporting failure" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = 1, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8688 preserves a valid transfer range and one-shot cleanup" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 7, 8, 9 };
    state.source = .{ .kind = .array_buffer, .bytes = bytes[0..], .byte_length = bytes.len, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqualSlices(u8, bytes[0..], result.source.bytes);
    result.deinit();
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8780 rejects resizable backing unless the type opts in" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 1, 2 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = bytes.len, .resizable = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValue(&adapter, .{ .handle = @ptrCast(&state) }));
    var allowed = try bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_resizable = true });
    allowed.deinit();
    try std.testing.expectEqual(@as(usize, 2), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8803 models AllowShared and AllowResizable as independent capabilities" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 4, 5 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = bytes.len, .shared = true, .resizable = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_shared = true }));
    try std.testing.expectError(error.TypeError, bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_resizable = true }));
    var allowed = try bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_shared = true, .allow_resizable = true });
    allowed.deinit();
    try std.testing.expectEqual(@as(usize, 3), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8829 accepts a shared resizable view only with both permissions" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 6, 7, 8 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[0..], .byte_length = bytes.len, .shared = true, .resizable = true, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var result = try bufferSourceValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, .{ .allow_shared = true, .allow_resizable = true });
    try std.testing.expect(result.source.shared);
    try std.testing.expect(result.source.resizable);
    result.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.source_releases);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8857 applies Clamp to the complete octet range" {
    try std.testing.expectEqual(@as(u8, 0), integer(u8, -1, .clamp));
    try std.testing.expectEqual(@as(u8, 255), integer(u8, 257, .clamp));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8884 keeps modulo and Clamp behavior distinct" {
    try std.testing.expectEqual(@as(u8, 255), integer(u8, -1, .modulo));
    try std.testing.expectEqual(@as(u8, 1), integer(u8, 257, .modulo));
    try std.testing.expectEqual(@as(u8, 0), integer(u8, -1, .clamp));
    try std.testing.expectEqual(@as(u8, 255), integer(u8, 257, .clamp));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9475 keeps BufferSource view identity and byte ownership explicit" {
    var state = NormativeConversionFixture{};
    var bytes = [_]u8{ 9, 10, 11, 12 };
    state.source = .{ .kind = .array_buffer_view, .bytes = bytes[1..3], .byte_offset = 1, .byte_length = 2, .release = NormativeConversionFixture.releaseSource };
    const adapter = NormativeConversionFixture.adapter(&state);
    var mapped = try mapValue(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .{ .buffer_source = .{} }, &.{});
    defer mapped.deinit(std.testing.allocator, &adapter);
    switch (mapped) {
        .buffer_source => |source| {
            try std.testing.expectEqual(@as(usize, 1), source.source.byte_offset);
            try std.testing.expectEqual(@as(usize, 2), source.source.byte_length);
            try std.testing.expectEqual(@intFromPtr(bytes[1..3].ptr), @intFromPtr(source.source.bytes.ptr));
        },
        else => return error.TestUnexpectedResult,
    }
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12377 converts an attribute after security and keeps its property result alive" {
    const State = struct {
        object: runtime.Value,
        raw: runtime.Value,
        security_calls: usize = 0,
        releases: usize = 0,
        live: bool = false,
        saw_live: bool = false,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const s = state(userdata);
            return if (value.handle == s.raw.handle) .number else .object;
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
        fn getProperty(userdata: *anyopaque, _: runtime.Value, _: runtime.OwnPropertyKey) runtime.Error!runtime.PropertyResult {
            const s = state(userdata);
            s.live = true;
            return .{ .value = s.raw, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const runtime.PropertyResult) void {
            const s = state(userdata);
            s.live = false;
            s.releases += 1;
        }
        fn security(userdata: *anyopaque, _: runtime.Value, _: runtime.PropertyKey, operation: runtime.SecurityOperation) runtime.Error!void {
            const s = state(userdata);
            if (operation != .getter) return error.TypeError;
            s.security_calls += 1;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const s: *State = @ptrCast(@alignCast(adapter.userdata));
            s.saw_live = s.live;
            return 7;
        }
    };

    var markers: [2]u8 = .{ 0, 1 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .raw = .{ .handle = @ptrCast(&markers[1]) },
    };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.getProperty,
        .securityCheck = Host.security,
        .call = Host.call,
    };
    const attribute = runtime.AttributeDescriptor{ .key = .{ .string = "value" }, .security_identifier = "value" };
    try std.testing.expectEqual(@as(u8, 7), try getAttributeValue(u8, std.testing.allocator, &adapter, state.object, attribute, Host.convert));
    try std.testing.expectEqual(@as(usize, 1), state.security_calls);
    try std.testing.expect(state.saw_live);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expect(!state.live);
}
