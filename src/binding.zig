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
    typed_array_u8,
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

pub const BigInt = bigint.BigInt;

pub const NativeValue = struct {
    kind: ConversionKind,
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
    },
    /// False means the descriptor slot was omitted by the caller. It is kept
    /// distinct from an explicit undefined or null value.
    present: bool = true,
    /// Original borrowed argument when a host conversion wants to apply an
    /// IDL default based on an explicit `undefined` input.
    source: ?Value = null,
    /// The owner that produced this value supplies cleanup. The binding calls
    /// it at most once, even when a later conversion or dispatch step fails.
    release: ?*const fn (context: *anyopaque, value: *const NativeValue) void = null,
};

pub fn releaseNativeValue(context: *anyopaque, value: *NativeValue) void {
    if (value.release) |release| {
        value.release = null;
        release(context, value);
        return;
    }
    switch (value.value) {
        .bigint => |*owned| owned.deinit(),
        else => {},
    }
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
    /// Typed-array identity cannot be inferred from the generic object kind.
    /// A Uint8Array binding must opt into this host capability explicitly.
    isUint8Array: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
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
    invoke: NativeConstructor,
};

pub const MethodDescriptor = struct {
    name: []const u8,
    parameters: []const Parameter,
    return_kind: ConversionKind,
    return_nullable: bool = false,
    return_numeric_policy: NumericPolicy = .modulo,
    return_string_policy: StringPolicy = .normal,
    invoke: NativeMethod,
};

pub const AttributeDescriptor = struct {
    name: []const u8,
    kind: ConversionKind,
    readonly: bool = false,
    nullable: bool = false,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
    get: NativeGetter,
    set: ?NativeSetter = null,
};

