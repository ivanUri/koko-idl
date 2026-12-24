//! Executable native binding ABI for one generated WebIDL interface slice.
//!
//! This module deliberately owns neither a JavaScript object model nor a
//! browser runtime. A host supplies the opaque-value inspection and conversion
//! callbacks; native constructor/method/attribute callbacks receive converted
//! values and return explicit native results. The dispatch functions below are
//! the executable lifetime and error-propagation boundary that generated code
//! can call without importing V8 or koko-core.

const std = @import("std");
const bigint = @import("bigint.zig");
const runtime = @import("runtime.zig");

pub const Error = error{
    TypeError,
    RangeError,
    Exception,
    JsException,
    OutOfMemory,
    Unsupported,
    InvalidBinding,
};

pub const Value = struct {
    handle: *anyopaque,
};

pub const ValueKind = enum {
    undefined,
    null,
    boolean,
    number,
    bigint,
    string,
    object,
    function,
    symbol,
};

/// The small conversion vocabulary used by this first executable slice. A
/// generated binding may add more kinds later, but every kind must still have
/// an explicit host conversion callback and a native representation.
pub const ConversionKind = enum {
    any,
    undefined,
    null,
    object,
    boolean,
    byte,
    octet,
    short,
    unsigned_short,
    long,
    unsigned_long,
    long_long,
    unsigned_long_long,
    float,
    unrestricted_float,
    double,
    unrestricted_double,
    bigint,
    dom_string,
    usv_string,
    byte_string,
    symbol,
    array_buffer,
    shared_array_buffer,
    data_view,
    array_buffer_view,
    buffer_source,
    int8_array,
    uint8_array,
    uint8_clamped_array,
    int16_array,
    uint16_array,
    int32_array,
    uint32_array,
    float16_array,
    float32_array,
    float64_array,
    bigint64_array,
    biguint64_array,
    sequence,
    frozen_array,
    observable_array,
    record,
    union_type,
    dictionary,
    enumeration,
    interface,
    callback_function,
    callback_interface,
    promise,
    void,
};

/// Conversion policy resolved by semantic analysis and carried across the
/// generated binding boundary. The host owns the actual Web IDL algorithm;
/// these tags prevent a binding from silently changing the requested mode.
pub const NumericPolicy = enum {
    modulo,
    clamp,
    enforce_range,
};

pub const StringPolicy = enum {
    normal,
    legacy_null_to_empty,
};

pub const ExtendedAttribute = struct {
    name: []const u8,
    value: ?[]const u8 = null,
    arguments: []const []const u8 = &.{},
};

/// Canonical recursive type metadata shared by generated binding descriptors
/// and host conversion hooks. `arguments` preserves generic and union
/// structure in source order; `name`, `reference`, and `id` retain named and
/// typedef identity without forcing the host to reverse-engineer a
/// ConversionKind.
pub const TypeFieldDescriptor = struct {
    name: []const u8,
    type_descriptor: TypeDescriptor,
    required: bool = false,
    default_value: ?[]const u8 = null,
    extended_attributes: []const ExtendedAttribute = &.{},
};

pub const CallbackParameterDescriptor = struct {
    name: []const u8,
    type_descriptor: TypeDescriptor,
    optional: bool = false,
    variadic: bool = false,
    default_value: ?[]const u8 = null,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    buffer_policy: BufferSourcePolicy = .{},
    extended_attributes: []const ExtendedAttribute = &.{},
};

pub const CallbackDescriptor = struct {
    name: []const u8,
    result_type: TypeDescriptor,
    parameters: []const CallbackParameterDescriptor = &.{},
    callback_interface: bool = false,
    operation: ?[]const u8 = null,
    extended_attributes: []const ExtendedAttribute = &.{},
};

pub const TypeDescriptor = struct {
    kind: ConversionKind,
    nullable: bool = false,
    /// A result may be the JavaScript `undefined` sentinel in addition to
    /// the declared type. This is distinct from `nullable`: maplike `get()`
    /// returns `undefined` for a missing key while a stored nullable value is
    /// returned as `null`.
    allows_undefined: bool = false,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    buffer_policy: BufferSourcePolicy = .{},
    name: []const u8 = "",
    reference: ?[]const u8 = null,
    inheritance: ?[]const u8 = null,
    arguments: []const TypeDescriptor = &.{},
    fields: []const TypeFieldDescriptor = &.{},
    /// Enumeration values in declaration order; `NativeValue.enumeration`
    /// is an index into this list.
    values: []const []const u8 = &.{},
    callback_result: ?*const TypeDescriptor = null,
    callback_parameters: []const CallbackParameterDescriptor = &.{},
    extended_attributes: []const ExtendedAttribute = &.{},
    id: u64 = 0,
};

pub const BufferSourcePolicy = struct {
    allow_shared: bool = false,
    allow_resizable: bool = false,
};

pub const TypedArrayKind = enum {
    int8,
    uint8,
    uint8_clamped,
    int16,
    uint16,
    int32,
    uint32,
    float16,
    float32,
    float64,
    bigint64,
    biguint64,
};

pub const TypedArrayValue = struct {
    kind: TypedArrayKind,
    value: Value,
    bytes: []const u8 = &.{},
    byte_offset: usize = 0,
    byte_length: usize = 0,
    element_size: usize,
    shared: bool = false,
    resizable: bool = false,
    detached: bool = false,
};

pub const BufferSourceKind = enum {
    array_buffer,
    shared_array_buffer,
    data_view,
    array_buffer_view,
    buffer_source,
};

pub const BufferSourceValue = struct {
    kind: BufferSourceKind,
    value: Value,
    bytes: []const u8 = &.{},
    byte_offset: usize = 0,
    byte_length: usize = 0,
    shared: bool = false,
    resizable: bool = false,
    detached: bool = false,
};

pub const BigInt = bigint.BigInt;
pub const Lifetime = runtime.Lifetime;
pub const ArgumentPresence = enum { explicit, omitted, defaulted };

/// Composite native payloads are structured values. Engine-owned handles
/// remain explicit Value fields for interfaces/callbacks/promises; known
/// sequence, record, dictionary, and union data must not be erased into an
/// object-shaped opaque value.
pub const SequenceValue = struct {
    elements: []const NativeValue,
    allocator: ?std.mem.Allocator = null,
};

pub const RecordEntry = struct {
    key: NativeValue,
    value: NativeValue,
};

pub const RecordValue = struct {
    entries: []const RecordEntry,
    allocator: ?std.mem.Allocator = null,
};

pub const DictionaryField = struct {
    name: []const u8,
    value: NativeValue,
    present: bool = true,
};

pub const DictionaryValue = struct {
    fields: []const DictionaryField,
    allocator: ?std.mem.Allocator = null,
};

pub const UnionValue = struct {
    branch: usize,
    /// A pointer breaks the direct NativeValue -> UnionValue -> NativeValue
    /// size cycle. The payload is still a full NativeValue; when `allocator`
    /// is present this union owns the allocation and releases it after the
    /// nested value has been destroyed. A null allocator leaves pointer
    /// storage host-owned while the nested NativeValue remains releasable.
    value: ?*NativeValue,
    allocator: ?std.mem.Allocator = null,
};

pub const CallbackValue = struct {
    value: Value,
};

pub const NativeValue = struct {
    kind: ConversionKind,
    /// Lifetime is explicit even for scalar values so a composite owner can
    /// distinguish borrowed engine views from allocator-backed native data.
    /// `release` remains the one-shot cleanup authority when present.
    lifetime: Lifetime = .borrowed,
    value: union(enum) {
        void,
        null,
        any_value: Value,
        object: Value,
        undefined: Value,
        symbol: Value,
        boolean: bool,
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
        dom_string: []const u16,
        usv_string: []const u16,
        byte_string: []const u8,
        opaque_value: Value,
        sequence: SequenceValue,
        frozen_array: SequenceValue,
        observable_array: SequenceValue,
        record: RecordValue,
        union_type: UnionValue,
        dictionary: DictionaryValue,
        callback_function: CallbackValue,
        callback_interface: CallbackValue,
        interface: CallbackValue,
        enumeration: usize,
        promise: Value,
        typed_array: TypedArrayValue,
        buffer_source: BufferSourceValue,
    },
    /// False means the descriptor slot was omitted by the caller. It is kept
    /// distinct from an explicit undefined or null value.
    present: bool = true,
    /// Presence is kept separately from the converted payload. In particular,
    /// an omitted optional argument, an explicit `undefined`, and a value
    /// produced from an IDL default must not collapse to the same ABI state.
    presence: ArgumentPresence = .explicit,
    /// Original borrowed argument when a host conversion wants to apply an
    /// IDL default based on an explicit `undefined` input.
    source: ?Value = null,
    /// The producer supplies cleanup for host/engine resources not represented
    /// by the structural payload fields below. The binding calls it at most
    /// once; nested values and allocator-owned composite storage are always
    /// released by this ABI before the root callback runs.
    /// When set, this context is used for this value's cleanup callback and
    /// for nested values that carry their own context. It lets one native
    /// result cross a host-conversion boundary without forcing both sides to
    /// share the same userdata pointer. A null value preserves the legacy
    /// caller-context contract.
    release_context: ?*anyopaque = null,
    release: ?*const fn (context: *anyopaque, value: *const NativeValue) void = null,
};

pub fn releaseNativeValue(context: *anyopaque, value: *NativeValue) void {
    const cleanup_context = value.release_context orelse context;
    const release = value.release;
    value.release_context = null;
    value.release = null;
    switch (value.value) {
        .bigint => |*owned| owned.deinit(),
        .sequence => |*sequence| releaseSequenceValue(context, sequence),
        .frozen_array => |*sequence| releaseSequenceValue(context, sequence),
        .observable_array => |*sequence| releaseSequenceValue(context, sequence),
        .record => |*record| releaseRecordValue(context, record),
        .union_type => |*union_value| releaseUnionValue(context, union_value),
        .dictionary => |*dictionary| releaseDictionaryValue(context, dictionary),
        else => {},
    }
    if (release) |cleanup| {
        cleanup(cleanup_context, value);
    }
}

fn releaseNativeValues(context: *anyopaque, values: []const NativeValue, allocator: ?std.mem.Allocator) void {
    const mutable_values = @constCast(values);
    for (mutable_values) |*item| releaseNativeValue(context, item);
    if (allocator) |owner| owner.free(mutable_values);
}

fn releaseSequenceValue(context: *anyopaque, sequence: *SequenceValue) void {
    releaseNativeValues(context, sequence.elements, sequence.allocator);
    sequence.elements = &.{};
    sequence.allocator = null;
}

fn releaseRecordValue(context: *anyopaque, record: *RecordValue) void {
    const mutable_entries = @constCast(record.entries);
    for (mutable_entries) |*entry| {
        releaseNativeValue(context, &entry.key);
        releaseNativeValue(context, &entry.value);
    }
    if (record.allocator) |owner| owner.free(mutable_entries);
    record.entries = &.{};
    record.allocator = null;
}

