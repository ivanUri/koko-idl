//! Runtime-neutral conversion of already-coerced ECMAScript numbers.
//! Reference: https://webidl.spec.whatwg.org/#es-integer-types
//! Modulo uses IEEE-754 decomposition rather than floating-point remainder.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Mode = enum { modulo, clamp, enforce_range };
pub const Error = runtime.Error;

/// Applies ECMAScript ToNumber through the runtime-neutral adapter, then runs
/// the pinned WebIDL integer conversion algorithm.
pub fn integerValue(comptime T: type, adapter: *const runtime.Adapter, value: runtime.Value, mode: Mode) Error!T {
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
    const hi: f64 = if (info.bits == 64) 9007199254740991 else @floatFromInt(std.math.maxInt(T));
    const lo: f64 = if (info.signedness == .unsigned) 0 else if (info.bits == 64) -9007199254740991 else @floatFromInt(std.math.minInt(T));
    if (mode == .enforce_range) {
        if (!std.math.isFinite(x)) return error.TypeError;
        const n = @trunc(x);
        if (n < lo or n > hi) return error.TypeError;
        return @intFromFloat(n);
    }
    if (std.math.isNan(x)) return 0;
    const bounded = @max(lo, @min(hi, x));
    const base = @floor(bounded);
    const delta = bounded - base;
    const integral: i64 = @intFromFloat(base);
    return @intFromFloat(if (delta > 0.5 or (delta == 0.5 and integral & 1 != 0)) base + 1 else base);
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
    return floating(T, try runtime.toNumber(adapter, value), restricted);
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
    try std.testing.expectError(error.TypeError, integer(u64, 0x1p53, .enforce_range));
    try std.testing.expectError(error.TypeError, integer(i8, 128, .enforce_range));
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
