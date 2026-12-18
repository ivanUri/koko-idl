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
        raise AssertionError(f"command failed ({result.returncode}): {args}\n{output[-4000:]}")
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
        .convert = HostFns.convert,
        .toJs = HostFns.toJs,
    }};
    const instance = generated.Calculator.make_add(&host, @ptrCast(&state), std.testing.allocator, HostFns.invoke);
    const result = try generated.Calculator.call_add(&instance, state.receiver, &.{{ state.input, state.input }});
    try std.testing.expect(same(result, state.result));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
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
    print("binding codegen smoke passed: generated wrapper compiled and invoked native callback")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