fn releaseDictionaryValue(context: *anyopaque, dictionary: *DictionaryValue) void {
    const mutable_fields = @constCast(dictionary.fields);
    for (mutable_fields) |*field| releaseNativeValue(context, &field.value);
    if (dictionary.allocator) |owner| owner.free(mutable_fields);
    dictionary.fields = &.{};
    dictionary.allocator = null;
}

fn releaseUnionValue(context: *anyopaque, union_value: *UnionValue) void {
    if (union_value.value) |nested| {
        releaseNativeValue(context, nested);
        if (union_value.allocator) |owner| owner.destroy(nested);
    }
    union_value.value = null;
    union_value.allocator = null;
}

pub const Parameter = struct {
    name: []const u8,
    kind: ConversionKind,
    optional: bool = false,
    nullable: bool = false,
    variadic: bool = false,
    default_value: ?[]const u8 = null,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    buffer_policy: BufferSourcePolicy = .{},
    extended_attributes: []const ExtendedAttribute = &.{},
    type_descriptor: TypeDescriptor = .{ .kind = .any },
};

/// Candidate metadata supplied to a host-side Web IDL overload resolver. The
/// resolver receives the complete parameter descriptors, including nullable,
/// optional, variadic, default and recursive type metadata, and must return
/// an index without invoking conversion or user code. Keeping this contract
/// separate from MethodDescriptor also lets it be used for constructors.
pub const OverloadCandidate = struct {
    name: []const u8,
    parameters: []const Parameter,
    static: bool = false,
};

pub const Host = struct {
    userdata: *anyopaque,
    typeOf: *const fn (userdata: *anyopaque, value: Value) Error!ValueKind,
    convert: *const fn (userdata: *anyopaque, value: Value, kind: ConversionKind) Error!NativeValue,
    /// Optional descriptor-aware conversion hook. `convert` remains the
    /// compatibility path for existing hosts; new hosts should implement this
    /// hook so range and string policies cannot be lost.
    convertDescriptor: ?*const fn (userdata: *anyopaque, value: Value, parameter: *const Parameter) Error!NativeValue = null,
    toJs: *const fn (userdata: *anyopaque, value: *const NativeValue) Error!Value,
    /// Optional descriptor-aware reverse conversion hook.
    toJsDescriptor: ?*const fn (userdata: *anyopaque, value: *const NativeValue, kind: ConversionKind, nullable: bool, numeric_policy: NumericPolicy, string_policy: StringPolicy) Error!Value = null,
    /// Preferred reverse-conversion hook with complete recursive type
    /// metadata. The flattened hook above remains source-compatible.
    toJsTypeDescriptor: ?*const fn (userdata: *anyopaque, value: *const NativeValue, descriptor: *const TypeDescriptor) Error!Value = null,
    /// Optional side-effect-free WebIDL type predicate used by overload
    /// selection. It must not perform conversion or invoke user code.
    matchType: ?*const fn (userdata: *anyopaque, value: Value, descriptor: *const TypeDescriptor) Error!?u16 = null,
    /// Preferred effective-overload resolver. The host applies the pinned
    /// WebIDL distinguishability algorithm to the supplied descriptors and
    /// returns one candidate index before any conversion occurs. Returning
    /// null is a definitive no-match/ambiguity result; the binding does not
    /// retry with a second algorithm. A null hook preserves the legacy
    /// descriptor/rank fallback below.
    resolveOverload: ?*const fn (userdata: *anyopaque, arguments: []const Value, candidates: []const OverloadCandidate, constructor: bool) Error!?usize = null,
    /// Optional receiver brand predicate for generated interface members.
    /// Legacy descriptors use the default plain-object receiver contract.
    isInstanceOf: ?*const fn (userdata: *anyopaque, value: Value, descriptor: *const TypeDescriptor) Error!bool = null,
    /// Host-owned callback dispatch. The host performs callability,
    /// callback-interface operation lookup, argument conversion and Promise
    /// adoption; the ABI preserves the descriptor and original error identity.
    invokeCallback: ?*const fn (userdata: *anyopaque, callback: Value, this_value: Value, descriptor: *const CallbackDescriptor, arguments: []const Value) Error!Value = null,
    /// Typed-array identity cannot be inferred from the generic object kind.
    /// A Uint8Array binding must opt into this host capability explicitly.
    isUint8Array: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    isTypedArray: ?*const fn (userdata: *anyopaque, value: *const TypedArrayValue, expected: ConversionKind) Error!bool = null,
    /// BufferSource identity cannot be inferred from the generic object kind.
    /// Hosts must provide this capability for returned ArrayBuffer/View values.
    isBufferSource: ?*const fn (userdata: *anyopaque, value: *const BufferSourceValue, expected: ConversionKind) Error!bool = null,
    /// Optional host sentinel used for explicit undefined/default handling.
    undefinedValue: ?*const fn (userdata: *anyopaque) Error!Value = null,
    /// Default literals are resolved by the host after semantic validation;
    /// this callback prevents the ABI from inventing a coercion policy.
    convertDefault: ?*const fn (userdata: *anyopaque, literal: []const u8, kind: ConversionKind) Error!NativeValue = null,
    convertDefaultDescriptor: ?*const fn (userdata: *anyopaque, literal: []const u8, parameter: *const Parameter) Error!NativeValue = null,
    /// The host may turn a returned binding error into its engine exception
    /// object. The original Zig error is still returned unchanged.
    reportError: ?*const fn (userdata: *anyopaque, error_code: Error) void = null,
};

pub const NativeConstructor = *const fn (userdata: *anyopaque, arguments: []const NativeValue) Error!NativeValue;
pub const NativeMethod = *const fn (userdata: *anyopaque, receiver: Value, arguments: []const NativeValue) Error!NativeValue;
pub const NativeGetter = *const fn (userdata: *anyopaque, receiver: Value) Error!NativeValue;
pub const NativeSetter = *const fn (userdata: *anyopaque, receiver: Value, value: *const NativeValue) Error!void;

pub const ConstructorDescriptor = struct {
    name: []const u8,
    parameters: []const Parameter,
    result_type: TypeDescriptor = .{ .kind = .object },
    extended_attributes: []const ExtendedAttribute = &.{},
    invoke: NativeConstructor,
};

pub const MethodDescriptor = struct {
    name: []const u8,
    parameters: []const Parameter,
    return_kind: ConversionKind,
    static: bool = false,
    special: ?[]const u8 = null,
    stringifier: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    return_nullable: bool = false,
    return_numeric_policy: NumericPolicy = .modulo,
    return_string_policy: StringPolicy = .normal,
    return_buffer_policy: BufferSourcePolicy = .{},
    result_type: TypeDescriptor = .{ .kind = .undefined },
    receiver_type: TypeDescriptor = .{ .kind = .object },
    invoke: NativeMethod,
};

pub const AttributeDescriptor = struct {
    name: []const u8,
    kind: ConversionKind,
    static: bool = false,
    stringifier: bool = false,
    readonly: bool = false,
    nullable: bool = false,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    buffer_policy: BufferSourcePolicy = .{},
    extended_attributes: []const ExtendedAttribute = &.{},
    type_descriptor: TypeDescriptor = .{ .kind = .any },
    receiver_type: TypeDescriptor = .{ .kind = .object },
    get: NativeGetter,
    set: ?NativeSetter = null,
};

pub const ConstantDescriptor = struct {
    name: []const u8,
    kind: ConversionKind,
    nullable: bool = false,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    buffer_policy: BufferSourcePolicy = .{},
    extended_attributes: []const ExtendedAttribute = &.{},
    type_descriptor: TypeDescriptor = .{ .kind = .any },
    get: NativeGetter,
};

