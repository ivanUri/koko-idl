//! WebIDL string conversions after ECMAScript ToString.
//! DOMString is UTF-16 code units, not necessarily Unicode scalar values.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Error = runtime.Error;

pub const StringTarget = enum { dom_string, usv_string, byte_string };
pub const DomStringPolicy = enum { normal, legacy_null_to_empty };

/// Encoding policy for the native string boundary. UTF-8 replaces isolated
/// UTF-16 surrogates with U+FFFD, while WTF-8 preserves those code units as
/// surrogate code points. Valid surrogate pairs are scalarized in both modes.
pub const Utf8Mode = enum { utf8, wtf8 };

/// All scalar Web IDL string results returned by `stringValue` own their
/// storage. UTF-16 results preserve code units; byte results are the
/// ByteString octets. A host value is never retained after conversion.
pub const StringValue = union(enum) {
    utf16: []u16,
    bytes: []u8,
};

/// Host capability for the reverse JavaScript binding algorithms.  The
/// callback must consume or copy `input` before it returns; this module never
/// retains the temporary normalization buffer.  Keeping construction behind a
/// capability avoids manufacturing an engine handle or guessing the host's
/// string representation.
pub const StringToJsCapabilities = struct {
    userdata: *anyopaque,
    createUtf16: *const fn (userdata: *anyopaque, input: []const u16) Error!runtime.Value,
};

/// Convert an IDL DOMString back to a JavaScript string through the host's
/// string constructor.  DOMString is already a sequence of UTF-16 code units,
/// so isolated surrogates are intentionally preserved.
pub fn domStringToJs(
    capabilities: *const StringToJsCapabilities,
    input: []const u16,
) Error!runtime.Value {
    return capabilities.createUtf16(capabilities.userdata, input);
}

/// Convert an IDL USVString back to a JavaScript string.  USVString's scalar
/// value invariant is enforced at this boundary as well as at JS-to-USVString
/// input, so a malformed native buffer cannot leak an isolated surrogate into
/// the host constructor.  The normalized storage is temporary and is released
/// before this function returns.
pub fn usvStringToJs(
    capabilities: *const StringToJsCapabilities,
    allocator: std.mem.Allocator,
    input: []const u16,
) Error!runtime.Value {
    const normalized = try usvString(allocator, input);
    defer allocator.free(normalized);
    return capabilities.createUtf16(capabilities.userdata, normalized);
}

/// ByteString-to-JavaScript conversion widens each octet to one UTF-16 code
/// unit.  ByteString is not decoded as UTF-8; this is the Web IDL code-unit
/// mapping and therefore retains values in the 0..255 range exactly.
pub fn byteStringToJs(
    capabilities: *const StringToJsCapabilities,
    allocator: std.mem.Allocator,
    input: []const u8,
) Error!runtime.Value {
    const widened = try allocator.alloc(u16, input.len);
    defer allocator.free(widened);
    for (input, widened) |byte, *unit| unit.* = byte;
    return capabilities.createUtf16(capabilities.userdata, widened);
}

fn encodedUtf8Length(input: []const u16, mode: Utf8Mode) Error!usize {
    var length: usize = 0;
    var index: usize = 0;
    while (index < input.len) {
        const unit = input[index];
        var code_point: u21 = unit;
        if (unit >= 0xd800 and unit <= 0xdbff) {
            if (index + 1 < input.len and input[index + 1] >= 0xdc00 and input[index + 1] <= 0xdfff) {
                code_point = 0x10000 + (@as(u21, unit - 0xd800) << 10) + (input[index + 1] - 0xdc00);
                index += 1;
            } else if (mode == .utf8) {
                code_point = 0xfffd;
            }
        } else if (unit >= 0xdc00 and unit <= 0xdfff and mode == .utf8) {
            code_point = 0xfffd;
        }
        const width: usize = if (code_point <= 0x7f) 1 else if (code_point <= 0x7ff) 2 else if (code_point <= 0xffff) 3 else 4;
        length = std.math.add(usize, length, width) catch return error.OutOfMemory;
        index += 1;
    }
    return length;
}

