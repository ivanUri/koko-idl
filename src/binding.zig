//! Executable native binding ABI for one generated WebIDL interface slice.
//!
//! This module deliberately owns neither a JavaScript object model nor a
//! browser runtime. A host supplies the opaque-value inspection and conversion
//! callbacks; native constructor/method/attribute callbacks receive converted
//! values and return explicit native results. The dispatch functions below are
//! the executable lifetime and error-propagation boundary that generated code
//! can call without importing V8 or koko-core.

const std = @import("std");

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
    string,
    object,
    function,
};

/// The small conversion vocabulary used by this first executable slice. A
/// generated binding may add more kinds later, but every kind must still have
/// an explicit host conversion callback and a native representation.
pub const ConversionKind = enum {
    object,
    boolean,
    long,
    dom_string,
    usv_string,
    typed_array_u8,
    void,
};

pub const NativeValue = struct {
    kind: ConversionKind,
    value: union(enum) {
        void,
        object: Value,
        boolean: bool,
        long: i32,
        string: []const u8,
    },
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
    }
}

pub const Parameter = struct {
    name: []const u8,
    kind: ConversionKind,
    optional: bool = false,
};

pub const Host = struct {
    userdata: *anyopaque,
    typeOf: *const fn (userdata: *anyopaque, value: Value) Error!ValueKind,
    convert: *const fn (userdata: *anyopaque, value: Value, kind: ConversionKind) Error!NativeValue,
    toJs: *const fn (userdata: *anyopaque, value: *const NativeValue) Error!Value,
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
    invoke: NativeMethod,
};

pub const AttributeDescriptor = struct {
    name: []const u8,
    kind: ConversionKind,
    readonly: bool = false,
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
        return self.finishResult(&result, .object);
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
        return self.finishResult(&result, descriptor.return_kind);
    }

    fn selectMethod(self: *const Binding, arguments: []const Value) Error!MethodDescriptor {
        var selected: ?MethodDescriptor = null;
        for (self.methods) |candidate| {
            validateParameters(candidate.parameters) catch |err| return self.fail(err);
            var required: usize = 0;
            for (candidate.parameters) |parameter| {
                if (!parameter.optional) required += 1;
            }
            if (arguments.len < required or arguments.len > candidate.parameters.len) continue;
            if (selected != null) return self.fail(error.TypeError);
            selected = candidate;
        }
        return selected orelse self.fail(error.TypeError);
    }

    pub fn getAttribute(self: *const Binding, receiver: Value) Error!Value {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        try self.requireReceiver(receiver);

        var result = descriptor.get(self.native_userdata, receiver) catch |err| return self.fail(err);
        return self.finishResult(&result, descriptor.kind);
    }

    pub fn setAttribute(self: *const Binding, receiver: Value, value: Value) Error!void {
        const descriptor = self.attribute orelse return self.fail(error.Unsupported);
        try self.requireReceiver(receiver);
        if (descriptor.readonly or descriptor.set == null) return self.fail(error.TypeError);

        const parameters = [_]Parameter{.{ .name = descriptor.name, .kind = descriptor.kind }};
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
        var saw_optional = false;
        for (parameters) |parameter| {
            if (parameter.name.len == 0) return error.InvalidBinding;
            if (parameter.kind == .void) return error.InvalidBinding;
            if (parameter.optional) saw_optional = true else if (saw_optional) return error.InvalidBinding;
        }
    }

    fn convertArguments(self: *const Binding, arguments: []const Value, parameters: []const Parameter) Error![]NativeValue {
        validateParameters(parameters) catch |err| return self.fail(err);
        if (arguments.len > parameters.len) return self.fail(error.TypeError);

        var required: usize = 0;
        for (parameters) |parameter| {
            if (!parameter.optional) required += 1;
        }
        if (arguments.len < required) return self.fail(error.TypeError);

        var converted = self.allocator.alloc(NativeValue, arguments.len) catch |err| return self.fail(err);
        var converted_count: usize = 0;
        errdefer {
            var index = converted_count;
            while (index > 0) {
                index -= 1;
                releaseNativeValue(self.host.userdata, &converted[index]);
            }
            self.allocator.free(converted);
        }

        for (arguments, 0..) |argument, index| {
            var value = self.host.convert(self.host.userdata, argument, parameters[index].kind) catch |err| return self.fail(err);
            if (!nativeValueMatches(value, parameters[index].kind)) {
                releaseNativeValue(self.host.userdata, &value);
                return self.fail(error.TypeError);
            }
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

    fn finishResult(self: *const Binding, result: *NativeValue, expected: ConversionKind) Error!Value {
        defer releaseNativeValue(self.native_userdata, result);
        if (!nativeValueMatches(result.*, expected)) return self.fail(error.TypeError);
        const value = self.host.toJs(self.host.userdata, result) catch |err| return self.fail(err);
        if (expected == .object or expected == .typed_array_u8) {
            const kind = self.host.typeOf(self.host.userdata, value) catch |err| return self.fail(err);
            switch (kind) {
                .object, .function => {},
                else => return self.fail(error.TypeError),
            }
        }
        return value;
    }
};

fn nativeValueMatches(value: NativeValue, expected: ConversionKind) bool {
    if (value.kind != expected) return false;
    return switch (value.value) {
        .void => expected == .void,
        .object => expected == .object or expected == .typed_array_u8,
        .boolean => expected == .boolean,
        .long => expected == .long,
        .string => expected == .dom_string or expected == .usv_string,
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
                .dom_string => .{ .kind = .dom_string, .value = .{ .string = "converted" }, .release = release },
                .usv_string => .{ .kind = .usv_string, .value = .{ .string = "converted" }, .release = release },
                .typed_array_u8 => .{ .kind = .typed_array_u8, .value = .{ .object = current.object }, .release = release },
                .object => .{ .kind = .object, .value = .{ .object = current.object }, .release = release },
                .void => error.InvalidBinding,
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
                .boolean, .long, .string => current.result,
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
        result: Value,
        selected: usize = 0,
        reports: usize = 0,
    };
    const TestHost = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn convert(_: *anyopaque, _: Value, kind: ConversionKind) Error!NativeValue {
            if (kind != .long) return error.Unsupported;
            return .{ .kind = .long, .value = .{ .long = 1 } };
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

    _ = try binding.invokeMethod(state.object, &[_]Value{state.object});
    try std.testing.expectEqual(@as(usize, 1), state.selected);
    _ = try binding.invokeMethod(state.object, &[_]Value{ state.object, state.object });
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
    try std.testing.expectError(error.TypeError, ambiguous_binding.invokeMethod(state.object, &[_]Value{state.object}));
    try std.testing.expectEqual(@as(usize, 1), state.reports);
}

fn same(left: Value, right: Value) bool {
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}