pub const Binding = struct {
    host: *const Host,
    native_userdata: *anyopaque,
    allocator: std.mem.Allocator,
    constructor: ?ConstructorDescriptor = null,
    constructors: []const ConstructorDescriptor = &.{},
    method: ?MethodDescriptor = null,
    /// An overload set is host-owned and must outlive this binding. The
    /// runtime selects by Web IDL's required/optional arity boundary before
    /// conversion, then rejects an indistinguishable set instead of trying a
    /// second conversion with observable side effects.
    methods: []const MethodDescriptor = &.{},
    attribute: ?AttributeDescriptor = null,
    constant: ?ConstantDescriptor = null,

    pub fn invokeConstructor(self: *const Binding, arguments: []const Value) Error!Value {
        const descriptor = if (self.constructor) |constructor| constructor else if (self.constructors.len != 0)
            try self.selectConstructor(arguments)
        else
            return self.fail(error.Unsupported);
        var converted = try self.convertArguments(arguments, descriptor.parameters);
        defer self.releaseArguments(&converted);

        var result = descriptor.invoke(self.native_userdata, converted) catch |err| return self.fail(err);
        return self.finishResult(&result, .object, false, .modulo, .normal, .{}, &descriptor.result_type);
    }

    pub fn invokeMethod(self: *const Binding, receiver: Value, arguments: []const Value) Error!Value {
        const descriptor = if (self.method) |method| method else if (self.methods.len != 0)
            try self.selectMethod(arguments, false)
        else
            return self.fail(error.Unsupported);
        if (descriptor.static) return self.fail(error.Unsupported);
        return self.invokeMethodDescriptor(descriptor, receiver, arguments);
    }

    /// Invoke a static or namespace operation. The host's canonical
    /// undefined value is passed as the receiver so native callbacks retain a
    /// single ABI while still observing the WebIDL static receiver contract.
    pub fn invokeStaticMethod(self: *const Binding, arguments: []const Value) Error!Value {
        const descriptor = if (self.method) |method| method else if (self.methods.len != 0)
            try self.selectMethod(arguments, true)
        else
            return self.fail(error.Unsupported);
        if (!descriptor.static) return self.fail(error.Unsupported);
        const receiver = self.host.undefinedValue orelse return self.fail(error.Unsupported);
        const static_receiver = receiver(self.host.userdata) catch |err| return self.fail(err);
        return self.invokeMethodDescriptor(descriptor, static_receiver, arguments);
    }

    pub fn invokeCallback(self: *const Binding, callback: Value, this_value: Value, descriptor: *const CallbackDescriptor, arguments: []const Value) Error!Value {
        validateCallbackDescriptor(descriptor) catch |err| return self.fail(err);
        if (!callbackArityMatches(arguments.len, descriptor.parameters)) return self.fail(error.TypeError);
        const invoke = self.host.invokeCallback orelse return self.fail(error.Unsupported);
        return invoke(self.host.userdata, callback, this_value, descriptor, arguments) catch |err| return self.fail(err);
    }

    fn invokeMethodDescriptor(self: *const Binding, descriptor: MethodDescriptor, receiver: Value, arguments: []const Value) Error!Value {
        if (!descriptor.static) try self.requireReceiver(receiver, &descriptor.receiver_type);
        var converted = try self.convertArguments(arguments, descriptor.parameters);
        defer self.releaseArguments(&converted);

        var result = descriptor.invoke(self.native_userdata, receiver, converted) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.return_kind, descriptor.return_nullable, descriptor.return_numeric_policy, descriptor.return_string_policy, descriptor.return_buffer_policy, &descriptor.result_type);
    }

    fn selectMethod(self: *const Binding, arguments: []const Value, static: bool) Error!MethodDescriptor {
        if (self.host.resolveOverload) |resolve| {
            const candidates = self.allocator.alloc(OverloadCandidate, self.methods.len) catch |err| return self.fail(err);
            defer self.allocator.free(candidates);
            for (self.methods, candidates) |method, *candidate| {
                candidate.* = .{ .name = method.name, .parameters = method.parameters, .static = method.static };
            }
            const selected_index = resolve(self.host.userdata, arguments, candidates, false) catch |err| return self.fail(err);
            const index = selected_index orelse return self.fail(error.TypeError);
            if (index >= self.methods.len) return self.fail(error.InvalidBinding);
            const selected = self.methods[index];
            if (selected.static != static) return self.fail(error.InvalidBinding);
            validateParameters(selected.parameters) catch |err| return self.fail(err);
            if (!arityMatches(arguments.len, selected.parameters)) return self.fail(error.TypeError);
            return selected;
        }
        var selected: ?MethodDescriptor = null;
        var ambiguous = false;
        for (self.methods) |candidate| {
            if (candidate.static != static) continue;
            validateParameters(candidate.parameters) catch |err| return self.fail(err);
            if (!arityMatches(arguments.len, candidate.parameters)) continue;
            if (!(self.parametersMatch(arguments, candidate.parameters) catch |err| return self.fail(err))) continue;
            if (selected == null) {
                selected = candidate;
                ambiguous = false;
                continue;
            }
            switch (self.compareParameters(arguments, candidate.parameters, selected.?.parameters) catch |err| return self.fail(err)) {
                .left => {
                    selected = candidate;
                    ambiguous = false;
                },
                .right => {},
                .equal => ambiguous = true,
            }
        }
        if (ambiguous) return self.fail(error.TypeError);
        return selected orelse self.fail(error.TypeError);
    }

    fn selectConstructor(self: *const Binding, arguments: []const Value) Error!ConstructorDescriptor {
        if (self.host.resolveOverload) |resolve| {
            const candidates = self.allocator.alloc(OverloadCandidate, self.constructors.len) catch |err| return self.fail(err);
            defer self.allocator.free(candidates);
            for (self.constructors, candidates) |constructor, *candidate| {
                candidate.* = .{ .name = constructor.name, .parameters = constructor.parameters };
            }
            const selected_index = resolve(self.host.userdata, arguments, candidates, true) catch |err| return self.fail(err);
            const index = selected_index orelse return self.fail(error.TypeError);
            if (index >= self.constructors.len) return self.fail(error.InvalidBinding);
            const selected = self.constructors[index];
            validateParameters(selected.parameters) catch |err| return self.fail(err);
            if (!arityMatches(arguments.len, selected.parameters)) return self.fail(error.TypeError);
            return selected;
        }
        var selected: ?ConstructorDescriptor = null;
        var ambiguous = false;
        for (self.constructors) |candidate| {
            validateParameters(candidate.parameters) catch |err| return self.fail(err);
            if (!arityMatches(arguments.len, candidate.parameters)) continue;
            if (!(self.parametersMatch(arguments, candidate.parameters) catch |err| return self.fail(err))) continue;
            if (selected == null) {
                selected = candidate;
                ambiguous = false;
                continue;
            }
            switch (self.compareParameters(arguments, candidate.parameters, selected.?.parameters) catch |err| return self.fail(err)) {
                .left => {
                    selected = candidate;
                    ambiguous = false;
                },
                .right => {},
                .equal => ambiguous = true,
            }
        }
        if (ambiguous) return self.fail(error.TypeError);
        return selected orelse self.fail(error.TypeError);
    }

    const ParameterOrder = enum { left, right, equal };

    fn parametersMatch(self: *const Binding, arguments: []const Value, parameters: []const Parameter) Error!bool {
        const count = if (parameters.len != 0 and parameters[parameters.len - 1].variadic)
            arguments.len
        else
            @min(arguments.len, parameters.len);
        for (arguments[0..count], 0..) |argument, index| {
            const parameter = parameters[if (index < parameters.len) index else parameters.len - 1];
            if ((self.matchParameter(argument, parameter) catch |err| return self.fail(err)) == null) return false;
        }
        return true;
    }

    fn compareParameters(self: *const Binding, arguments: []const Value, left: []const Parameter, right: []const Parameter) Error!ParameterOrder {
        const count = @min(arguments.len, @min(left.len, right.len));
        for (arguments[0..count], 0..) |argument, index| {
            const left_parameter = left[if (index < left.len) index else left.len - 1];
            const right_parameter = right[if (index < right.len) index else right.len - 1];
            const left_rank = (self.matchParameter(argument, left_parameter) catch |err| return self.fail(err)) orelse 0;
            const right_rank = (self.matchParameter(argument, right_parameter) catch |err| return self.fail(err)) orelse 0;
            if (left_rank > right_rank) return .left;
            if (right_rank > left_rank) return .right;
        }
        // Once the shared prefix is indistinguishable, prefer the candidate
        // that consumes more of the supplied argument list. This matters when
        // fixed-arity operations are called with extra JavaScript arguments:
        // the extras are ignored by a shorter candidate, but they still select
        // the longer effective overload when its prefix matches.
        const left_width = if (left.len != 0 and left[left.len - 1].variadic)
            arguments.len
        else
            @min(arguments.len, left.len);
        const right_width = if (right.len != 0 and right[right.len - 1].variadic)
            arguments.len
        else
            @min(arguments.len, right.len);
        if (left_width > right_width) return .left;
        if (right_width > left_width) return .right;
        return .equal;
    }

    fn matchParameter(self: *const Binding, argument: Value, parameter: Parameter) Error!?u16 {
        // A zero-value descriptor means the caller is using the pre-recursive
        // ABI. Do not ask a descriptor-aware host to treat a hand-authored
        // scalar as `any`, otherwise old overload tables lose type priority.
        if (parameter.type_descriptor.kind == .any and parameter.kind != .any) {
            const kind = self.host.typeOf(self.host.userdata, argument) catch |err| return self.fail(err);
            return matchValueKind(kind, parameter);
        }
        if (self.host.matchType) |match| {
            return match(self.host.userdata, argument, &parameter.type_descriptor) catch |err| return self.fail(err);
        }
        const kind = self.host.typeOf(self.host.userdata, argument) catch |err| return self.fail(err);
        return matchValueKind(kind, parameter);
    }

    pub fn getAttribute(self: *const Binding, receiver: Value) Error!Value {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        if (descriptor.static) return self.fail(error.Unsupported);
        try self.requireReceiver(receiver, &descriptor.receiver_type);

        var result = descriptor.get(self.native_userdata, receiver) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.kind, descriptor.nullable, descriptor.numeric_policy, descriptor.string_policy, descriptor.buffer_policy, &descriptor.type_descriptor);
    }

    pub fn getStaticAttribute(self: *const Binding) Error!Value {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        if (!descriptor.static) return self.fail(error.Unsupported);
        const receiver = self.host.undefinedValue orelse return self.fail(error.Unsupported);
        const static_receiver = receiver(self.host.userdata) catch |err| return self.fail(err);
        var result = descriptor.get(self.native_userdata, static_receiver) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.kind, descriptor.nullable, descriptor.numeric_policy, descriptor.string_policy, descriptor.buffer_policy, &descriptor.type_descriptor);
    }

    pub fn setAttribute(self: *const Binding, receiver: Value, value: Value) Error!void {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        if (descriptor.static) return self.fail(error.Unsupported);
        try self.requireReceiver(receiver, &descriptor.receiver_type);
        if (descriptor.readonly or descriptor.set == null) return self.fail(error.TypeError);

        const parameters = [_]Parameter{.{
            .name = descriptor.name,
            .kind = descriptor.kind,
            .nullable = descriptor.nullable,
            .numeric_policy = descriptor.numeric_policy,
            .string_policy = descriptor.string_policy,
            .buffer_policy = descriptor.buffer_policy,
            .type_descriptor = descriptor.type_descriptor,
        }};
        var converted = try self.convertArguments(&[_]Value{value}, &parameters);
        defer self.releaseArguments(&converted);
        descriptor.set.?(self.native_userdata, receiver, &converted[0]) catch |err| return self.fail(err);
    }

    pub fn setStaticAttribute(self: *const Binding, value: Value) Error!void {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        if (!descriptor.static) return self.fail(error.Unsupported);
        const receiver = self.host.undefinedValue orelse return self.fail(error.Unsupported);
        const static_receiver = receiver(self.host.userdata) catch |err| return self.fail(err);
        if (descriptor.readonly or descriptor.set == null) return self.fail(error.TypeError);
        const parameters = [_]Parameter{.{
            .name = descriptor.name,
            .kind = descriptor.kind,
            .nullable = descriptor.nullable,
            .numeric_policy = descriptor.numeric_policy,
            .string_policy = descriptor.string_policy,
            .buffer_policy = descriptor.buffer_policy,
            .type_descriptor = descriptor.type_descriptor,
        }};
        var converted = try self.convertArguments(&[_]Value{value}, &parameters);
        defer self.releaseArguments(&converted);
        descriptor.set.?(self.native_userdata, static_receiver, &converted[0]) catch |err| return self.fail(err);
    }

    pub fn getConstant(self: *const Binding) Error!Value {
        const descriptor = self.constant orelse return self.fail(error.Unsupported);
        const receiver = self.host.undefinedValue orelse return self.fail(error.Unsupported);
        const static_receiver = receiver(self.host.userdata) catch |err| return self.fail(err);
        var result = descriptor.get(self.native_userdata, static_receiver) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.kind, descriptor.nullable, descriptor.numeric_policy, descriptor.string_policy, descriptor.buffer_policy, &descriptor.type_descriptor);
    }

    fn fail(self: *const Binding, error_code: Error) Error {
        if (self.host.reportError) |report| report(self.host.userdata, error_code);
        return error_code;
    }

    fn requireReceiver(self: *const Binding, receiver: Value, descriptor: *const TypeDescriptor) Error!void {
        const kind = self.host.typeOf(self.host.userdata, receiver) catch |err| return self.fail(err);
        switch (kind) {
            .object, .function => {},
            else => return self.fail(error.TypeError),
        }
        if (descriptor.kind == .object and descriptor.name.len == 0) return;
        const is_instance_of = self.host.isInstanceOf orelse return self.fail(error.Unsupported);
        if (!(is_instance_of(self.host.userdata, receiver, descriptor) catch |err| return self.fail(err))) return self.fail(error.TypeError);
    }

    fn validateParameters(parameters: []const Parameter) Error!void {
        for (parameters, 0..) |parameter, index| {
            if (parameter.name.len == 0) return error.InvalidBinding;
            if (parameter.kind == .void or parameter.kind == .null) return error.InvalidBinding;
            if (parameter.variadic and (parameter.optional or index + 1 != parameters.len)) return error.InvalidBinding;
            if (parameter.default_value != null and (!parameter.optional or parameter.variadic)) return error.InvalidBinding;
        }
    }

    fn convertArguments(self: *const Binding, arguments: []const Value, parameters: []const Parameter) Error![]NativeValue {
        validateParameters(parameters) catch |err| return self.fail(err);
        if (!arityMatches(arguments.len, parameters)) return self.fail(error.TypeError);

        const output_len = if (parameters.len != 0 and parameters[parameters.len - 1].variadic)
            @max(arguments.len, parameters.len - 1)
        else
            parameters.len;
        var converted = self.allocator.alloc(NativeValue, output_len) catch |err| return self.fail(err);
        var converted_count: usize = 0;
        errdefer {
            var index = converted_count;
            while (index > 0) {
                index -= 1;
                releaseNativeValue(self.host.userdata, &converted[index]);
            }
            self.allocator.free(converted);
        }

        for (0..output_len) |index| {
            const parameter = parameters[if (index < parameters.len) index else parameters.len - 1];
            if (index >= arguments.len) {
                if (parameter.default_value) |literal| {
                    var value: NativeValue = undefined;
                    if (self.host.convertDefaultDescriptor) |convert_default| {
                        value = convert_default(self.host.userdata, literal, &parameter) catch |err| return self.fail(err);
                    } else if (self.host.convertDefault) |convert_default| {
                        value = convert_default(self.host.userdata, literal, parameter.kind) catch |err| return self.fail(err);
                    } else {
                        return self.fail(error.Unsupported);
                    }
                    if (!nativeValueMatchesParameter(value, parameter)) {
                        releaseNativeValue(self.host.userdata, &value);
                        return self.fail(error.TypeError);
                    }
                    value.present = true;
                    value.presence = .defaulted;
                    converted[index] = value;
                    converted_count += 1;
                } else {
                    converted[index] = .{ .kind = parameter.kind, .value = .null, .present = false, .presence = .omitted };
                    converted_count += 1;
                }
                continue;
            }
            const argument = arguments[index];
            // Web IDL applies an optional argument's default when the caller
            // supplies `undefined`, just as it does when the slot is omitted.
            // Inspecting the value kind is deliberately side-effect free; the
            // host conversion hook is not entered until this distinction is
            // made. Explicit null never takes this branch.
            if (parameter.default_value != null and
                (self.host.typeOf(self.host.userdata, argument) catch |err| return self.fail(err)) == .undefined)
            {
                const literal = parameter.default_value.?;
                var value: NativeValue = undefined;
                if (self.host.convertDefaultDescriptor) |convert_default| {
                    value = convert_default(self.host.userdata, literal, &parameter) catch |err| return self.fail(err);
                } else if (self.host.convertDefault) |convert_default| {
                    value = convert_default(self.host.userdata, literal, parameter.kind) catch |err| return self.fail(err);
                } else {
                    return self.fail(error.Unsupported);
                }
                if (!nativeValueMatchesParameter(value, parameter)) {
                    releaseNativeValue(self.host.userdata, &value);
                    return self.fail(error.TypeError);
                }
                value.present = true;
                value.presence = .defaulted;
                value.source = argument;
                converted[index] = value;
                converted_count += 1;
                continue;
            }
            var value: NativeValue = undefined;
            if (self.host.convertDescriptor) |convert| {
                value = convert(self.host.userdata, argument, &parameter) catch |err| return self.fail(err);
            } else {
                value = self.host.convert(self.host.userdata, argument, parameter.kind) catch |err| return self.fail(err);
            }
            value.source = argument;
            if (!nativeValueMatchesParameter(value, parameter)) {
                releaseNativeValue(self.host.userdata, &value);
                return self.fail(error.TypeError);
            }
            value.present = true;
            value.presence = .explicit;
            converted[index] = value;
            converted_count += 1;
        }
        return converted;
    }

    fn releaseArguments(self: *const Binding, arguments: *[]NativeValue) void {
        var index = arguments.len;
        while (index > 0) {
            index -= 1;
            releaseNativeValue(self.host.userdata, &arguments.*[index]);
        }
        self.allocator.free(arguments.*);
        arguments.* = &.{};
    }

    fn finishResult(self: *const Binding, result: *NativeValue, expected: ConversionKind, nullable: bool, numeric_policy: NumericPolicy, string_policy: StringPolicy, buffer_policy: BufferSourcePolicy, descriptor: *const TypeDescriptor) Error!Value {
        defer releaseNativeValue(self.native_userdata, result);
        if (!nativeValueMatchesResult(result.*, expected, nullable, buffer_policy, descriptor.*)) return self.fail(error.TypeError);
        var value: Value = undefined;
        if (self.host.toJsTypeDescriptor) |to_js| {
            value = to_js(self.host.userdata, result, descriptor) catch |err| return self.fail(err);
        } else if (self.host.toJsDescriptor) |to_js| {
            value = to_js(self.host.userdata, result, expected, nullable, numeric_policy, string_policy) catch |err| return self.fail(err);
        } else {
            value = self.host.toJs(self.host.userdata, result) catch |err| return self.fail(err);
        }
        const is_null = switch (result.value) {
            .null => true,
            else => false,
        };
        if (isTypedArrayKind(expected) and !is_null) {
            const typed = switch (result.value) {
                .typed_array => |item| item,
                else => return self.fail(error.TypeError),
            };
            if (!validTypedArrayValue(typed, expected, buffer_policy)) return self.fail(error.TypeError);
            if (self.host.isTypedArray) |is_typed_array| {
                if (!(is_typed_array(self.host.userdata, &typed, expected) catch |err| return self.fail(err))) return self.fail(error.TypeError);
            } else if (expected == .uint8_array) {
                const is_uint8_array = self.host.isUint8Array orelse return self.fail(error.Unsupported);
                if (!(is_uint8_array(self.host.userdata, value) catch |err| return self.fail(err))) return self.fail(error.TypeError);
            } else return self.fail(error.Unsupported);
        } else if (bufferSourceKindFor(expected) != null and !is_null) {
            const source = switch (result.value) {
                .buffer_source => |item| item,
                else => return self.fail(error.TypeError),
            };
            if (!validBufferSourceValue(source, expected, buffer_policy)) return self.fail(error.TypeError);
            const is_buffer_source = self.host.isBufferSource orelse return self.fail(error.Unsupported);
            if (!(is_buffer_source(self.host.userdata, &source, expected) catch |err| return self.fail(err))) return self.fail(error.TypeError);
        } else if (expected == .object and !is_null) {
            const kind = self.host.typeOf(self.host.userdata, value) catch |err| return self.fail(err);
            switch (kind) {
                .object, .function => {},
                else => return self.fail(error.TypeError),
            }
        }
        return value;
    }
};

