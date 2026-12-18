//! Independent async scheduler contract harness.
//!
//! This harness exercises the runtime-neutral PromiseObserver boundary and a
//! deliberately small host scheduler contract. It does not implement a
//! JavaScript event loop, Promise jobs, realms, or engine handles. The final
//! test is therefore an explicit BLOCKED marker, not a conformance claim.
const std = @import("std");
const runtime = @import("koko_runtime");

const SchedulerError = error{ WrongThread, QueueFull };
const Event = struct {
    observer: ?*runtime.PromiseObserver = null,
    settlement: ?runtime.PromiseSettlement = null,
};

const Scheduler = struct {
    owner: std.Thread.Id,
    queue: [4]Event = undefined,
    count: usize = 0,

    fn enqueue(self: *Scheduler, event: Event) SchedulerError!void {
        if (std.Thread.getCurrentId() != self.owner) return error.WrongThread;
        if (self.count == self.queue.len) return error.QueueFull;
        self.queue[self.count] = event;
        self.count += 1;
    }

    fn runOne(self: *Scheduler) (runtime.Error || SchedulerError)!void {
        if (std.Thread.getCurrentId() != self.owner) return error.WrongThread;
        if (self.count == 0) return error.QueueFull;
        const event = self.queue[0];
        for (1..self.count) |index| self.queue[index - 1] = self.queue[index];
        self.count -= 1;
        if (event.observer) |observer| {
            try observer.deliver(event.settlement.?);
        }
    }
};

const State = struct {
    callback_count: usize = 0,
    release_count: usize = 0,
    observed: [4]runtime.Value = undefined,
};

const Host = struct {
    fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        return .object;
    }

    fn toNumber(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        return 0;
    }

    fn toString(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
        return &.{};
    }

    fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
        return error.Unsupported;
    }

    fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
        return error.Unsupported;
    }

    fn onSettlement(userdata: *anyopaque, settlement: runtime.PromiseSettlement) runtime.Error!void {
        const state: *State = @ptrCast(@alignCast(userdata));
        state.callback_count += 1;
        state.observed[state.callback_count - 1] = settlement.value;
    }

    fn releaseSettlement(userdata: *anyopaque, _: *const runtime.PromiseSettlement) void {
        const state: *State = @ptrCast(@alignCast(userdata));
        state.release_count += 1;
    }
};

fn adapterFor(state: *State) runtime.Adapter {
    return .{
        .userdata = @ptrCast(state),
        .typeOf = Host.typeOf,
        .toNumber = Host.toNumber,
        .toStringUtf16 = Host.toString,
        .get = Host.get,
        .call = Host.call,
    };
}

const Worker = struct {
    scheduler: *Scheduler,
    rejected_for_wrong_thread: bool = false,

    fn run(self: *@This()) void {
        self.scheduler.enqueue(.{}) catch |err| {
            self.rejected_for_wrong_thread = err == error.WrongThread;
            return;
        };
    }
};

test "async scheduler contract rejects cancellation and late settlement" {
    var state = State{};
    var adapter = adapterFor(&state);
    var observer = runtime.PromiseObserver{
        .adapter = &adapter,
        .userdata = @ptrCast(&state),
        .onSettlement = Host.onSettlement,
    };

    observer.cancel();
    var marker: u8 = 1;
    try std.testing.expectError(error.TypeError, observer.deliver(.{
        .state = .fulfilled,
        .value = .{ .handle = @ptrCast(&marker) },
        .release = Host.releaseSettlement,
    }));
    try std.testing.expectEqual(@as(usize, 0), state.callback_count);
    try std.testing.expectEqual(@as(usize, 1), state.release_count);
}

test "async scheduler contract enforces owner thread affinity" {
    var scheduler = Scheduler{ .owner = std.Thread.getCurrentId() };
    try scheduler.enqueue(.{});

    var worker = Worker{ .scheduler = &scheduler };
    var thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    thread.join();

    try std.testing.expect(worker.rejected_for_wrong_thread);
    try std.testing.expectEqual(@as(usize, 1), scheduler.count);
}

test "async scheduler contract preserves FIFO settlement ordering" {
    var state = State{};
    var adapter = adapterFor(&state);
    var first = runtime.PromiseObserver{
        .adapter = &adapter,
        .userdata = @ptrCast(&state),
        .onSettlement = Host.onSettlement,
    };
    var second = runtime.PromiseObserver{
        .adapter = &adapter,
        .userdata = @ptrCast(&state),
        .onSettlement = Host.onSettlement,
    };
    var first_marker: u8 = 1;
    var second_marker: u8 = 2;
    var scheduler = Scheduler{ .owner = std.Thread.getCurrentId() };

    try scheduler.enqueue(.{
        .observer = &first,
        .settlement = .{ .state = .fulfilled, .value = .{ .handle = @ptrCast(&first_marker) }, .release = Host.releaseSettlement },
    });
    try scheduler.enqueue(.{
        .observer = &second,
        .settlement = .{ .state = .rejected, .value = .{ .handle = @ptrCast(&second_marker) }, .release = Host.releaseSettlement },
    });
    try scheduler.runOne();
    try scheduler.runOne();

    try std.testing.expectEqual(@as(usize, 2), state.callback_count);
    try std.testing.expectEqual(@as(usize, 2), state.release_count);
    try std.testing.expectEqual(@intFromPtr(&first_marker), @intFromPtr(state.observed[0].handle));
    try std.testing.expectEqual(@intFromPtr(&second_marker), @intFromPtr(state.observed[1].handle));
}

test "engine-bound settlement and microtask behavior is explicitly blocked" {
    std.debug.print("BLOCKED engine-bound: Promise jobs, realms, cancellation propagation, and microtask settlement require a real host engine\n", .{});
}
