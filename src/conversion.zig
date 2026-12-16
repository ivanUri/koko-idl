//! Runtime-neutral conversion of already-coerced ECMAScript numbers.
//! Reference: https://webidl.spec.whatwg.org/#es-integer-types
//! Modulo uses IEEE-754 decomposition rather than floating-point remainder.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Mode = enum { modulo, clamp, enforce_range };
pub const Error = runtime.Error;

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
pub const BigInt = struct {
    negative: bool,
    limbs: []u64,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *BigInt) void {
        self.allocator.free(self.limbs);
        self.limbs = &.{};
        self.negative = false;
    }
};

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

fn releaseBigIntView(view: *const BigIntView) void {
    if (view.release) |release| {
        if (view.release_context) |context| release(context, view);
    }
}

fn copyBigInt(allocator: std.mem.Allocator, view: BigIntView) Error!BigInt {
    defer releaseBigIntView(&view);
    if (view.limbs.len != 0 and view.limbs[view.limbs.len - 1] == 0) return error.TypeError;
    const limbs = try allocator.dupe(u64, view.limbs);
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

pub fn floating(comptime T: type, x: f64, restricted: bool) Error!T {
    if (T != f32 and T != f64) @compileError("unsupported IDL float");
    const y: T = @floatCast(x);
    if (restricted and !std.math.isFinite(y)) return error.TypeError;
    if (std.math.isNan(y)) return switch (T) {
        f32 => @bitCast(@as(u32, 0x7fc00000)),
        f64 => @bitCast(@as(u64, 0x7ff8000000000000)),
        else => unreachable,
    };
    return y;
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
        .bigint => |view| .{ .bigint = try copyBigInt(allocator, view) },
    };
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

test "ToNumeric preserves arbitrary precision BigInt and releases the host view" {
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
    var result = try numericValueWithCapabilities(
        &capabilities,
        .{ .handle = @ptrCast(&state) },
        std.testing.allocator,
        .{ .integer = .{ .target = .long, .mode = .modulo } },
    );
    defer releaseNumericValue(&result);

    switch (result) {
        .bigint => |bigint| {
            try std.testing.expect(bigint.negative);
            try std.testing.expectEqualSlices(u64, state.limbs[0..], bigint.limbs);
        },
        else => return error.TestUnexpectedResult,
    }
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

test "BigInt host view is released when owned-copy allocation fails" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) !void {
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
                fn toNumeric(userdata: *anyopaque, _: runtime.Value) runtime.Error!NumericInput {
                    const state: *State = @ptrCast(@alignCast(userdata));
                    return .{ .bigint = .{ .limbs = state.limbs[0..], .release_context = userdata, .release = release } };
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
            var result = try numericValueWithCapabilities(
                &capabilities,
                .{ .handle = @ptrCast(&state) },
                allocator,
                .{ .floating = .double },
            );
            defer releaseNumericValue(&result);
        }
    };

    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}