fn typedArrayKindFor(kind: ConversionKind) ?TypedArrayKind {
    return switch (kind) {
        .int8_array => .int8,
        .uint8_array => .uint8,
        .uint8_clamped_array => .uint8_clamped,
        .int16_array => .int16,
        .uint16_array => .uint16,
        .int32_array => .int32,
        .uint32_array => .uint32,
        .float16_array => .float16,
        .float32_array => .float32,
        .float64_array => .float64,
        .bigint64_array => .bigint64,
        .biguint64_array => .biguint64,
        else => null,
    };
}

fn isTypedArrayKind(kind: ConversionKind) bool {
    return typedArrayKindFor(kind) != null;
}

fn bufferSourceKindFor(kind: ConversionKind) ?BufferSourceKind {
    return switch (kind) {
        .array_buffer => .array_buffer,
        .shared_array_buffer => .shared_array_buffer,
        .data_view => .data_view,
        .array_buffer_view => .array_buffer_view,
        .buffer_source => .buffer_source,
        else => null,
    };
}

fn validByteRange(bytes: []const u8, byte_offset: usize, byte_length: usize, detached: bool) bool {
    if (detached) return bytes.len == 0 and byte_length == 0;
    if (bytes.len != byte_length) return false;
    return byte_offset <= std.math.maxInt(usize) - byte_length;
}

fn validTypedArrayValue(value: TypedArrayValue, expected: ConversionKind, policy: BufferSourcePolicy) bool {
    const expected_kind = typedArrayKindFor(expected) orelse return false;
    if (value.kind != expected_kind) return false;
    if (!validByteRange(value.bytes, value.byte_offset, value.byte_length, value.detached)) return false;
    if (value.detached or (value.shared and !policy.allow_shared) or (value.resizable and !policy.allow_resizable)) return false;
    if (value.element_size == 0 or value.byte_length % value.element_size != 0) return false;
    if (value.byte_offset % value.element_size != 0) return false;
    return switch (value.kind) {
        .int8, .uint8, .uint8_clamped => value.element_size == 1,
        .int16, .uint16 => value.element_size == 2,
        .int32, .uint32, .float32 => value.element_size == 4,
        .float16 => value.element_size == 2,
        .float64, .bigint64, .biguint64 => value.element_size == 8,
    };
}

fn validBufferSourceValue(value: BufferSourceValue, expected: ConversionKind, policy: BufferSourcePolicy) bool {
    _ = bufferSourceKindFor(expected) orelse return false;
    const category_matches = switch (expected) {
        .array_buffer => value.kind == .array_buffer,
        .shared_array_buffer => value.kind == .shared_array_buffer,
        .data_view => value.kind == .data_view,
        .array_buffer_view => value.kind == .array_buffer_view,
        // BufferSource is the WebIDL union of ArrayBuffer and
        // ArrayBufferView. It must retain a concrete host category.
        .buffer_source => value.kind == .array_buffer or value.kind == .shared_array_buffer or value.kind == .array_buffer_view or value.kind == .data_view,
        else => false,
    };
    if (!category_matches) return false;
    if (!validByteRange(value.bytes, value.byte_offset, value.byte_length, value.detached)) return false;
    if (value.detached or (value.shared and !policy.allow_shared) or (value.resizable and !policy.allow_resizable)) return false;
    if (expected == .shared_array_buffer and (!value.shared or !policy.allow_shared)) return false;
    if (expected == .array_buffer and value.shared) return false;
    if (value.kind == .array_buffer and value.byte_offset != 0) return false;
    return true;
}

fn isOpaqueKind(kind: ConversionKind) bool {
    return switch (kind) {
        // Backward-compatible engine handles are valid only for values whose
        // identity is owned by the host engine. Known native composites use
        // their structured NativeValue variants below.
        .interface, .callback_function, .callback_interface => true,
        else => false,
    };
}