pub const Binding = struct {
    host: *const Host,
    native_userdata: *anyopaque,
    allocator: std.mem.Allocator,
    constructor: ?ConstructorDescriptor = null,
    method: ?MethodDescriptor = null,
    /// An overload set is host-owned and must outlive this binding. The
    /// runtime selects by Web IDL's required/optional arity boundary before
    /// conversion, then rejects an indistinguishable set instead of trying a
    /// second conversion with observable side effects.
    methods: []const MethodDescriptor = &.{},
    attribute: ?AttributeDescriptor = null,

    pub fn invokeConstructor(self: *const Binding, arguments: []const Value) Error!Value {
        const descriptor = self.constructor orelse return self.fail(error.Unsupported);
        var converted = try self.convertArguments(arguments, descriptor.parameters);
        defer self.releaseArguments(&converted);

        var result = descriptor.invoke(self.native_userdata, converted) catch |err| return self.fail(err);
        return self.finishResult(&result, .object, false, .modulo, .normal);
    }

    pub fn invokeMethod(self: *const Binding, receiver: Value, arguments: []const Value) Error!Value {
        const descriptor = if (self.method) |method| method else if (self.methods.len != 0)
            try self.selectMethod(arguments)
        else
            return self.fail(error.Unsupported);
        return self.invokeMethodDescriptor(descriptor, receiver, arguments);
    }

    fn invokeMethodDescriptor(self: *const Binding, descriptor: MethodDescriptor, receiver: Value, arguments: []const Value) Error!Value {
        try self.requireReceiver(receiver);
        var converted = try self.convertArguments(arguments, descriptor.parameters);
        defer self.releaseArguments(&converted);

        var result = descriptor.invoke(self.native_userdata, receiver, converted) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.return_kind, descriptor.return_nullable, descriptor.return_numeric_policy, descriptor.return_string_policy);
    }

    fn selectMethod(self: *const Binding, arguments: []const Value) Error!MethodDescriptor {
        var selected: ?MethodDescriptor = null;
        var selected_score: u16 = 0;
        for (self.methods) |candidate| {
            validateParameters(candidate.parameters) catch |err| return self.fail(err);
            if (!arityMatches(arguments.len, candidate.parameters)) continue;
            const score = self.matchParameters(arguments, candidate.parameters) catch |err| return self.fail(err);
            if (score == null) continue;
            if (selected == null or score.? > selected_score) {
                selected = candidate;
                selected_score = score.?;
            } else if (score.? == selected_score) return self.fail(error.TypeError);
        }
        return selected orelse self.fail(error.TypeError);
    }

    fn matchParameters(self: *const Binding, arguments: []const Value, parameters: []const Parameter) Error!?u16 {
        var score: u16 = 0;
        for (arguments, 0..) |argument, index| {
            const parameter = parameters[if (index < parameters.len) index else parameters.len - 1];
            const kind = self.host.typeOf(self.host.userdata, argument) catch |err| return self.fail(err);
            const contribution = matchValueKind(kind, parameter) orelse return null;
            score +|= contribution;
        }
        return score;
    }

    pub fn getAttribute(self: *const Binding, receiver: Value) Error!Value {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        try self.requireReceiver(receiver);

        var result = descriptor.get(self.native_userdata, receiver) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.kind, descriptor.nullable, descriptor.numeric_policy, descriptor.string_policy);
    }

    pub fn setAttribute(self: *const Binding, receiver: Value, value: Value) Error!void {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        try self.requireReceiver(receiver);
        if (descriptor.readonly or descriptor.set == null) return self.fail(error.TypeError);

        const parameters = [_]Parameter{.{
            .name = descriptor.name,
            .kind = descriptor.kind,
            .nullable = descriptor.nullable,
            .numeric_policy = descriptor.numeric_policy,
            .string_policy = descriptor.string_policy,
        }};
        var converted = try self.convertArguments(&[_]Value{value}, &parameters);
        defer self.releaseArguments(&converted);
        descriptor.set.?(self.native_userdata, receiver, &converted[0]) catch |err| return self.fail(err);
    }

    fn fail(self: *const Binding, error_code: Error) Error {
        if (self.host.reportError) |report| report(self.host.userdata, error_code);
        return error_code;
    }

    fn requireReceiver(self: *const Binding, receiver: Value) Error!void {
        const kind = self.host.typeOf(self.host.userdata, receiver) catch |err| return self.fail(err);
        return switch (kind) {
            .object, .function => {},
            else => self.fail(error.TypeError),
        };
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

        const output_len = if (parameters.len != 0 and parameters[parameters.len - 1].variadic) arguments.len else parameters.len;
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
                    if (!nativeValueMatches(value, parameter.kind, parameter.nullable)) {
                        releaseNativeValue(self.host.userdata, &value);
                        return self.fail(error.TypeError);
                    }
                    value.present = true;
                    converted[index] = value;
                    converted_count += 1;
                } else {
                    converted[index] = .{ .kind = parameter.kind, .value = .null, .present = false };
                    converted_count += 1;
                }
                continue;
            }
            const argument = arguments[index];
            var value: NativeValue = undefined;
            if (self.host.convertDescriptor) |convert| {
                value = convert(self.host.userdata, argument, &parameter) catch |err| return self.fail(err);
            } else {
                value = self.host.convert(self.host.userdata, argument, parameter.kind) catch |err| return self.fail(err);
            }
            value.source = argument;
            if (!nativeValueMatches(value, parameter.kind, parameter.nullable)) {
                releaseNativeValue(self.host.userdata, &value);
                return self.fail(error.TypeError);
            }
            value.present = true;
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

    fn finishResult(self: *const Binding, result: *NativeValue, expected: ConversionKind, nullable: bool, numeric_policy: NumericPolicy, string_policy: StringPolicy) Error!Value {
        defer releaseNativeValue(self.native_userdata, result);
        if (!nativeValueMatches(result.*, expected, nullable)) return self.fail(error.TypeError);
        var value: Value = undefined;
        if (self.host.toJsDescriptor) |to_js| {
            value = to_js(self.host.userdata, result, expected, nullable, numeric_policy, string_policy) catch |err| return self.fail(err);
        } else {
            value = self.host.toJs(self.host.userdata, result) catch |err| return self.fail(err);
        }
        const is_null = switch (result.value) {
            .null => true,
            else => false,
        };
        if (expected == .typed_array_u8 and !is_null) {
            const is_uint8_array = self.host.isUint8Array orelse return self.fail(error.Unsupported);
            if (!(is_uint8_array(self.host.userdata, value) catch |err| return self.fail(err))) return self.fail(error.TypeError);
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

fn nativeValueMatches(value: NativeValue, expected: ConversionKind, nullable: bool) bool {
    if (value.kind != expected) return false;
    return switch (value.value) {
        .void => expected == .void,
        .null => expected == .any or nullable or !value.present,
        .any_value => expected == .any,
        .object => expected == .object or expected == .typed_array_u8,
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
    if (parameters.len == 0) return argument_count == 0;
    if (parameters[parameters.len - 1].variadic) return true;
    return argument_count <= parameters.len;
}

fn matchValueKind(kind: ValueKind, parameter: Parameter) ?u16 {
    if (kind == .null) return switch (parameter.kind) {
        .any => 1,
        .object, .typed_array_u8 => if (parameter.nullable) 60 else null,
        else => if (parameter.nullable) 60 else null,
    };
    return switch (parameter.kind) {
        .any => 1,
        .undefined => if (kind == .undefined) 100 else null,
        .boolean => if (kind == .boolean) 100 else null,
        .byte, .octet, .short, .unsigned_short, .long, .unsigned_long, .long_long, .unsigned_long_long, .float, .unrestricted_float, .double, .unrestricted_double => if (kind == .number) 100 else null,
        .bigint => if (kind == .bigint) 100 else null,
        .symbol => if (kind == .symbol) 100 else null,
        .object, .typed_array_u8 => if (kind == .object or kind == .function) 100 else null,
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
                .typed_array_u8 => .{ .kind = .typed_array_u8, .value = .{ .object = current.object }, .release = release },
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
                if (arguments[5].kind != .usv_string) return error.TypeError;
            } else return error.TypeError;
            if (arguments[6].kind != .long or !arguments[6].present or arguments[6].value.long != 42) return error.TypeError;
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
    try std.testing.expectError(error.TypeError, binding.invokeMethod(state.object, &extra));
    try std.testing.expectEqual(@as(usize, 1), state.default_calls);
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
            if (arguments.len != 4) return error.TypeError;
            for (arguments) |argument| if (argument.kind != .long) return error.TypeError;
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
        .{ .name = "first", .kind = .long },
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

fn same(left: Value, right: Value) bool {
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}
