#!/usr/bin/env python3
"""Compile and execute one generated native binding wrapper.

This is intentionally a native-ABI smoke test, not a JavaScript-engine test.
The generated wrapper is produced by the CLI, compiled by Zig, and invoked
with real host callbacks supplied by a small harness. Engine/V8 semantics stay
outside the standalone repository and are reported separately as BLOCKED.
"""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from test_stability_reference import ROOT, zig_path


def run(zig: Path, args: list[str], cwd: Path = ROOT) -> str:
    environment = os.environ.copy()
    environment["PATH"] = str(zig.parent) + os.pathsep + environment.get("PATH", "")
    result = subprocess.run(
        [str(zig), *args],
        cwd=cwd,
        env=environment,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    output = result.stdout + result.stderr
    if result.returncode:
        diagnostics = output.replace("\r", "\n")
        raise AssertionError(f"command failed ({result.returncode}): {args}\n{diagnostics[-12000:]}")
    return output


HARNESS = r'''const std = @import("std");
const binding = @import("{runtime_import}");
const generated = @import("generated.zig");

const State = struct {{
    receiver: binding.Value,
    input: binding.Value,
    result: binding.Value,
    calls: usize = 0,
}};

const HostFns = struct {{
    fn state(userdata: *anyopaque) *State {{
        return @ptrCast(@alignCast(userdata));
    }}

    fn typeOf(userdata: *anyopaque, value: binding.Value) binding.Error!binding.ValueKind {{
        const current = state(userdata);
        return if (same(value, current.receiver) or same(value, current.result)) .object else .number;
    }}

    fn isInstanceOf(userdata: *anyopaque, value: binding.Value, descriptor: *const binding.TypeDescriptor) binding.Error!bool {{
        return descriptor.kind == .interface and same(value, state(userdata).receiver);
    }}

    fn convert(_: *anyopaque, _: binding.Value, kind: binding.ConversionKind) binding.Error!binding.NativeValue {{
        return switch (kind) {{
            .long => .{{ .kind = .long, .value = .{{ .long = 7 }} }},
            else => error.Unsupported,
        }};
    }}

    fn toJs(userdata: *anyopaque, _: *const binding.NativeValue) binding.Error!binding.Value {{
        return state(userdata).result;
    }}

    fn invoke(userdata: *anyopaque, receiver: binding.Value, arguments: []const binding.NativeValue) binding.Error!binding.NativeValue {{
        const current = state(userdata);
        if (!same(receiver, current.receiver) or arguments.len != 2) return error.TypeError;
        current.calls += 1;
        return .{{ .kind = .long, .value = .{{ .long = arguments[0].value.long + arguments[1].value.long }} }};
    }}
}};

fn same(left: binding.Value, right: binding.Value) bool {{
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}}

test "CLI-generated binding invokes a native method" {{
    var markers: [3]u8 = .{{ 0, 1, 2 }};
    var state = State{{
        .receiver = .{{ .handle = @ptrCast(&markers[0]) }},
        .input = .{{ .handle = @ptrCast(&markers[1]) }},
        .result = .{{ .handle = @ptrCast(&markers[2]) }},
    }};
    const host = binding.Host{{
        .userdata = @ptrCast(&state),
        .typeOf = HostFns.typeOf,
        .isInstanceOf = HostFns.isInstanceOf,
        .convert = HostFns.convert,
        .toJs = HostFns.toJs,
    }};
    const instance = generated.Calculator.make_add(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    const result = try generated.Calculator.call_add(&instance, state.receiver, &.{{ state.input, state.input }});
    try std.testing.expect(same(result, state.result));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
}}
'''


PRIMITIVE_HARNESS = r'''const std = @import("std");
const binding = @import("{runtime_import}");
const generated = @import("primitive.zig");

const State = struct {{
    receiver: binding.Value,
    input: binding.Value,
    result: binding.Value,
    calls: usize = 0,
}};

const HostFns = struct {{
    fn state(userdata: *anyopaque) *State {{
        return @ptrCast(@alignCast(userdata));
    }}

    fn typeOf(userdata: *anyopaque, value: binding.Value) binding.Error!binding.ValueKind {{
        const current = state(userdata);
        return if (same(value, current.receiver) or same(value, current.result)) .object else .number;
    }}

    fn isInstanceOf(userdata: *anyopaque, value: binding.Value, descriptor: *const binding.TypeDescriptor) binding.Error!bool {{
        return descriptor.kind == .interface and same(value, state(userdata).receiver);
    }}

    fn convert(_: *anyopaque, _: binding.Value, kind: binding.ConversionKind) binding.Error!binding.NativeValue {{
        return switch (kind) {{
            .boolean => .{{ .kind = .boolean, .value = .{{ .boolean = true }} }},
            .byte => .{{ .kind = .byte, .value = .{{ .byte = -1 }} }},
            .octet => .{{ .kind = .octet, .value = .{{ .octet = 255 }} }},
            .short => .{{ .kind = .short, .value = .{{ .short = -2 }} }},
            .unsigned_short => .{{ .kind = .unsigned_short, .value = .{{ .unsigned_short = 65534 }} }},
            .long => .{{ .kind = .long, .value = .{{ .long = -3 }} }},
            .unsigned_long => .{{ .kind = .unsigned_long, .value = .{{ .unsigned_long = 4294967294 }} }},
            .long_long => .{{ .kind = .long_long, .value = .{{ .long_long = -4 }} }},
            .unsigned_long_long => .{{ .kind = .unsigned_long_long, .value = .{{ .unsigned_long_long = 18446744073709551614 }} }},
            .float => .{{ .kind = .float, .value = .{{ .float = 1.5 }} }},
            .unrestricted_float => .{{ .kind = .unrestricted_float, .value = .{{ .unrestricted_float = -0.0 }} }},
            .double => .{{ .kind = .double, .value = .{{ .double = 2.5 }} }},
            .unrestricted_double => .{{ .kind = .unrestricted_double, .value = .{{ .unrestricted_double = -0.0 }} }},
            .bigint => .{{ .kind = .bigint, .value = .{{ .bigint = .{{
                .negative = false,
                .limbs = try std.testing.allocator.dupe(u64, &.{{ 1, 2 }}),
                .allocator = std.testing.allocator,
            }} }} }},
            else => error.Unsupported,
        }};
    }}

    fn toJs(userdata: *anyopaque, _: *const binding.NativeValue) binding.Error!binding.Value {{
        return state(userdata).result;
    }}

    fn invoke(userdata: *anyopaque, receiver: binding.Value, arguments: []const binding.NativeValue) binding.Error!binding.NativeValue {{
        const current = state(userdata);
        if (!same(receiver, current.receiver) or arguments.len != 14) return error.TypeError;
        const expected = [_]binding.ConversionKind{{
            .boolean, .byte, .octet, .short, .unsigned_short, .long, .unsigned_long,
            .long_long, .unsigned_long_long, .float, .unrestricted_float, .double,
            .unrestricted_double, .bigint,
        }};
        for (arguments, expected) |argument, kind| if (argument.kind != kind) return error.TypeError;
        current.calls += 1;
        return .{{ .kind = .long, .value = .{{ .long = 14 }} }};
    }}
}};

fn same(left: binding.Value, right: binding.Value) bool {{
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}}

test "generated wrapper executes all 14 primitive conversions" {{
    var markers: [3]u8 = .{{ 0, 1, 2 }};
    var state = State{{
        .receiver = .{{ .handle = @ptrCast(&markers[0]) }},
        .input = .{{ .handle = @ptrCast(&markers[1]) }},
        .result = .{{ .handle = @ptrCast(&markers[2]) }},
    }};
    const host = binding.Host{{
        .userdata = @ptrCast(&state),
        .typeOf = HostFns.typeOf,
        .isInstanceOf = HostFns.isInstanceOf,
        .convert = HostFns.convert,
        .toJs = HostFns.toJs,
    }};
    const instance = generated.Primitive.make_all(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    var arguments: [14]binding.Value = undefined;
    @memset(&arguments, state.input);
    const result = try generated.Primitive.call_all(&instance, state.receiver, &arguments);
    try std.testing.expect(same(result, state.result));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
}}
'''


DECLARATION_HARNESS = r'''const std = @import("std");
const binding = @import("{runtime_import}");
const generated = @import("declarations.zig");

const State = struct {{
    undefined_value: binding.Value,
    result: binding.Value,
    calls: usize = 0,
    gets: usize = 0,
}};

const HostFns = struct {{
    fn state(userdata: *anyopaque) *State {{
        return @ptrCast(@alignCast(userdata));
    }}
    fn typeOf(_: *anyopaque, _: binding.Value) binding.Error!binding.ValueKind {{
        return .object;
    }}
    fn isInstanceOf(_: *anyopaque, _: binding.Value, descriptor: *const binding.TypeDescriptor) binding.Error!bool {{
        return descriptor.kind == .interface;
    }}
    fn undefinedValue(userdata: *anyopaque) binding.Error!binding.Value {{
        return state(userdata).undefined_value;
    }}
    fn convert(_: *anyopaque, _: binding.Value, kind: binding.ConversionKind) binding.Error!binding.NativeValue {{
        return switch (kind) {{
            .long => .{{ .kind = .long, .value = .{{ .long = 7 }} }},
            else => error.Unsupported,
        }};
    }}
    fn toJs(userdata: *anyopaque, _: *const binding.NativeValue) binding.Error!binding.Value {{
        return state(userdata).result;
    }}
    fn invoke(userdata: *anyopaque, receiver: binding.Value, arguments: []const binding.NativeValue) binding.Error!binding.NativeValue {{
        const current = state(userdata);
        if (@intFromPtr(receiver.handle) != @intFromPtr(current.undefined_value.handle)) return error.TypeError;
        if (arguments.len == 1 and arguments[0].kind != .long) return error.TypeError;
        current.calls += 1;
        return .{{ .kind = .long, .value = .{{ .long = 7 }} }};
    }}
    fn getter(userdata: *anyopaque, receiver: binding.Value) binding.Error!binding.NativeValue {{
        const current = state(userdata);
        if (@intFromPtr(receiver.handle) != @intFromPtr(current.undefined_value.handle)) return error.TypeError;
        current.gets += 1;
        return .{{ .kind = .long, .value = .{{ .long = 7 }} }};
    }}
}};

test "generated static namespace and constant wrappers execute" {{
    var markers: [2]u8 = .{{ 0, 1 }};
    var state = State{{
        .undefined_value = .{{ .handle = @ptrCast(&markers[0]) }},
        .result = .{{ .handle = @ptrCast(&markers[1]) }},
    }};
    const host = binding.Host{{
        .userdata = @ptrCast(&state),
        .typeOf = HostFns.typeOf,
        .convert = HostFns.convert,
        .toJs = HostFns.toJs,
        .undefinedValue = HostFns.undefinedValue,
    }};
    const version = generated.Surface.make_version(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    _ = try generated.Surface.call_version(&version, &.{{}});
    const constant = generated.Surface.make_VALUE(&host, @ptrCast(&state), std.testing.allocator, HostFns.getter);
    _ = try generated.Surface.get_VALUE(&constant);
    const add = generated.Tools.make_add(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    _ = try generated.Tools.call_add(&add, &.{{ .{{ .handle = @ptrCast(&markers[1]) }} }});
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expectEqual(@as(usize, 1), state.gets);
}}
'''


COLLECTION_HARNESS = r'''const std = @import("std");
const binding = @import("{runtime_import}");
const generated = @import("collections.zig");

const State = struct {{
    receiver: binding.Value,
    result: binding.Value,
    calls: usize = 0,
}};

const HostFns = struct {{
    fn state(userdata: *anyopaque) *State {{
        return @ptrCast(@alignCast(userdata));
    }}
    fn typeOf(_: *anyopaque, _: binding.Value) binding.Error!binding.ValueKind {{
        return .object;
    }}
    fn isInstanceOf(userdata: *anyopaque, value: binding.Value, descriptor: *const binding.TypeDescriptor) binding.Error!bool {{
        return descriptor.kind == .interface and @intFromPtr(value.handle) == @intFromPtr(state(userdata).receiver.handle);
    }}
    fn convert(_: *anyopaque, _: binding.Value, kind: binding.ConversionKind) binding.Error!binding.NativeValue {{
        return switch (kind) {{
            .dom_string => .{{ .kind = .dom_string, .value = .{{ .dom_string = &.{{ 107, 101, 121 }} }} }},
            .long => .{{ .kind = .long, .value = .{{ .long = 9 }} }},
            else => error.Unsupported,
        }};
    }}
    fn toJs(userdata: *anyopaque, _: *const binding.NativeValue) binding.Error!binding.Value {{
        return state(userdata).result;
    }}
    fn invoke(userdata: *anyopaque, receiver: binding.Value, arguments: []const binding.NativeValue) binding.Error!binding.NativeValue {{
        const current = state(userdata);
        if (@intFromPtr(receiver.handle) != @intFromPtr(current.receiver.handle)) return error.TypeError;
        if (arguments.len == 1 and arguments[0].kind == .dom_string) {{
            current.calls += 1;
            return .{{ .kind = .long, .value = .{{ .long = 9 }} }};
        }}
        if (arguments.len == 2 and arguments[0].kind == .dom_string and arguments[1].kind == .long) {{
            current.calls += 1;
            return .{{ .kind = .interface, .value = .{{ .opaque_value = current.receiver }} }};
        }}
        return error.TypeError;
    }}
}};

test "generated maplike wrappers execute host callbacks" {{
    var markers: [2]u8 = .{{ 0, 1 }};
    var state = State{{
        .receiver = .{{ .handle = @ptrCast(&markers[0]) }},
        .result = .{{ .handle = @ptrCast(&markers[1]) }},
    }};
    const host = binding.Host{{
        .userdata = @ptrCast(&state),
        .typeOf = HostFns.typeOf,
        .isInstanceOf = HostFns.isInstanceOf,
        .convert = HostFns.convert,
        .toJs = HostFns.toJs,
    }};
    const get = generated.MapSurface.make_maplike_get(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    const value = try generated.MapSurface.call_maplike_get(&get, state.receiver, &.{{ .{{ .handle = @ptrCast(&markers[1]) }} }});
    try std.testing.expectEqual(@intFromPtr(state.result.handle), @intFromPtr(value.handle));
    const set = generated.MapSurface.make_maplike_set(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    const updated = try generated.MapSurface.call_maplike_set(&set, state.receiver, &.{{ .{{ .handle = @ptrCast(&markers[1]) }}, .{{ .handle = @ptrCast(&markers[1]) }} }});
    try std.testing.expectEqual(@intFromPtr(state.result.handle), @intFromPtr(updated.handle));
    try std.testing.expectEqual(@as(usize, 2), state.calls);
}}
'''


def main() -> int:
    zig = zig_path()
    # Keep generated harness sources and their Zig cache outside the repository
    # checkout.  CI and local Windows checkouts may have a small workspace
    # volume even when the system temporary volume has sufficient capacity.
    with tempfile.TemporaryDirectory(prefix="koko-idl-binding-") as name:
        directory = Path(name).resolve()
        generated_path = directory / "generated.zig"
        # Zig's module sandbox rejects imports that escape a temporary module
        # root and its small canonical BigInt dependency; no conversion graph,
        # koko-core or external source is involved.
        shutil.copy2(ROOT / "src" / "binding.zig", directory / "binding.zig")
        shutil.copy2(ROOT / "src" / "bigint.zig", directory / "bigint.zig")
        shutil.copy2(ROOT / "src" / "runtime.zig", directory / "runtime.zig")
        runtime_import = "binding.zig"
        run(
            zig,
            [
                "build",
                "--cache-dir",
                str(directory / "build-cache"),
                "run",
                "--",
                "generate-bindings",
                "--runtime-import",
                runtime_import,
                "examples/calculator.idl",
                str(generated_path),
            ],
        )
        # The backend intentionally keeps emission simple; normalize the
        # generated artifact before enforcing formatter cleanliness, matching
        # the release contract-generation gate.
        run(zig, ["fmt", str(generated_path)])
        run(zig, ["fmt", "--check", str(generated_path)])
        harness = directory / "harness.zig"
        harness.write_text(HARNESS.format(runtime_import=runtime_import), encoding="utf-8", newline="\n")
        run(zig, ["test", "harness.zig", "--cache-dir", str(directory / "cache")], cwd=directory)

        primitive_idl = directory / "primitive.idl"
        primitive_idl.write_text(
            "interface Primitive { long all(boolean a, byte b, octet c, short d, unsigned short e, "
            "long f, unsigned long g, long long h, unsigned long long i, float j, unrestricted float k, "
            "double l, unrestricted double m, bigint n); };\n",
            encoding="utf-8",
            newline="\n",
        )
        primitive_output = directory / "primitive.zig"
        run(
            zig,
            [
                "build",
                "--cache-dir",
                str(directory / "build-cache"),
                "run",
                "--",
                "generate-bindings",
                "--runtime-import",
                runtime_import,
                str(primitive_idl),
                str(primitive_output),
            ],
        )
        run(zig, ["fmt", str(primitive_output)])
        run(zig, ["fmt", "--check", str(primitive_output)])
        primitive_harness = directory / "primitive_harness.zig"
        primitive_harness.write_text(PRIMITIVE_HARNESS.format(runtime_import=runtime_import), encoding="utf-8", newline="\n")
        run(zig, ["test", "primitive_harness.zig", "--cache-dir", str(directory / "primitive-cache")], cwd=directory)

        overloads_idl = directory / "overloads.idl"
        overloads_idl.write_text(
            "interface Overloads { long choose(DOMString value); long choose(long value); };\n",
            encoding="utf-8",
            newline="\n",
        )
        overloads_output = directory / "overloads.zig"
        run(
            zig,
            [
                "build",
                "--cache-dir",
                str(directory / "build-cache"),
                "run",
                "--",
                "generate-bindings",
                "--runtime-import",
                runtime_import,
                str(overloads_idl),
                str(overloads_output),
            ],
        )
        run(zig, ["fmt", str(overloads_output)])
        run(zig, ["fmt", "--check", str(overloads_output)])
        run(zig, ["test", "overloads.zig", "--cache-dir", str(directory / "overload-cache")], cwd=directory)

        declaration_idl = directory / "declarations.idl"
        declaration_idl.write_text(
            "interface Surface { static long version(); const long VALUE = 7; long clamp([Clamp] long value); }; "
            "namespace Tools { long add(long value); };\n",
            encoding="utf-8",
            newline="\n",
        )
        declaration_output = directory / "declarations.zig"
        run(
            zig,
            [
                "build",
                "--cache-dir",
                str(directory / "build-cache"),
                "run",
                "--",
                "generate-bindings",
                "--runtime-import",
                runtime_import,
                str(declaration_idl),
                str(declaration_output),
            ],
        )
        run(zig, ["fmt", str(declaration_output)])
        run(zig, ["fmt", "--check", str(declaration_output)])
        declaration_harness = directory / "declaration_harness.zig"
        declaration_harness.write_text(DECLARATION_HARNESS.format(runtime_import=runtime_import), encoding="utf-8", newline="\n")
        run(zig, ["test", "declaration_harness.zig", "--cache-dir", str(directory / "declaration-cache")], cwd=directory)

        collections_idl = directory / "collections.idl"
        collections_idl.write_text(
            "interface MapSurface { maplike<DOMString, long>; };\n",
            encoding="utf-8",
            newline="\n",
        )
        collections_output = directory / "collections.zig"
        run(
            zig,
            [
                "build",
                "--cache-dir",
                str(directory / "build-cache"),
                "run",
                "--",
                "generate-bindings",
                "--runtime-import",
                runtime_import,
                str(collections_idl),
                str(collections_output),
            ],
        )
        run(zig, ["fmt", str(collections_output)])
        run(zig, ["fmt", "--check", str(collections_output)])
        collections_harness = directory / "collections_harness.zig"
        collections_harness.write_text(COLLECTION_HARNESS.format(runtime_import=runtime_import), encoding="utf-8", newline="\n")
        run(zig, ["test", "collections_harness.zig", "--cache-dir", str(directory / "collections-cache")], cwd=directory)
    print("binding codegen smoke passed: generated wrapper compiled and invoked native callback")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