fn nativeValueMatches(value: NativeValue, expected: ConversionKind, nullable: bool, buffer_policy: BufferSourcePolicy) bool {
    if (value.kind != expected) return false;
    return switch (value.value) {
        .void => expected == .void,
        .null => expected == .any or nullable,
        .any_value => expected == .any,
        .object => expected == .object,
        .undefined => expected == .undefined,
        .symbol => expected == .symbol,
        .boolean => expected == .boolean,
        .byte => expected == .byte,
        .octet => expected == .octet,
        .short => expected == .short,
        .unsigned_short => expected == .unsigned_short,
        .long => expected == .long,
        .unsigned_long => expected == .unsigned_long,
        .long_long => expected == .long_long,
        .unsigned_long_long => expected == .unsigned_long_long,
        .float => expected == .float,
        .unrestricted_float => expected == .unrestricted_float,
        .double => expected == .double,
        .unrestricted_double => expected == .unrestricted_double,
        .bigint => expected == .bigint,
        .dom_string => expected == .dom_string,
        .usv_string => expected == .usv_string,
        .byte_string => expected == .byte_string,
        .opaque_value => isOpaqueKind(expected),
        .sequence => expected == .sequence,
        .frozen_array => expected == .frozen_array,
        .observable_array => expected == .observable_array,
        .record => expected == .record,
        .union_type => expected == .union_type,
        .dictionary => expected == .dictionary,
        .callback_function => expected == .callback_function,
        .callback_interface => expected == .callback_interface,
        .interface => expected == .interface,
        .enumeration => expected == .enumeration,
        .promise => expected == .promise,
        .typed_array => |typed_array| validTypedArrayValue(typed_array, expected, buffer_policy),
        .buffer_source => |buffer_source| validBufferSourceValue(buffer_source, expected, buffer_policy),
    };
}

fn nativeValueMatchesParameter(value: NativeValue, parameter: Parameter) bool {
    // Hand-authored ABI descriptors from existing hosts predate the recursive
    // field. Preserve that ABI while generated descriptors opt into the
    // structural checks below.
    if (parameter.type_descriptor.kind == .any and parameter.kind != .any) {
        return nativeValueMatches(value, parameter.kind, parameter.nullable, parameter.buffer_policy);
    }
    return nativeValueMatchesDescriptor(value, parameter.kind, parameter.nullable, parameter.buffer_policy, parameter.type_descriptor);
}

fn nativeValueMatchesResult(value: NativeValue, expected: ConversionKind, nullable: bool, buffer_policy: BufferSourcePolicy, descriptor: TypeDescriptor) bool {
    // Constructor/method descriptors created by older hosts have no recursive
    // result metadata. A constructor's native ABI result is also `.object`
    // while its descriptor can identify the concrete interface, so the
    // flattened expected kind remains the authoritative top-level check.
    if ((descriptor.kind == .undefined and expected != .undefined) or (descriptor.kind == .object and expected == .object and descriptor.name.len == 0)) {
        return nativeValueMatches(value, expected, nullable, buffer_policy);
    }
    return nativeValueMatchesDescriptor(value, expected, nullable, buffer_policy, descriptor);
}

fn nativeValueMatchesDescriptor(value: NativeValue, expected: ConversionKind, nullable: bool, buffer_policy: BufferSourcePolicy, descriptor: TypeDescriptor) bool {
    const descriptor_buffer_policy = mergeBufferSourcePolicy(buffer_policy, descriptor.buffer_policy);
    if (descriptor.allows_undefined) {
        switch (value.value) {
            .undefined => return value.kind == .undefined,
            else => {},
        }
    }
    if (!nativeValueMatches(value, expected, nullable, descriptor_buffer_policy)) return false;
    return switch (value.value) {
        .sequence, .frozen_array, .observable_array => |sequence| {
            if (descriptor.arguments.len == 0) return true;
            if (descriptor.arguments.len != 1) return false;
            for (sequence.elements) |element| {
                if (!nativeValueMatchesDescriptor(element, descriptor.arguments[0].kind, descriptor.arguments[0].nullable, descriptor_buffer_policy, descriptor.arguments[0])) return false;
            }
            return true;
        },
        .record => |record| {
            if (descriptor.arguments.len == 0) return true;
            if (descriptor.arguments.len != 2) return false;
            for (record.entries) |entry| {
                if (!nativeValueMatchesDescriptor(entry.key, descriptor.arguments[0].kind, descriptor.arguments[0].nullable, descriptor_buffer_policy, descriptor.arguments[0])) return false;
                if (!nativeValueMatchesDescriptor(entry.value, descriptor.arguments[1].kind, descriptor.arguments[1].nullable, descriptor_buffer_policy, descriptor.arguments[1])) return false;
            }
            return true;
        },
        .dictionary => |dictionary| {
            if (descriptor.fields.len == 0) return true;
            for (dictionary.fields) |field| {
                if (!field.present) continue;
                var matched: ?TypeFieldDescriptor = null;
                for (descriptor.fields) |candidate| {
                    if (std.mem.eql(u8, candidate.name, field.name)) {
                        matched = candidate;
                        break;
                    }
                }
                const candidate = matched orelse return false;
                if (!nativeValueMatchesDescriptor(field.value, candidate.type_descriptor.kind, candidate.type_descriptor.nullable, descriptor_buffer_policy, candidate.type_descriptor)) return false;
            }
            for (descriptor.fields) |candidate| {
                if (!candidate.required) continue;
                var present = false;
                for (dictionary.fields) |field| {
                    if (field.present and std.mem.eql(u8, candidate.name, field.name)) {
                        present = true;
                        break;
                    }
                }
                if (!present) return false;
            }
            return true;
        },
        .union_type => |union_value| {
            if (descriptor.arguments.len == 0) return true;
            if (union_value.branch >= descriptor.arguments.len) return false;
            const nested = union_value.value orelse return false;
            const branch = descriptor.arguments[union_value.branch];
            return nativeValueMatchesDescriptor(nested.*, branch.kind, branch.nullable, descriptor_buffer_policy, branch);
        },
        else => true,
    };
}

fn mergeBufferSourcePolicy(base: BufferSourcePolicy, nested: BufferSourcePolicy) BufferSourcePolicy {
    return .{
        .allow_shared = base.allow_shared or nested.allow_shared,
        .allow_resizable = base.allow_resizable or nested.allow_resizable,
    };
}

fn minimumArity(parameters: []const Parameter) usize {
    var minimum: usize = 0;
    for (parameters, 0..) |parameter, index| {
        if (!parameter.optional and !parameter.variadic) minimum = index + 1;
    }
    return minimum;
}

fn arityMatches(argument_count: usize, parameters: []const Parameter) bool {
    if (argument_count < minimumArity(parameters)) return false;
    if (parameters.len == 0) return true;
    // Ordinary Web IDL calls ignore arguments after the declared operation or
    // constructor parameter list. Only the minimum required arity rejects a
    // call; a trailing variadic parameter remains unbounded as before.
    return true;
}

fn callbackMinimumArity(parameters: []const CallbackParameterDescriptor) usize {
    var minimum: usize = 0;
    for (parameters, 0..) |parameter, index| {
        if (!parameter.optional and !parameter.variadic) minimum = index + 1;
    }
    return minimum;
}

fn callbackArityMatches(argument_count: usize, parameters: []const CallbackParameterDescriptor) bool {
    if (argument_count < callbackMinimumArity(parameters)) return false;
    if (parameters.len == 0) return argument_count == 0;
    if (parameters[parameters.len - 1].variadic) return true;
    return argument_count <= parameters.len;
}

fn validateCallbackDescriptor(descriptor: *const CallbackDescriptor) Error!void {
    if (descriptor.name.len == 0) return error.InvalidBinding;
    for (descriptor.parameters, 0..) |parameter, index| {
        if (parameter.name.len == 0) return error.InvalidBinding;
        if (parameter.type_descriptor.kind == .void or parameter.type_descriptor.kind == .null)
            return error.InvalidBinding;
        if (parameter.variadic and (parameter.optional or index + 1 != descriptor.parameters.len))
            return error.InvalidBinding;
        if (parameter.default_value != null and (!parameter.optional or parameter.variadic))
            return error.InvalidBinding;
    }
}

fn matchValueKind(kind: ValueKind, parameter: Parameter) ?u16 {
    if (kind == .null) return switch (parameter.kind) {
        .any => 1,
        .object, .array_buffer, .shared_array_buffer, .data_view, .array_buffer_view, .buffer_source, .int8_array, .uint8_array, .uint8_clamped_array, .int16_array, .uint16_array, .int32_array, .uint32_array, .float16_array, .float32_array, .float64_array, .bigint64_array, .biguint64_array => if (parameter.nullable) 60 else null,
        else => if (parameter.nullable) 60 else null,
    };
    return switch (parameter.kind) {
        .any => 1,
        .undefined => if (kind == .undefined) 100 else null,
        .boolean => if (kind == .boolean) 100 else null,
        .byte, .octet, .short, .unsigned_short, .long, .unsigned_long, .long_long, .unsigned_long_long, .float, .unrestricted_float, .double, .unrestricted_double => if (kind == .number) 100 else null,
        .bigint => if (kind == .bigint) 100 else null,
        .symbol => if (kind == .symbol) 100 else null,
        .object, .array_buffer, .shared_array_buffer, .data_view, .array_buffer_view, .buffer_source, .int8_array, .uint8_array, .uint8_clamped_array, .int16_array, .uint16_array, .int32_array, .uint32_array, .float16_array, .float32_array, .float64_array, .bigint64_array, .biguint64_array, .sequence, .frozen_array, .observable_array, .record, .union_type, .dictionary, .interface, .callback_interface, .promise => if (kind == .object or kind == .function) 100 else null,
        .callback_function => if (kind == .function) 100 else null,
        .enumeration => if (kind == .string) 100 else null,
        .dom_string, .usv_string, .byte_string => if (kind == .string) 100 else null,
        .void, .null => null,
    };
}