fn writeUtf8(output: []u8, offset: *usize, code_point: u21) void {
    if (code_point <= 0x7f) {
        output[offset.*] = @intCast(code_point);
        offset.* += 1;
    } else if (code_point <= 0x7ff) {
        output[offset.*] = @intCast(0xc0 | (code_point >> 6));
        output[offset.* + 1] = @intCast(0x80 | (code_point & 0x3f));
        offset.* += 2;
    } else if (code_point <= 0xffff) {
        output[offset.*] = @intCast(0xe0 | (code_point >> 12));
        output[offset.* + 1] = @intCast(0x80 | ((code_point >> 6) & 0x3f));
        output[offset.* + 2] = @intCast(0x80 | (code_point & 0x3f));
        offset.* += 3;
    } else {
        output[offset.*] = @intCast(0xf0 | (code_point >> 18));
        output[offset.* + 1] = @intCast(0x80 | ((code_point >> 12) & 0x3f));
        output[offset.* + 2] = @intCast(0x80 | ((code_point >> 6) & 0x3f));
        output[offset.* + 3] = @intCast(0x80 | (code_point & 0x3f));
        offset.* += 4;
    }
}

/// Encode UTF-16 at an explicit native boundary. This is not JavaScript
/// ToString: callers already own IDL code units and choose whether the host
/// boundary is strict UTF-8 or WTF-8. The result is caller-owned.
pub fn utf16ToUtf8(allocator: std.mem.Allocator, input: []const u16, mode: Utf8Mode) Error![]u8 {
    const output = try allocator.alloc(u8, try encodedUtf8Length(input, mode));
    var offset: usize = 0;
    var index: usize = 0;
    while (index < input.len) {
        const unit = input[index];
        var code_point: u21 = unit;
        if (unit >= 0xd800 and unit <= 0xdbff) {
            if (index + 1 < input.len and input[index + 1] >= 0xdc00 and input[index + 1] <= 0xdfff) {
                code_point = 0x10000 + (@as(u21, unit - 0xd800) << 10) + (input[index + 1] - 0xdc00);
                index += 1;
            } else if (mode == .utf8) {
                code_point = 0xfffd;
            }
        } else if (unit >= 0xdc00 and unit <= 0xdfff and mode == .utf8) {
            code_point = 0xfffd;
        }
        writeUtf8(output, &offset, code_point);
        index += 1;
    }
    return output;
}

/// `Adapter.toStringUtf16` returns a buffer allocated with the allocator it is
/// given. The conversion wrappers either return that buffer or release it
/// after producing the requested string representation.
pub fn domStringValue(adapter: *const runtime.Adapter, value: runtime.Value, allocator: std.mem.Allocator) Error![]u16 {
    return domStringValueWithPolicy(adapter, value, allocator, .normal);
}

/// Apply the Web IDL LegacyNullToEmptyString rule before ToString. The normal
/// path remains a direct adapter ToString call; the special path never invokes
/// user-observable conversion for null, matching the specification algorithm.
pub fn domStringValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    policy: DomStringPolicy,
) Error![]u16 {
    if (policy == .legacy_null_to_empty and try adapter.typeOf(adapter.userdata, value) == .null) {
        return allocator.dupe(u16, &.{});
    }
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
    return usvStringValueWithPolicy(adapter, value, allocator, .normal);
}

pub fn usvStringValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    policy: DomStringPolicy,
) Error![]u16 {
    const input = try domStringValueWithPolicy(adapter, value, allocator, policy);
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
    return byteStringValueWithPolicy(adapter, value, allocator, .normal);
}

pub fn byteStringValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    policy: DomStringPolicy,
) Error![]u8 {
    const input = try domStringValueWithPolicy(adapter, value, allocator, policy);
    defer allocator.free(input);
    return byteString(allocator, input);
}

/// Convert one adapter value through the complete scalar string matrix.
/// `ToString` is called exactly once. DOMString transfers the adapter buffer;
/// USVString and ByteString replace/copy into caller-owned storage and release
/// the temporary UTF-16 buffer before returning.
pub fn stringValue(adapter: *const runtime.Adapter, value: runtime.Value, allocator: std.mem.Allocator, target: StringTarget) Error!StringValue {
    return stringValueWithPolicy(adapter, value, allocator, target, .normal);
}

