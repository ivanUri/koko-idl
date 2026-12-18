//! Direct host-boundary evidence for the residual P0 WHATWG algorithms.
//!
//! These tests exercise only the neutral contracts owned by koko-idl.  They
//! intentionally do not claim JavaScript-engine object synthesis.

const std = @import("std");
const runtime = @import("runtime");

const State = struct {
    object: runtime.Value,
    realm: runtime.Value,
    security_calls: usize = 0,
    interface_calls: usize = 0,
};

fn same(left: runtime.Value, right: runtime.Value) bool {
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}

const Host = struct {
    fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
        const state: *State = @ptrCast(@alignCast(userdata));
        return if (same(value, state.object) or same(value, state.realm)) .object else .number;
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

    fn platform(userdata: *anyopaque, value: runtime.Value) runtime.Error!bool {
        const state: *State = @ptrCast(@alignCast(userdata));
        return same(value, state.object);
    }

    fn implements(userdata: *anyopaque, object: runtime.Value, identifier: runtime.PropertyKey) runtime.Error!bool {
        const state: *State = @ptrCast(@alignCast(userdata));
        if (!same(object, state.object)) return false;
        state.interface_calls += 1;
        return std.mem.eql(u8, identifier, "Parent") or std.mem.eql(u8, identifier, "Child");
    }

    fn realm(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
        const state: *State = @ptrCast(@alignCast(userdata));
        if (same(value, state.object)) return state.realm;
        return error.TypeError;
    }

    fn security(userdata: *anyopaque, _: runtime.Value, _: runtime.PropertyKey, _: runtime.SecurityOperation) runtime.Error!void {
        const state: *State = @ptrCast(@alignCast(userdata));
        state.security_calls += 1;
    }
};

fn adapter(state: *State) runtime.Adapter {
    return .{
        .userdata = @ptrCast(state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isPlatformObject = Host.platform,
        .implementsInterface = Host.implements,
        .getRealm = Host.realm,
        .securityCheck = Host.security,
    };
}

test "P0 WHATWG #L707 inclusive interface membership and #L802 qualified name" {
    var object_marker: u8 = 0;
    var realm_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .realm = .{ .handle = @ptrCast(&realm_marker) },
    };
    const host = adapter(&state);

    const checked = try runtime.implementationCheck(&host, state.object, "Parent", "member", .method);
    try std.testing.expect(same(checked, state.object));
    try std.testing.expectEqual(@as(usize, 1), state.security_calls);
    try std.testing.expectEqual(@as(usize, 1), state.interface_calls);
    try std.testing.expectError(
        error.TypeError,
        runtime.implementationCheck(&host, .{ .handle = @ptrCast(&primitive_marker) }, "Parent", "member", .method),
    );

    const plain = try runtime.qualifiedInterfaceName(std.testing.allocator, "Child", null);
    defer std.testing.allocator.free(plain);
    try std.testing.expectEqualStrings("Child", plain);
    const qualified = try runtime.qualifiedInterfaceName(std.testing.allocator, "Child", "Namespace");
    defer std.testing.allocator.free(qualified);
    try std.testing.expectEqualStrings("Namespace.Child", qualified);
    try std.testing.expectError(error.TypeError, runtime.qualifiedInterfaceName(std.testing.allocator, "", null));
}

test "P0 WHATWG #L10079 #L10094 exposure intersection keeps wildcard and names distinct" {
    try std.testing.expect(runtime.exposureSetContains(.all, "Window"));
    try std.testing.expect(!runtime.exposureSetContains(.{ .names = &.{"Worker"} }, "Window"));
    var output: [2]runtime.PropertyKey = undefined;
    const intersection = try runtime.intersectExposureSets(
        .{ .names = &.{ "Window", "Worker" } },
        .{ .names = &.{ "Worker", "Worklet" } },
        output[0..],
    );
    switch (intersection) {
        .names => |names| try std.testing.expectEqualStrings("Worker", names[0]),
        .all => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqualDeep(runtime.ExposureSet{ .names = &.{ "Window", "Worker" } }, try runtime.intersectExposureSets(.{ .names = &.{ "Window", "Worker" } }, .all, output[0..]));
}