test "binding ABI executes constructor method and attribute through explicit host conversion callbacks" {
    const State = struct {
        object: Value,
        receiver: Value,
        input: Value,
        result: Value,
        undefined_value: Value,
        conversions: usize = 0,
        releases: usize = 0,
        js_conversions: usize = 0,
        calls: usize = 0,
        constructions: usize = 0,
        gets: usize = 0,
        sets: usize = 0,
        reported: usize = 0,
        last_error: ?Error = null,
        last_set: ?i32 = null,
    };

    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const current = state(userdata);
            if (same(value, current.object) or same(value, current.receiver) or same(value, current.result) or same(value, current.undefined_value)) return .object;
            return .number;
        }
        fn convert(userdata: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            const current = state(userdata);
            current.conversions += 1;
            return switch (kind) {
                .boolean => .{ .kind = .boolean, .value = .{ .boolean = true }, .release = release },
                .long => .{ .kind = .long, .value = .{ .long = 7 }, .release = release },
                .dom_string => .{ .kind = .dom_string, .value = .{ .dom_string = &.{ 99, 111, 110, 118, 101, 114, 116, 101, 100 } }, .release = release },
                .usv_string => .{ .kind = .usv_string, .value = .{ .usv_string = &.{ 99, 111, 110, 118, 101, 114, 116, 101, 100 } }, .release = release },
                .uint8_array => .{ .kind = .uint8_array, .value = .{ .typed_array = .{ .kind = .uint8, .value = current.object, .element_size = 1 } }, .release = release },
                .object => .{ .kind = .object, .value = .{ .object = current.object }, .release = release },
                .void => error.InvalidBinding,
                else => error.Unsupported,
            };
        }
        fn release(userdata: *anyopaque, _: *const NativeValue) void {
            state(userdata).releases += 1;
        }
        fn toJs(userdata: *anyopaque, value: *const NativeValue) Error!Value {
            const current = state(userdata);
            current.js_conversions += 1;
            return switch (value.value) {
                .void => current.undefined_value,
                .object => |object| object,
                else => current.result,
            };
        }
        fn report(userdata: *anyopaque, error_code: Error) void {
            const current = state(userdata);
            current.reported += 1;
            current.last_error = error_code;
        }
        fn construct(userdata: *anyopaque, arguments: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            current.constructions += 1;
            if (arguments.len != 1 or arguments[0].kind != .long) return error.TypeError;
            return .{ .kind = .object, .value = .{ .object = current.object }, .release = release };
        }
        fn method(userdata: *anyopaque, receiver: Value, arguments: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            current.calls += 1;
            if (!same(receiver, current.receiver) or arguments.len != 2) return error.TypeError;
            return .{ .kind = .long, .value = .{ .long = arguments[1].value.long }, .release = release };
        }
        fn getter(userdata: *anyopaque, receiver: Value) Error!NativeValue {
            const current = state(userdata);
            current.gets += 1;
            if (!same(receiver, current.receiver)) return error.TypeError;
            return .{ .kind = .long, .value = .{ .long = 11 }, .release = release };
        }
        fn setter(userdata: *anyopaque, receiver: Value, value: *const NativeValue) Error!void {
            const current = state(userdata);
            current.sets += 1;
            if (!same(receiver, current.receiver) or value.kind != .long) return error.TypeError;
            current.last_set = value.value.long;
        }
    };

    var markers: [5]u8 = .{ 0, 1, 2, 3, 4 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .receiver = .{ .handle = @ptrCast(&markers[1]) },
        .input = .{ .handle = @ptrCast(&markers[2]) },
        .result = .{ .handle = @ptrCast(&markers[3]) },
        .undefined_value = .{ .handle = @ptrCast(&markers[4]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .reportError = TestHost.report,
    };
    const parameters = [_]Parameter{
        .{ .name = "label", .kind = .dom_string },
        .{ .name = "count", .kind = .long, .optional = true },
    };
    const constructor_parameters = [_]Parameter{.{ .name = "count", .kind = .long }};
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .constructor = .{ .name = "Example", .parameters = &constructor_parameters, .invoke = TestHost.construct },
        .method = .{ .name = "repeat", .parameters = &parameters, .return_kind = .long, .invoke = TestHost.method },
        .attribute = .{ .name = "count", .kind = .long, .get = TestHost.getter, .set = TestHost.setter },
    };

    const constructed = try binding.invokeConstructor(&[_]Value{state.input});
    try std.testing.expect(same(constructed, state.object));
    const method_result = try binding.invokeMethod(state.receiver, &[_]Value{ state.input, state.input });
    try std.testing.expect(same(method_result, state.result));
    try std.testing.expect(same(try binding.getAttribute(state.receiver), state.result));
    try binding.setAttribute(state.receiver, state.input);
    try std.testing.expectEqual(@as(?i32, 7), state.last_set);
    try std.testing.expectEqual(@as(usize, 1), state.constructions);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 1), state.gets);
    try std.testing.expectEqual(@as(usize, 1), state.sets);
    try std.testing.expectEqual(@as(usize, 4), state.conversions);
    try std.testing.expectEqual(@as(usize, 3), state.js_conversions);
    try std.testing.expectEqual(@as(usize, 7), state.releases);
}

test "binding ABI releases converted arguments in reverse order and preserves host/native errors" {
    const State = struct {
        object: Value,
        primitive: Value,
        convert_calls: usize = 0,
        releases: usize = 0,
        native_calls: usize = 0,
        reported: usize = 0,
        last_error: ?Error = null,
        fail_conversion_at: ?usize = null,
        fail_native: bool = false,
        fail_to_js: bool = false,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).primitive)) .number else .object;
        }
        fn convert(userdata: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            const current = state(userdata);
            const index = current.convert_calls;
            current.convert_calls += 1;
            if (current.fail_conversion_at == index) return error.Exception;
            return switch (kind) {
                .boolean => .{ .kind = .boolean, .value = .{ .boolean = true }, .release = release },
                .long => .{ .kind = .long, .value = .{ .long = 1 }, .release = release },
                else => error.Unsupported,
            };
        }
        fn release(userdata: *anyopaque, _: *const NativeValue) void {
            state(userdata).releases += 1;
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            if (state(userdata).fail_to_js) return error.Exception;
            return state(userdata).object;
        }
        fn report(userdata: *anyopaque, error_code: Error) void {
            const current = state(userdata);
            current.reported += 1;
            current.last_error = error_code;
        }
        fn method(userdata: *anyopaque, _: Value, _: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            current.native_calls += 1;
            if (current.fail_native) return error.Exception;
            return .{ .kind = .long, .value = .{ .long = 1 }, .release = release };
        }
    };

    var markers: [2]u8 = .{ 0, 1 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .primitive = .{ .handle = @ptrCast(&markers[1]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .reportError = TestHost.report,
    };
    const parameters = [_]Parameter{
        .{ .name = "first", .kind = .long },
        .{ .name = "second", .kind = .long },
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "fail", .parameters = &parameters, .return_kind = .long, .invoke = TestHost.method },
    };

    state.fail_conversion_at = 1;
    try std.testing.expectError(error.Exception, binding.invokeMethod(state.object, &[_]Value{ state.object, state.object }));
    try std.testing.expectEqual(@as(usize, 2), state.convert_calls);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 0), state.native_calls);
    try std.testing.expectEqual(@as(?Error, error.Exception), state.last_error);

    state.fail_conversion_at = null;
    state.fail_native = true;
    try std.testing.expectError(error.Exception, binding.invokeMethod(state.object, &[_]Value{ state.object, state.object }));
    try std.testing.expectEqual(@as(usize, 3), state.releases);
    try std.testing.expectEqual(@as(usize, 1), state.native_calls);

    state.fail_native = false;
    state.fail_to_js = true;
    try std.testing.expectError(error.Exception, binding.invokeMethod(state.object, &[_]Value{ state.object, state.object }));
    try std.testing.expectEqual(@as(usize, 6), state.releases);
    try std.testing.expectEqual(@as(usize, 2), state.native_calls);

    try std.testing.expectError(error.TypeError, binding.invokeMethod(state.primitive, &.{}));
    try std.testing.expectEqual(@as(usize, 4), state.reported);
}

test "binding ABI rejects primitive constructor results and readonly attribute writes" {
    const State = struct {
        primitive: Value,
        object: Value,
        reports: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).primitive)) .number else .object;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            return switch (kind) {
                .boolean => .{ .kind = .boolean, .value = .{ .boolean = true } },
                .long => .{ .kind = .long, .value = .{ .long = 1 } },
                else => error.Unsupported,
            };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).primitive;
        }
        fn report(userdata: *anyopaque, _: Error) void {
            state(userdata).reports += 1;
        }
        fn construct(_: *anyopaque, _: []const NativeValue) Error!NativeValue {
            return .{ .kind = .long, .value = .{ .long = 1 } };
        }
        fn getter(_: *anyopaque, _: Value) Error!NativeValue {
            return .{ .kind = .long, .value = .{ .long = 1 } };
        }
    };

    var markers: [2]u8 = .{ 0, 1 };
    var state = State{
        .primitive = .{ .handle = @ptrCast(&markers[0]) },
        .object = .{ .handle = @ptrCast(&markers[1]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .reportError = TestHost.report,
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .constructor = .{ .name = "Example", .parameters = &.{}, .invoke = TestHost.construct },
        .attribute = .{ .name = "readonly", .kind = .long, .readonly = true, .get = TestHost.getter },
    };

    try std.testing.expectError(error.TypeError, binding.invokeConstructor(&.{}));
    try std.testing.expectError(error.TypeError, binding.setAttribute(state.object, state.object));
    try std.testing.expectEqual(@as(usize, 2), state.reports);
}

test "binding ABI selects one overload by arity and rejects ambiguous sets" {
    const State = struct {
        object: Value,
        input: Value,
        string_input: Value,
        result: Value,
        selected: usize = 0,
        reports: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const current = state(userdata);
            if (same(value, current.object)) return .object;
            if (same(value, current.string_input)) return .string;
            return .number;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            return switch (kind) {
                .long => .{ .kind = .long, .value = .{ .long = 1 } },
                .dom_string => .{ .kind = .dom_string, .value = .{ .dom_string = &.{ 115, 116, 114 } } },
                else => error.Unsupported,
            };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).result;
        }
        fn report(userdata: *anyopaque, _: Error) void {
            state(userdata).reports += 1;
        }
        fn one(userdata: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len != 1) return error.TypeError;
            state(userdata).selected = 1;
            return .{ .kind = .long, .value = .{ .long = 1 } };
        }
        fn two(userdata: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len != 2) return error.TypeError;
            state(userdata).selected = 2;
            return .{ .kind = .long, .value = .{ .long = 2 } };
        }
        fn stringOne(userdata: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len != 1 or arguments[0].kind != .dom_string) return error.TypeError;
            state(userdata).selected = 3;
            return .{ .kind = .long, .value = .{ .long = 3 } };
        }
    };

    var markers: [4]u8 = .{ 0, 1, 2, 3 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .input = .{ .handle = @ptrCast(&markers[1]) },
        .string_input = .{ .handle = @ptrCast(&markers[2]) },
        .result = .{ .handle = @ptrCast(&markers[3]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .reportError = TestHost.report,
    };
    const one_parameters = [_]Parameter{.{ .name = "value", .kind = .long }};
    const two_parameters = [_]Parameter{
        .{ .name = "first", .kind = .long },
        .{ .name = "second", .kind = .long },
    };
    const methods = [_]MethodDescriptor{
        .{ .name = "choose", .parameters = &one_parameters, .return_kind = .long, .invoke = TestHost.one },
        .{ .name = "choose", .parameters = &two_parameters, .return_kind = .long, .invoke = TestHost.two },
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .methods = &methods,
    };

    _ = try binding.invokeMethod(state.object, &[_]Value{state.input});
    try std.testing.expectEqual(@as(usize, 1), state.selected);
    _ = try binding.invokeMethod(state.object, &[_]Value{ state.input, state.input });
    try std.testing.expectEqual(@as(usize, 2), state.selected);

    const ambiguous = [_]MethodDescriptor{
        .{ .name = "choose", .parameters = &one_parameters, .return_kind = .long, .invoke = TestHost.one },
        .{ .name = "choose", .parameters = &one_parameters, .return_kind = .long, .invoke = TestHost.two },
    };
    const ambiguous_binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .methods = &ambiguous,
    };
    try std.testing.expectError(error.TypeError, ambiguous_binding.invokeMethod(state.object, &[_]Value{state.input}));
    try std.testing.expectEqual(@as(usize, 1), state.reports);

    const string_parameters = [_]Parameter{.{ .name = "value", .kind = .dom_string }};
    const scalar_methods = [_]MethodDescriptor{
        .{ .name = "choose", .parameters = &string_parameters, .return_kind = .long, .invoke = TestHost.stringOne },
        .{ .name = "choose", .parameters = &one_parameters, .return_kind = .long, .invoke = TestHost.one },
    };
    const scalar_binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .methods = &scalar_methods,
    };
    _ = try scalar_binding.invokeMethod(state.object, &[_]Value{state.string_input});
    try std.testing.expectEqual(@as(usize, 3), state.selected);
    _ = try scalar_binding.invokeMethod(state.object, &[_]Value{state.input});
    try std.testing.expectEqual(@as(usize, 1), state.selected);
}

