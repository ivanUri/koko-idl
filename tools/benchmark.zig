const std = @import("std");
const builtin = @import("builtin");
const idl = @import("koko_idl");

fn lessThan(_: void, left: i96, right: i96) bool {
    return left < right;
}

fn hashBytes(bytes: []const u8) u64 {
    var result: u64 = 14695981039346656037;
    for (bytes) |byte| {
        result ^= byte;
        result *%= 1099511628211;
    }
    return result;
}

fn median(values: []i96) i96 {
    std.mem.sort(i96, values, {}, lessThan);
    return values[values.len / 2];
}

const StageResult = struct {
    median_elapsed_ns: i96,
    median_ns_per_iteration: i96,
    min_elapsed_ns: i96,
    max_elapsed_ns: i96,
    checksum: u64,
};

fn reportStage(name: []const u8, result: StageResult) void {
    std.debug.print(
        "\"{s}\":{{\"median_elapsed_ns\":{d},\"median_ns_per_iteration\":{d},\"min_elapsed_ns\":{d},\"max_elapsed_ns\":{d},\"checksum\":{d}}}",
        .{ name, result.median_elapsed_ns, result.median_ns_per_iteration, result.min_elapsed_ns, result.max_elapsed_ns, result.checksum },
    );
}

fn benchmarkParse(init: std.process.Init, source: []const u8, iterations: usize, samples: usize) !StageResult {
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const document = try idl.parser.parseDocument(arena.allocator(), source);
            checksum +%= @as(u64, @intCast(document.definitions.len + 1));
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

fn benchmarkSemantic(init: std.process.Init, source: []const u8, iterations: usize, samples: usize) !StageResult {
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const document = try idl.parser.parseDocument(arena.allocator(), source);
            try idl.semantic.analyze(document);
            checksum +%= @as(u64, @intCast(document.definitions.len + 1));
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

const ConversionMock = struct {
    fn typeOf(_: *anyopaque, _: idl.runtime.Value) idl.runtime.Error!idl.runtime.ValueKind {
        return .number;
    }

    fn number(userdata: *anyopaque, _: idl.runtime.Value) idl.runtime.Error!f64 {
        const marker: *u8 = @ptrCast(@alignCast(userdata));
        return 257.0 + @as(f64, @floatFromInt(marker.* & 7));
    }

    fn string(_: *anyopaque, _: idl.runtime.Value, _: std.mem.Allocator) idl.runtime.Error![]u16 {
        return &.{};
    }

    fn get(_: *anyopaque, _: idl.runtime.Value, _: idl.runtime.PropertyKey) idl.runtime.Error!idl.runtime.Value {
        return error.Unsupported;
    }

    fn call(_: *anyopaque, _: idl.runtime.Value, _: idl.runtime.Value, _: []const idl.runtime.Value) idl.runtime.Error!idl.runtime.Value {
        return error.Unsupported;
    }
};

fn benchmarkConversion(init: std.process.Init, iterations: usize, samples: usize) !StageResult {
    var marker: u8 = 0;
    const value = idl.runtime.Value{ .handle = @ptrCast(&marker) };
    const adapter = idl.runtime.Adapter{
        .userdata = @ptrCast(&marker),
        .typeOf = ConversionMock.typeOf,
        .toNumber = ConversionMock.number,
        .toStringUtf16 = ConversionMock.string,
        .get = ConversionMock.get,
        .call = ConversionMock.call,
    };
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            marker +%= 1;
            const converted = try idl.conversion.numericValue(&adapter, value, .{ .integer = .{ .target = .byte, .mode = .modulo } });
            switch (converted) {
                .byte => |number| checksum +%= @as(u64, @intCast(number)),
                else => return error.UnexpectedConversionResult,
            }
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    std.mem.doNotOptimizeAway(checksum);
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

fn benchmarkIr(init: std.process.Init, source: []const u8, iterations: usize, samples: usize) !StageResult {
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const document = try idl.parser.parseDocument(arena.allocator(), source);
            try idl.semantic.analyze(document);
            const module = try idl.ir.lower(arena.allocator(), document);
            checksum +%= @as(u64, @intCast(module.definitions.len + 1));
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

fn benchmarkCodegen(init: std.process.Init, source: []const u8, iterations: usize, samples: usize) !StageResult {
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    var deterministic_hash: ?u64 = null;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const document = try idl.parser.parseDocument(arena.allocator(), source);
            try idl.semantic.analyze(document);
            const module = try idl.ir.lower(arena.allocator(), document);
            const generated = try idl.codegen.generateIR(arena.allocator(), module);
            const generated_hash = hashBytes(generated);
            if (deterministic_hash) |expected| {
                if (expected != generated_hash) return error.NonDeterministicCodegen;
            } else {
                deterministic_hash = generated_hash;
            }
            checksum +%= generated_hash;
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

fn benchmarkRuntimeAdapter(init: std.process.Init, iterations: usize, samples: usize) !StageResult {
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, _: idl.runtime.Value) idl.runtime.Error!idl.runtime.ValueKind {
            const marker: *u8 = @ptrCast(@alignCast(userdata));
            return if (marker.* & 1 == 0) .object else .number;
        }
        fn number(userdata: *anyopaque, _: idl.runtime.Value) idl.runtime.Error!f64 {
            const marker: *u8 = @ptrCast(@alignCast(userdata));
            return @floatFromInt(marker.*);
        }
        fn string(_: *anyopaque, _: idl.runtime.Value, _: std.mem.Allocator) idl.runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: idl.runtime.Value, _: idl.runtime.PropertyKey) idl.runtime.Error!idl.runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: idl.runtime.Value, _: idl.runtime.Value, _: []const idl.runtime.Value) idl.runtime.Error!idl.runtime.Value {
            return error.Unsupported;
        }
    };
    var marker: u8 = 0;
    const value = idl.runtime.Value{ .handle = @ptrCast(&marker) };
    const adapter = idl.runtime.Adapter{ .userdata = @ptrCast(&marker), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    var elapsed: [7]i96 = undefined;
    var checksum: u64 = 0;
    for (elapsed[0..samples]) |*sample| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            marker +%= 1;
            checksum ^= if (try idl.runtime.isObject(&adapter, value)) 1 else 0;
            checksum +%= @as(u64, @intFromFloat(try idl.runtime.toNumber(&adapter, value)));
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    std.mem.doNotOptimizeAway(checksum);
    const middle = median(elapsed[0..samples]);
    return .{ .median_elapsed_ns = middle, .median_ns_per_iteration = @divTrunc(middle, @as(i96, @intCast(iterations))), .min_elapsed_ns = elapsed[0], .max_elapsed_ns = elapsed[samples - 1], .checksum = checksum };
}

pub fn main(init: std.process.Init) !void {
    const source =
        "interface Base {}; interface Benchmark : Base { readonly attribute DOMString name; sequence<long> values(); long add(long a, long b); };" ++
        "dictionary Options { boolean enabled = true; sequence<DOMString> labels; };";
    const iterations: usize = 1000;
    const samples: usize = 7;
    const parse = try benchmarkParse(init, source, iterations, samples);
    const semantic = try benchmarkSemantic(init, source, iterations, samples);
    const conversion = try benchmarkConversion(init, iterations * 100, samples);
    const ir_lower = try benchmarkIr(init, source, iterations, samples);
    const codegen = try benchmarkCodegen(init, source, iterations, samples);
    const runtime = try benchmarkRuntimeAdapter(init, iterations * 10, samples);
    var suite_checksum = parse.checksum;
    for ([_]u64{ semantic.checksum, conversion.checksum, ir_lower.checksum, codegen.checksum, runtime.checksum }) |checksum| {
        suite_checksum ^= checksum;
        suite_checksum *%= 1099511628211;
    }
    std.debug.print("{{\"schema\":\"koko-idl-stability-v2\",\"zig\":\"{s}\",\"iterations\":{d},\"samples\":{d},\"input_bytes\":{d},\"input_checksum\":{d},\"stages\":{{", .{
        builtin.zig_version_string,
        iterations,
        samples,
        source.len,
        hashBytes(source),
    });
    reportStage("parse", parse);
    std.debug.print(",", .{});
    reportStage("semantic", semantic);
    std.debug.print(",", .{});
    reportStage("conversion", conversion);
    std.debug.print(",", .{});
    reportStage("ir_lower", ir_lower);
    std.debug.print(",", .{});
    reportStage("codegen", codegen);
    std.debug.print(",", .{});
    reportStage("runtime_adapter_dispatch", runtime);
    std.debug.print("}},\"suite_checksum\":{d}}}\n", .{suite_checksum});
}