/// Convert one adapter value through the scalar string matrix with the
/// optional LegacyNullToEmptyString behavior. Intermediate UTF-16 storage is
/// always released on non-DOMString paths, including conversion and allocation
/// failures.
pub fn stringValueWithPolicy(
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    allocator: std.mem.Allocator,
    target: StringTarget,
    policy: DomStringPolicy,
) Error!StringValue {
    const input = try domStringValueWithPolicy(adapter, value, allocator, policy);
    switch (target) {
        .dom_string => return .{ .utf16 = input },
        .usv_string => {
            defer allocator.free(input);
            return .{ .utf16 = try usvString(allocator, input) };
        },
        .byte_string => {
            defer allocator.free(input);
            return .{ .bytes = try byteString(allocator, input) };
        },
    }
}

/// Release a `StringValue` exactly once and reset it to an empty UTF-16 value.
/// The reset makes defer-based cleanup safe on all success paths.
pub fn releaseStringValue(allocator: std.mem.Allocator, value: *StringValue) void {
    switch (value.*) {
        .utf16 => |input| allocator.free(input),
        .bytes => |input| allocator.free(input),
    }
    value.* = .{ .utf16 = &.{} };
}

test "whatwg.types.idl-DOMString and whatwg.algorithm_blocks.js-to-DOMString preserve UTF-16 code units" {
    const input = [_]u16{ 0xd800, 0, 0xdc00 };
    const output = try domString(std.testing.allocator, &input);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u16, &input, output);
}

test "whatwg.types.idl-USVString and whatwg.algorithm_blocks.js-to-USVString replace isolated surrogates" {
    const input = [_]u16{ 0xd800, 0xd83d, 0xde00, 0xdc00, 0, 0xd800 };
    const output = try usvString(std.testing.allocator, &input);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u16, &.{ 0xfffd, 0xd83d, 0xde00, 0xfffd, 0, 0xfffd }, output);
}

test "whatwg.types.idl-ByteString and whatwg.algorithm_blocks.js-to-ByteString enforce octets" {
    const output = try byteString(std.testing.allocator, &.{ 0, 127, 128, 255 });
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &.{ 0, 127, 128, 255 }, output);
    try std.testing.expectError(error.TypeError, byteString(std.testing.allocator, &.{256}));
}

test "native UTF-8 and WTF-8 boundaries distinguish isolated surrogates" {
    const input = [_]u16{ 'A', 0xd83d, 0xde00, 0xd800, 'B', 0xdc00, 0x00e9 };
    const utf8 = try utf16ToUtf8(std.testing.allocator, &input, .utf8);
    defer std.testing.allocator.free(utf8);
    try std.testing.expectEqualSlices(u8, &.{
        'A',  0xf0, 0x9f, 0x98, 0x80,
        0xef, 0xbf, 0xbd, 'B',  0xef,
        0xbf, 0xbd, 0xc3, 0xa9,
    }, utf8);

    const wtf8 = try utf16ToUtf8(std.testing.allocator, &input, .wtf8);
    defer std.testing.allocator.free(wtf8);
    try std.testing.expectEqualSlices(u8, &.{
        'A',  0xf0, 0x9f, 0x98, 0x80,
        0xed, 0xa0, 0x80, 'B',  0xed,
        0xb0, 0x80, 0xc3, 0xa9,
    }, wtf8);
}

test "whatwg.algorithm_blocks.USVString-to-js normalizes native isolated surrogates before host creation" {
    const State = struct {
        seen: [8]u16 = undefined,
        len: usize = 0,
        calls: usize = 0,
        fail: bool = false,
    };
    const Mock = struct {
        fn create(userdata: *anyopaque, input: []const u16) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            if (state.fail) return error.Exception;
            state.len = input.len;
            @memcpy(state.seen[0..input.len], input);
            return .{ .handle = userdata };
        }
    };

    var state = State{};
    const capabilities = StringToJsCapabilities{ .userdata = @ptrCast(&state), .createUtf16 = Mock.create };
    const input = [_]u16{ 0xd800, 0xd83d, 0xde00, 0xdc00, 'A' };
    const result = try usvStringToJs(&capabilities, std.testing.allocator, &input);
    try std.testing.expectEqual(@intFromPtr(&state), @intFromPtr(result.handle));
    try std.testing.expectEqual(@as(usize, 5), state.len);
    try std.testing.expectEqualSlices(u16, &.{ 0xfffd, 0xd83d, 0xde00, 0xfffd, 'A' }, state.seen[0..state.len]);

    state.fail = true;
    try std.testing.expectError(error.Exception, usvStringToJs(&capabilities, std.testing.allocator, &input));
    try std.testing.expectEqual(@as(usize, 2), state.calls);
}