test "binding ABI preserves all primitive widths policies and BigInt ownership" {
    const State = struct {
        object: Value,
        result: Value,
        conversions: usize = 0,
        policy_ok: bool = true,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).object)) .object else .number;
        }
        fn convert(_: *anyopaque, _: Value, _: ConversionKind) Error!NativeValue {
            return error.Unsupported;
        }
        fn convertDescriptor(userdata: *anyopaque, _: Value, parameter: *const Parameter) Error!NativeValue {
            const current = state(userdata);
            current.conversions += 1;
            if (parameter.kind == .byte and parameter.numeric_policy != .clamp) current.policy_ok = false;
            if (parameter.kind == .octet and parameter.numeric_policy != .enforce_range) current.policy_ok = false;
            return switch (parameter.kind) {
                .boolean => .{ .kind = .boolean, .value = .{ .boolean = true } },
                .byte => .{ .kind = .byte, .value = .{ .byte = -1 } },
                .octet => .{ .kind = .octet, .value = .{ .octet = 255 } },
                .short => .{ .kind = .short, .value = .{ .short = -2 } },
                .unsigned_short => .{ .kind = .unsigned_short, .value = .{ .unsigned_short = 65534 } },
                .long => .{ .kind = .long, .value = .{ .long = -3 } },
                .unsigned_long => .{ .kind = .unsigned_long, .value = .{ .unsigned_long = 4294967294 } },
                .long_long => .{ .kind = .long_long, .value = .{ .long_long = -4 } },
                .unsigned_long_long => .{ .kind = .unsigned_long_long, .value = .{ .unsigned_long_long = 18446744073709551614 } },
                .float => .{ .kind = .float, .value = .{ .float = 1.5 } },
                .unrestricted_float => .{ .kind = .unrestricted_float, .value = .{ .unrestricted_float = -0.0 } },
                .double => .{ .kind = .double, .value = .{ .double = 2.5 } },
                .unrestricted_double => .{ .kind = .unrestricted_double, .value = .{ .unrestricted_double = -0.0 } },
                .bigint => .{
                    .kind = .bigint,
                    .value = .{ .bigint = .{
                        .negative = false,
                        .limbs = try std.testing.allocator.dupe(u64, &.{ 0x89abcdef, 0x12345678 }),
                        .allocator = std.testing.allocator,
                    } },
                },
                else => error.Unsupported,
            };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).result;
        }
        fn invoke(userdata: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            if (arguments.len != 14) return error.TypeError;
            const expected = [_]ConversionKind{
                .boolean,   .byte,               .octet, .short,              .unsigned_short, .long,                .unsigned_long,
                .long_long, .unsigned_long_long, .float, .unrestricted_float, .double,         .unrestricted_double, .bigint,
            };
            for (arguments, expected) |argument, kind| if (argument.kind != kind) return error.TypeError;
            return .{ .kind = .long, .value = .{ .long = @intCast(current.conversions) } };
        }
    };

    var markers: [2]u8 = .{ 0, 1 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .result = .{ .handle = @ptrCast(&markers[1]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .convertDescriptor = TestHost.convertDescriptor,
        .toJs = TestHost.toJs,
    };
    const parameters = [_]Parameter{
        .{ .name = "boolean", .kind = .boolean },
        .{ .name = "byte", .kind = .byte, .numeric_policy = .clamp },
        .{ .name = "octet", .kind = .octet, .numeric_policy = .enforce_range },
        .{ .name = "short", .kind = .short },
        .{ .name = "unsignedShort", .kind = .unsigned_short },
        .{ .name = "long", .kind = .long },
        .{ .name = "unsignedLong", .kind = .unsigned_long },
        .{ .name = "longLong", .kind = .long_long },
        .{ .name = "unsignedLongLong", .kind = .unsigned_long_long },
        .{ .name = "float", .kind = .float },
        .{ .name = "unrestrictedFloat", .kind = .unrestricted_float },
        .{ .name = "double", .kind = .double },
        .{ .name = "unrestrictedDouble", .kind = .unrestricted_double },
        .{ .name = "bigint", .kind = .bigint },
    };
    const descriptor = MethodDescriptor{
        .name = "allPrimitives",
        .parameters = &parameters,
        .return_kind = .long,
        .invoke = TestHost.invoke,
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = descriptor,
    };
    var arguments: [14]Value = undefined;
    @memset(&arguments, state.result);
    _ = try binding.invokeMethod(state.object, &arguments);
    try std.testing.expectEqual(@as(usize, 14), state.conversions);
    try std.testing.expect(state.policy_ok);
}

test "binding ABI keeps any symbol undefined nullable omitted and default distinct" {
    const State = struct {
        object: Value,
        input: Value,
        null_input: Value,
        result: Value,
        default_calls: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).object)) .object else .undefined;
        }
        fn convert(_: *anyopaque, _: Value, _: ConversionKind) Error!NativeValue {
            return error.Unsupported;
        }
        fn convertDescriptor(userdata: *anyopaque, value: Value, parameter: *const Parameter) Error!NativeValue {
            const current = state(userdata);
            return switch (parameter.kind) {
                .any => .{ .kind = .any, .value = .{ .any_value = value } },
                .symbol => .{ .kind = .symbol, .value = .{ .symbol = value } },
                .undefined => .{ .kind = .undefined, .value = .{ .undefined = value } },
                .object => .{ .kind = .object, .value = .{ .object = current.object } },
                .usv_string => .{ .kind = .usv_string, .value = .{ .usv_string = &.{} } },
                .dom_string => if (same(value, current.null_input))
                    .{ .kind = .dom_string, .value = .null }
                else
                    error.TypeError,
                else => error.Unsupported,
            };
        }
        fn convertDefaultDescriptor(userdata: *anyopaque, literal: []const u8, parameter: *const Parameter) Error!NativeValue {
            const current = state(userdata);
            current.default_calls += 1;
            if (parameter.kind != .long or !std.mem.eql(u8, literal, "42")) return error.TypeError;
            return .{ .kind = .long, .value = .{ .long = 42 } };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).result;
        }
        fn invoke(_: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len != 7) return error.TypeError;
            if (arguments[0].kind != .any or arguments[1].kind != .symbol or arguments[2].kind != .undefined or arguments[3].kind != .object) return error.TypeError;
            if (arguments[4].kind != .dom_string or arguments[4].value != .null) return error.TypeError;
            if (!arguments[5].present) {
                if (arguments[5].kind != .usv_string or arguments[5].presence != .omitted) return error.TypeError;
            } else if (arguments[5].presence != .explicit) return error.TypeError;
            if (arguments[6].kind != .long or !arguments[6].present or arguments[6].value.long != 42) return error.TypeError;
            if (arguments[6].presence != .defaulted) return error.TypeError;
            return .{ .kind = .undefined, .value = .{ .undefined = undefined } };
        }
    };

    var markers: [5]u8 = .{ 0, 1, 2, 3, 4 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .input = .{ .handle = @ptrCast(&markers[1]) },
        .null_input = .{ .handle = @ptrCast(&markers[2]) },
        .result = .{ .handle = @ptrCast(&markers[3]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .convertDescriptor = TestHost.convertDescriptor,
        .convertDefaultDescriptor = TestHost.convertDefaultDescriptor,
        .toJs = TestHost.toJs,
    };
    const parameters = [_]Parameter{
        .{ .name = "anything", .kind = .any },
        .{ .name = "token", .kind = .symbol },
        .{ .name = "missing", .kind = .undefined },
        .{ .name = "receiver", .kind = .object },
        .{ .name = "nullable", .kind = .dom_string, .nullable = true },
        .{ .name = "optional", .kind = .usv_string, .optional = true },
        .{ .name = "defaulted", .kind = .long, .optional = true, .default_value = "42" },
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "states", .parameters = &parameters, .return_kind = .undefined, .invoke = TestHost.invoke },
    };
    const arguments = [_]Value{ state.input, state.input, state.input, state.object, state.null_input };
    _ = try binding.invokeMethod(state.object, &arguments);
    try std.testing.expectEqual(@as(usize, 1), state.default_calls);
    const extra = [_]Value{ state.input, state.input, state.input, state.object, state.null_input, state.input, state.input, state.input };
    _ = try binding.invokeMethod(state.object, &extra);
    try std.testing.expectEqual(@as(usize, 2), state.default_calls);
}

test "binding ABI distinguishes a missing maplike key from a stored nullable value" {
    const State = struct {
        object: Value,
        key: Value,
        missing_result: Value,
        null_result: Value,
        missing: bool = true,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).object)) .object else .number;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            if (kind != .long) return error.Unsupported;
            return .{ .kind = .long, .value = .{ .long = 7 } };
        }
        fn toJs(userdata: *anyopaque, value: *const NativeValue) Error!Value {
            const current = state(userdata);
            return switch (value.value) {
                .undefined => current.missing_result,
                .null => current.null_result,
                else => error.TypeError,
            };
        }
        fn get(userdata: *anyopaque, _: Value, _: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            if (current.missing) return .{ .kind = .undefined, .value = .{ .undefined = current.missing_result } };
            return .{ .kind = .long, .value = .null };
        }
    };

    var markers: [4]u8 = .{ 0, 1, 2, 3 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .key = .{ .handle = @ptrCast(&markers[1]) },
        .missing_result = .{ .handle = @ptrCast(&markers[2]) },
        .null_result = .{ .handle = @ptrCast(&markers[3]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
    };
    const parameters = [_]Parameter{.{ .name = "key", .kind = .long }};
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{
            .name = "get",
            .parameters = &parameters,
            .return_kind = .long,
            .return_nullable = true,
            .result_type = .{ .kind = .long, .nullable = true, .allows_undefined = true },
            .invoke = TestHost.get,
        },
    };

    try std.testing.expect(same(try binding.invokeMethod(state.object, &[_]Value{state.key}), state.missing_result));
    state.missing = false;
    try std.testing.expect(same(try binding.invokeMethod(state.object, &[_]Value{state.key}), state.null_result));
}

