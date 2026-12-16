//! WebIDL string conversions after ECMAScript ToString.
//! DOMString is UTF-16 code units, not necessarily Unicode scalar values.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Error = runtime.Error;

/// `Adapter.toStringUtf16` returns a buffer allocated with the allocator it is
/// given. The conversion wrappers either return that buffer or release it
/// after producing the requested string representation.
pub fn domStringValue(adapter: *const runtime.Adapter, value: runtime.Value, allocator: std.mem.Allocator) Error![]u16 {
    return runtime.toStringUtf16(adapter, value, allocator);
}

/// Copies code units unchanged, including isolated surrogates.
pub fn domString(allocator: std.mem.Allocator, input: []const u16) Error![]u16 {
    return allocator.dupe(u16, input);
}

/// Replaces isolated surrogates with U+FFFD, preserving valid pairs.
/// Caller owns the returned buffer.
pub fn usvString(allocator: std.mem.Allocator, input: []const u16) Error![]u16 {
    const output = try allocator.dupe(u16, input);
    var i: usize = 0;
    while (i < output.len) {
        const unit = output[i];
        if (unit >= 0xd800 and unit <= 0xdbff) {
            if (i + 1 < output.len and output[i + 1] >= 0xdc00 and output[i + 1] <= 0xdfff) {
                i += 2;
                continue;
            }
            output[i] = 0xfffd;
        } else if (unit >= 0xdc00 and unit <= 0xdfff) {
            output[i] = 0xfffd;
        }
        i += 1;
    }
    return output;
}

pub fn usvStringValue(adapter: *const runtime.Adapter, value: runtime.Value, allocator: std.mem.Allocator) Error![]u16 {
    const input = try runtime.toStringUtf16(adapter, value, allocator);
    defer allocator.free(input);
    return usvString(allocator, input);
}

/// Rejects any code unit outside the byte range before allocating.
pub fn byteString(allocator: std.mem.Allocator, input: []const u16) Error![]u8 {
    for (input) |unit| {
        if (unit > 255) return error.TypeError;
    }
    const output = try allocator.alloc(u8, input.len);
    for (input, output) |unit, *byte| byte.* = @intCast(unit);
    return output;
}

pub fn byteStringValue(adapter: *const runtime.Adapter, value: runtime.Value, allocator: std.mem.Allocator) Error![]u8 {
    const input = try runtime.toStringUtf16(adapter, value, allocator);
    defer allocator.free(input);
    return byteString(allocator, input);
}

test "DOMString preserves isolated surrogates and embedded null" {
    const input = [_]u16{ 0xd800, 0, 0xdc00 };
    const output = try domString(std.testing.allocator, &input);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u16, &input, output);
}

test "USVString preserves pairs and replaces isolated surrogates" {
    const input = [_]u16{ 0xd800, 0xd83d, 0xde00, 0xdc00, 0, 0xd800 };
    const output = try usvString(std.testing.allocator, &input);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u16, &.{ 0xfffd, 0xd83d, 0xde00, 0xfffd, 0, 0xfffd }, output);
}

test "ByteString accepts all byte values and rejects larger code units" {
    const output = try byteString(std.testing.allocator, &.{ 0, 127, 128, 255 });
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &.{ 0, 127, 128, 255 }, output);
    try std.testing.expectError(error.TypeError, byteString(std.testing.allocator, &.{256}));
}

test "adapter-backed string conversions call ToString once" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .string;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            const calls: *u32 = @ptrCast(@alignCast(userdata));
            calls.* += 1;
            return allocator.dupe(u16, &.{ 0xd800, 0x41 });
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
    const dom = try domStringValue(&adapter, value, std.testing.allocator);
    defer std.testing.allocator.free(dom);
    try std.testing.expectEqualSlices(u16, &.{ 0xd800, 0x41 }, dom);
    const usv = try usvStringValue(&adapter, value, std.testing.allocator);
    defer std.testing.allocator.free(usv);
    try std.testing.expectEqualSlices(u16, &.{ 0xfffd, 0x41 }, usv);
    try std.testing.expectError(error.TypeError, byteStringValue(&adapter, value, std.testing.allocator));
    try std.testing.expectEqual(@as(u32, 3), calls);
}