test "whatwg.algorithm_blocks.DOMString-to-js and ByteString-to-js preserve Web IDL code-unit mappings" {
    const State = struct { seen: [8]u16 = undefined, len: usize = 0 };
    const Mock = struct {
        fn create(userdata: *anyopaque, input: []const u16) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.len = input.len;
            @memcpy(state.seen[0..input.len], input);
            return .{ .handle = userdata };
        }
    };

    var state = State{};
    const capabilities = StringToJsCapabilities{ .userdata = @ptrCast(&state), .createUtf16 = Mock.create };
    const dom = [_]u16{ 0xd800, 0x00, 0xdc00 };
    _ = try domStringToJs(&capabilities, &dom);
    try std.testing.expectEqualSlices(u16, &dom, state.seen[0..state.len]);

    const bytes = [_]u8{ 0, 127, 128, 255 };
    _ = try byteStringToJs(&capabilities, std.testing.allocator, &bytes);
    try std.testing.expectEqualSlices(u16, &.{ 0, 127, 128, 255 }, state.seen[0..state.len]);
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

test "string matrix preserves code units and owns every result" {
    const Mock = struct {
        const State = struct { calls: u32 };

        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .string;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            if (state.calls == 3) return allocator.dupe(u16, &.{ 0, 127, 128, 255 });
            return allocator.dupe(u16, &.{ 0xd800, 0xd83d, 0xde00, 0xdc00, 0, 255 });
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
    };
    var state = Mock.State{ .calls = 0 };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const value = runtime.Value{ .handle = @ptrCast(&state) };

    var dom = try stringValue(&adapter, value, std.testing.allocator, .dom_string);
    defer releaseStringValue(std.testing.allocator, &dom);
    switch (dom) {
        .utf16 => |input| try std.testing.expectEqualSlices(u16, &.{ 0xd800, 0xd83d, 0xde00, 0xdc00, 0, 255 }, input),
        else => return error.TestUnexpectedResult,
    }
    var usv = try stringValue(&adapter, value, std.testing.allocator, .usv_string);
    defer releaseStringValue(std.testing.allocator, &usv);
    switch (usv) {
        .utf16 => |input| try std.testing.expectEqualSlices(u16, &.{ 0xfffd, 0xd83d, 0xde00, 0xfffd, 0, 255 }, input),
        else => return error.TestUnexpectedResult,
    }
    var bytes = try stringValue(&adapter, value, std.testing.allocator, .byte_string);
    defer releaseStringValue(std.testing.allocator, &bytes);
    switch (bytes) {
        .bytes => |input| try std.testing.expectEqualSlices(u8, &.{ 0, 127, 128, 255 }, input),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(u32, 3), state.calls);
}

test "string matrix releases temporary storage on ByteString failure" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .string;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            return allocator.dupe(u16, &.{ 0x41, 0x100 });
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
    try std.testing.expectError(error.TypeError, stringValue(&adapter, .{ .handle = undefined }, std.testing.allocator, .byte_string));
}

test "string matrix preserves adapter exceptions" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .string;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return error.Exception;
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
    try std.testing.expectError(error.Exception, stringValue(&adapter, .{ .handle = undefined }, std.testing.allocator, .dom_string));
}

test "StringValue cleanup is idempotent for owned UTF-16 and byte results" {
    var utf16 = StringValue{ .utf16 = try std.testing.allocator.dupe(u16, &.{ 0x41, 0x00 }) };
    releaseStringValue(std.testing.allocator, &utf16);
    releaseStringValue(std.testing.allocator, &utf16);
    switch (utf16) {
        .utf16 => |value| try std.testing.expectEqual(@as(usize, 0), value.len),
        else => return error.TestUnexpectedResult,
    }

    var bytes = StringValue{ .bytes = try std.testing.allocator.dupe(u8, &.{ 0, 255 }) };
    releaseStringValue(std.testing.allocator, &bytes);
    releaseStringValue(std.testing.allocator, &bytes);
    switch (bytes) {
        .utf16 => |value| try std.testing.expectEqual(@as(usize, 0), value.len),
        else => return error.TestUnexpectedResult,
    }
}