test "binding ABI expands a trailing variadic parameter without dropping arguments" {
    const State = struct {
        object: Value,
        result: Value,
        converted: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).object)) .object else .number;
        }
        fn convert(userdata: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            if (kind != .long) return error.Unsupported;
            state(userdata).converted += 1;
            return .{ .kind = .long, .value = .{ .long = 9 } };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).result;
        }
        fn invoke(_: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len == 1) {
                if (arguments[0].kind != .long or arguments[0].present or arguments[0].presence != .omitted) return error.TypeError;
            } else {
                if (arguments.len != 4) return error.TypeError;
                for (arguments) |argument| if (argument.kind != .long) return error.TypeError;
            }
            return .{ .kind = .undefined, .value = .{ .undefined = undefined } };
        }
    };

    var markers: [6]u8 = .{ 0, 1, 2, 3, 4, 5 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .result = .{ .handle = @ptrCast(&markers[1]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
    };
    const parameters = [_]Parameter{
        .{ .name = "first", .kind = .long, .optional = true },
        .{ .name = "rest", .kind = .long, .variadic = true },
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "many", .parameters = &parameters, .return_kind = .undefined, .invoke = TestHost.invoke },
    };
    const arguments = [_]Value{ state.result, state.result, state.result, state.result };
    _ = try binding.invokeMethod(state.object, &arguments);
    try std.testing.expectEqual(@as(usize, 4), state.converted);
    _ = try binding.invokeMethod(state.object, &.{});
    try std.testing.expectEqual(@as(usize, 4), state.converted);
}

test "binding ABI keeps DOMString USVString and ByteString storage distinct" {
    const State = struct {
        object: Value,
        result: Value,
        reverse_kind: ?ConversionKind = null,
        reverse_policy: StringPolicy = .normal,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (same(value, state(userdata).object)) .object else .string;
        }
        fn convert(_: *anyopaque, _: Value, _: ConversionKind) Error!NativeValue {
            return error.Unsupported;
        }
        fn convertDescriptor(_: *anyopaque, _: Value, parameter: *const Parameter) Error!NativeValue {
            return switch (parameter.kind) {
                .dom_string => .{ .kind = .dom_string, .value = .{ .dom_string = &.{ 0x0041, 0xd800, 0x0000 } } },
                .usv_string => .{ .kind = .usv_string, .value = .{ .usv_string = &.{ 0x0041, 0xfffd, 0x0000 } } },
                .byte_string => .{ .kind = .byte_string, .value = .{ .byte_string = &.{ 0, 127, 255 } } },
                else => error.Unsupported,
            };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).result;
        }
        fn toJsDescriptor(userdata: *anyopaque, _: *const NativeValue, kind: ConversionKind, _: bool, _: NumericPolicy, policy: StringPolicy) Error!Value {
            const current = state(userdata);
            current.reverse_kind = kind;
            current.reverse_policy = policy;
            if (kind != .byte_string) return error.TypeError;
            return current.result;
        }
        fn invoke(_: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            if (arguments.len != 3) return error.TypeError;
            switch (arguments[0].value) {
                .dom_string => |units| if (!std.mem.eql(u16, units, &.{ 0x0041, 0xd800, 0x0000 })) return error.TypeError,
                else => return error.TypeError,
            }
            switch (arguments[1].value) {
                .usv_string => |units| if (!std.mem.eql(u16, units, &.{ 0x0041, 0xfffd, 0x0000 })) return error.TypeError,
                else => return error.TypeError,
            }
            switch (arguments[2].value) {
                .byte_string => |bytes| if (!std.mem.eql(u8, bytes, &.{ 0, 127, 255 })) return error.TypeError,
                else => return error.TypeError,
            }
            return .{ .kind = .byte_string, .value = .{ .byte_string = &.{ 1, 2, 255 } } };
        }
    };

    var markers: [3]u8 = .{ 0, 1, 2 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .result = .{ .handle = @ptrCast(&markers[1]) },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .convertDescriptor = TestHost.convertDescriptor,
        .toJs = TestHost.toJs,
        .toJsDescriptor = TestHost.toJsDescriptor,
    };
    const parameters = [_]Parameter{
        .{ .name = "dom", .kind = .dom_string, .string_policy = .legacy_null_to_empty },
        .{ .name = "usv", .kind = .usv_string },
        .{ .name = "bytes", .kind = .byte_string },
    };
    const binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{
            .name = "strings",
            .parameters = &parameters,
            .return_kind = .byte_string,
            .return_string_policy = .legacy_null_to_empty,
            .invoke = TestHost.invoke,
        },
    };
    _ = try binding.invokeMethod(state.object, &[_]Value{ state.result, state.result, state.result });
    try std.testing.expectEqual(@as(?ConversionKind, .byte_string), state.reverse_kind);
    try std.testing.expectEqual(StringPolicy.legacy_null_to_empty, state.reverse_policy);
}

test "binding ABI validates typed arrays and BufferSource identity" {
    const State = struct {
        object: Value,
        typed_checks: usize = 0,
        buffer_checks: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn convert(userdata: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            const current = state(userdata);
            return switch (kind) {
                .uint16_array => .{ .kind = kind, .value = .{ .typed_array = .{ .kind = .uint16, .value = current.object, .bytes = &.{ 1, 0, 2, 0 }, .byte_length = 4, .element_size = 2 } } },
                .array_buffer => .{ .kind = kind, .value = .{ .buffer_source = .{ .kind = .array_buffer, .value = current.object, .bytes = &.{ 1, 2, 3 }, .byte_length = 3 } } },
                else => error.Unsupported,
            };
        }
        fn toJs(_: *anyopaque, value: *const NativeValue) Error!Value {
            return switch (value.value) {
                .typed_array => |item| item.value,
                .buffer_source => |item| item.value,
                else => error.InvalidBinding,
            };
        }
        fn isTypedArray(userdata: *anyopaque, value: *const TypedArrayValue, expected: ConversionKind) Error!bool {
            const current = state(userdata);
            current.typed_checks += 1;
            return value.kind == .uint16 and expected == .uint16_array;
        }
        fn isBufferSource(userdata: *anyopaque, value: *const BufferSourceValue, expected: ConversionKind) Error!bool {
            const current = state(userdata);
            current.buffer_checks += 1;
            return value.kind == .array_buffer and expected == .array_buffer;
        }
        fn invoke(_: *anyopaque, _: Value, arguments: []const NativeValue) Error!NativeValue {
            return arguments[0];
        }
    };

    var token: u8 = 0;
    var state = State{ .object = .{ .handle = &token } };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .isTypedArray = TestHost.isTypedArray,
        .isBufferSource = TestHost.isBufferSource,
    };
    const typed_parameters = [_]Parameter{.{ .name = "value", .kind = .uint16_array }};
    const typed_binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "typed", .parameters = &typed_parameters, .return_kind = .uint16_array, .invoke = TestHost.invoke },
    };
    _ = try typed_binding.invokeMethod(state.object, &[_]Value{state.object});
    try std.testing.expectEqual(@as(usize, 1), state.typed_checks);

    const buffer_parameters = [_]Parameter{.{ .name = "value", .kind = .array_buffer }};
    const buffer_binding = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "buffer", .parameters = &buffer_parameters, .return_kind = .array_buffer, .invoke = TestHost.invoke },
    };
    _ = try buffer_binding.invokeMethod(state.object, &[_]Value{state.object});
    try std.testing.expectEqual(@as(usize, 1), state.buffer_checks);
}

test "binding ABI rejects an explicit null converted for a non-nullable parameter" {
    const State = struct { object: Value };
    const TestHost = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .null;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            return .{ .kind = kind, .value = .null };
        }
        fn toJs(_: *anyopaque, _: *const NativeValue) Error!Value {
            return error.InvalidBinding;
        }
        fn invoke(_: *anyopaque, _: Value, _: []const NativeValue) Error!NativeValue {
            return error.InvalidBinding;
        }
    };
    var token: u8 = 0;
    var state = State{ .object = .{ .handle = &token } };
    const host = Host{ .userdata = @ptrCast(&state), .typeOf = TestHost.typeOf, .convert = TestHost.convert, .toJs = TestHost.toJs };
    const parameters = [_]Parameter{.{ .name = "value", .kind = .long }};
    const binding = Binding{ .host = &host, .native_userdata = @ptrCast(&state), .allocator = std.testing.allocator, .method = .{ .name = "reject", .parameters = &parameters, .return_kind = .void, .invoke = TestHost.invoke } };
    try std.testing.expectError(error.TypeError, binding.invokeMethod(state.object, &[_]Value{state.object}));
}

test "binding ABI dispatches static members and constants with undefined receiver" {
    const State = struct {
        object: Value,
        undefined: Value,
        static_calls: usize = 0,
        gets: usize = 0,
        sets: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn undefinedValue(userdata: *anyopaque) Error!Value {
            return state(userdata).undefined;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            return .{ .kind = kind, .value = .{ .long = 7 } };
        }
        fn toJs(userdata: *anyopaque, _: *const NativeValue) Error!Value {
            return state(userdata).object;
        }
        fn invoke(userdata: *anyopaque, receiver: Value, _: []const NativeValue) Error!NativeValue {
            const current = state(userdata);
            if (!same(receiver, current.undefined)) return error.TypeError;
            current.static_calls += 1;
            return .{ .kind = .long, .value = .{ .long = 7 } };
        }
        fn getter(userdata: *anyopaque, receiver: Value) Error!NativeValue {
            const current = state(userdata);
            if (!same(receiver, current.undefined)) return error.TypeError;
            current.gets += 1;
            return .{ .kind = .long, .value = .{ .long = 8 } };
        }
        fn setter(userdata: *anyopaque, receiver: Value, value: *const NativeValue) Error!void {
            const current = state(userdata);
            if (!same(receiver, current.undefined) or value.kind != .long) return error.TypeError;
            current.sets += 1;
        }
    };

    var markers: [3]u8 = .{ 0, 1, 2 };
    var state = State{
        .object = .{ .handle = &markers[0] },
        .undefined = .{ .handle = &markers[1] },
    };
    const host = Host{
        .userdata = @ptrCast(&state),
        .typeOf = TestHost.typeOf,
        .convert = TestHost.convert,
        .toJs = TestHost.toJs,
        .undefinedValue = TestHost.undefinedValue,
    };
    const method = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .method = .{ .name = "version", .parameters = &.{}, .return_kind = .long, .static = true, .invoke = TestHost.invoke },
    };
    _ = try method.invokeStaticMethod(&.{});

    const attribute = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .attribute = .{ .name = "value", .kind = .long, .static = true, .get = TestHost.getter, .set = TestHost.setter },
    };
    _ = try attribute.getStaticAttribute();
    try attribute.setStaticAttribute(state.object);

    const constant = Binding{
        .host = &host,
        .native_userdata = @ptrCast(&state),
        .allocator = std.testing.allocator,
        .constant = .{ .name = "VALUE", .kind = .long, .get = TestHost.getter },
    };
    _ = try constant.getConstant();
    try std.testing.expectEqual(@as(usize, 1), state.static_calls);
    try std.testing.expectEqual(@as(usize, 2), state.gets);
    try std.testing.expectEqual(@as(usize, 1), state.sets);
}

fn same(left: Value, right: Value) bool {
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}
