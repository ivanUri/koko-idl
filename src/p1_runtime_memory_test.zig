const std = @import("std");
const runtime = @import("runtime.zig");

const ScopeState = struct {
    scope: ?*runtime.CleanupScope = null,
    events: [8]u8 = undefined,
    count: usize = 0,
};

const ScopeAction = struct {
    state: *ScopeState,
    id: u8,
    reenter: bool = false,

    fn release(userdata: *anyopaque) void {
        const self: *@This() = @ptrCast(@alignCast(userdata));
        self.state.events[self.state.count] = self.id;
        self.state.count += 1;
        if (self.reenter) self.state.scope.?.rollback();
    }
};

test "P1 runtime cleanup scope rolls back LIFO, disarms and tolerates reentry" {
    var state = ScopeState{};
    var actions: [3]runtime.CleanupScope.Action = undefined;
    var scope = runtime.CleanupScope.init(actions[0..]);
    state.scope = &scope;

    var first = ScopeAction{ .state = &state, .id = 1 };
    var second = ScopeAction{ .state = &state, .id = 2, .reenter = true };
    var third = ScopeAction{ .state = &state, .id = 3 };
    _ = try scope.push(@ptrCast(&first), ScopeAction.release);
    _ = try scope.push(@ptrCast(&second), ScopeAction.release);
    const third_index = try scope.push(@ptrCast(&third), ScopeAction.release);
    scope.disarm(third_index);

    scope.rollback();
    scope.rollback();
    try std.testing.expectEqual(@as(usize, 2), state.count);
    try std.testing.expectEqualSlices(u8, &.{ 2, 1 }, state.events[0..state.count]);
}

test "P1 runtime cleanup scope reports fixed capacity without dropping prior actions" {
    var state = ScopeState{};
    var actions: [1]runtime.CleanupScope.Action = undefined;
    var scope = runtime.CleanupScope.init(actions[0..]);
    var first = ScopeAction{ .state = &state, .id = 7 };
    var second = ScopeAction{ .state = &state, .id = 8 };
    _ = try scope.push(@ptrCast(&first), ScopeAction.release);
    try std.testing.expectError(error.ResourceLimit, scope.push(@ptrCast(&second), ScopeAction.release));
    scope.deinit();
    try std.testing.expectEqualSlices(u8, &.{7}, state.events[0..state.count]);
}

test "P1 borrowed and owned promise cleanup is one-shot" {
    const State = struct { releases: usize = 0 };
    const Mock = struct {
        fn release(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            const state: *@TypeOf(State{}) = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
    };

    var state = State{};
    var marker: u8 = 0;
    const promise = runtime.Value{ .handle = @ptrCast(&marker) };
    var resolution = runtime.PromiseResolution{
        .promise = promise,
        .lifetime = .owned,
        .release = Mock.release,
    };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = struct {
            fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                return .object;
            }
        }.typeOf,
        .toNumber = struct {
            fn toNumber(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                return 0;
            }
        }.toNumber,
        .toStringUtf16 = struct {
            fn toStringUtf16(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
                return &.{};
            }
        }.toStringUtf16,
        .get = struct {
            fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
        }.get,
        .call = struct {
            fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
        }.call,
    };

    runtime.releasePromiseResolution(&adapter, &resolution);
    runtime.releasePromiseResolution(&adapter, &resolution);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expect(resolution.release == null);

    var borrowed = runtime.PromiseResolution{
        .promise = promise,
        .lifetime = .borrowed,
        .release = null,
    };
    runtime.releasePromiseResolution(&adapter, &borrowed);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}