test "USVString conversion releases the adapter buffer on allocation failure" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const Mock = struct {
                fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                    return .string;
                }
                fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                    return 0;
                }
                fn string(_: *anyopaque, _: runtime.Value, value_allocator: std.mem.Allocator) runtime.Error![]u16 {
                    return value_allocator.dupe(u16, &.{ 0xd800, 0x41, 0xdc00 });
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
            const result = try usvStringValue(&adapter, .{ .handle = undefined }, allocator);
            defer allocator.free(result);
        }
    };

    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}

test "whatwg.extended_attributes.LegacyNullToEmptyString and whatwg.algorithm_blocks.js-to-DOMString bypass ToString only for null" {
    const State = struct { string_calls: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .null;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.string_calls += 1;
            return allocator.dupe(u16, &.{0x41});
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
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
    var value = try stringValueWithPolicy(
        &adapter,
        .{ .handle = @ptrCast(&state) },
        std.testing.allocator,
        .usv_string,
        .legacy_null_to_empty,
    );
    defer releaseStringValue(std.testing.allocator, &value);
    switch (value) {
        .utf16 => |result| try std.testing.expectEqual(@as(usize, 0), result.len),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(@as(usize, 0), state.string_calls);
}

test "whatwg.types.idl-DOMString normal conversion still delegates null to ToString" {
    const State = struct { string_calls: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .null;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.string_calls += 1;
            return allocator.dupe(u16, &.{ 0x6e, 0x75, 0x6c, 0x6c });
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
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
    const value = try domStringValue(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator);
    defer std.testing.allocator.free(value);
    try std.testing.expectEqualSlices(u16, &.{ 0x6e, 0x75, 0x6c, 0x6c }, value);
    try std.testing.expectEqual(@as(usize, 1), state.string_calls);
}

test "whatwg.algorithm_blocks.js-to-USVString and js-to-ByteString apply LegacyNullToEmptyString at the scalar entry points" {
    const State = struct { string_calls: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .null;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            (@as(*State, @ptrCast(@alignCast(userdata)))).string_calls += 1;
            return allocator.dupe(u16, &.{ 'n', 'u', 'l', 'l' });
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const value = runtime.Value{ .handle = @ptrCast(&state) };
    const usv = try usvStringValueWithPolicy(&adapter, value, std.testing.allocator, .legacy_null_to_empty);
    defer std.testing.allocator.free(usv);
    const bytes = try byteStringValueWithPolicy(&adapter, value, std.testing.allocator, .legacy_null_to_empty);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(@as(usize, 0), usv.len);
    try std.testing.expectEqual(@as(usize, 0), bytes.len);
    try std.testing.expectEqual(@as(usize, 0), state.string_calls);
}

test "whatwg.algorithm_blocks.js-to-DOMString and whatwg.algorithm_blocks.js-to-USVString preserve exception identity under policy checks" {
    const State = struct { type_calls: usize = 0, string_calls: usize = 0 };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.type_calls += 1;
            return error.Exception;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: runtime.Value, allocator: std.mem.Allocator) runtime.Error![]u16 {
            (@as(*State, @ptrCast(@alignCast(userdata)))).string_calls += 1;
            return allocator.dupe(u16, &.{'x'});
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    try std.testing.expectError(error.Exception, domStringValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .legacy_null_to_empty));
    try std.testing.expectError(error.Exception, usvStringValueWithPolicy(&adapter, .{ .handle = @ptrCast(&state) }, std.testing.allocator, .legacy_null_to_empty));
    try std.testing.expectEqual(@as(usize, 2), state.type_calls);
    try std.testing.expectEqual(@as(usize, 0), state.string_calls);
}

test "whatwg.algorithm_blocks.js-to-ByteString releases ToString storage before rejecting non-byte code units" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) anyerror!void {
            const Mock = struct {
                fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                    return .string;
                }
                fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                    return 0;
                }
                fn string(_: *anyopaque, _: runtime.Value, value_allocator: std.mem.Allocator) runtime.Error![]u16 {
                    return value_allocator.dupe(u16, &.{ 0x41, 0x100 });
                }
                fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
                    return error.Unsupported;
                }
                fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
                    return error.Unsupported;
                }
            };
            const adapter = runtime.Adapter{ .userdata = undefined, .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
            _ = byteStringValueWithPolicy(&adapter, .{ .handle = undefined }, allocator, .normal) catch |err| {
                if (err == error.TypeError) return;
                return err;
            };
            return error.TestUnexpectedResult;
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}
