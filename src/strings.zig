//! WebIDL string conversions after ECMAScript ToString.
//! DOMString is UTF-16 code units, not necessarily Unicode scalar values.
const std = @import("std");

pub const Error = error{ OutOfMemory, TypeError };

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

/// Rejects any code unit outside the byte range before allocating.
pub fn byteString(allocator: std.mem.Allocator, input: []const u16) Error![]u8 {
    for (input) |unit| {
        if (unit > 255) return error.TypeError;
    }
    const output = try allocator.alloc(u8, input.len);
    for (input, output) |unit, *byte| byte.* = @intCast(unit);
    return output;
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
