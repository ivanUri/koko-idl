//! Executable binding wrapper backend.
//!
//! This backend emits the small, executable ABI in `binding.zig`. Native
//! callbacks are supplied by the embedding host; conversion, receiver checks,
//! cleanup and error propagation are performed by that ABI. Unsupported IDL
//! shapes are rejected instead of being emitted as inert declarations.

const std = @import("std");
const ast = @import("ast.zig");
const ir = @import("ir.zig");

pub const Error = ir.Error || error{ OutOfMemory, UnsupportedBindingType, InvalidBindingImport };

const BufferPolicy = struct { shared: bool, resizable: bool };

fn emit(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    try out.appendSlice(allocator, value);
}

fn emitStringLiteral(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) Error!void {
    try emit(out, allocator, "\"");
    for (value) |byte| switch (byte) {
        '"' => try emit(out, allocator, "\\\""),
        '\\' => try emit(out, allocator, "\\\\"),
        '\n' => try emit(out, allocator, "\\n"),
        '\r' => try emit(out, allocator, "\\r"),
        '\t' => try emit(out, allocator, "\\t"),
        0...8, 11...12, 14...31, 127...255 => {
            var encoded: [4]u8 = undefined;
            const text = std.fmt.bufPrint(&encoded, "\\x{X:0>2}", .{byte}) catch return error.OutOfMemory;
            try emit(out, allocator, text);
        },
        else => try out.append(allocator, byte),
    };
    try emit(out, allocator, "\"");
}

fn emitExtendedAttributes(out: *std.ArrayList(u8), allocator: std.mem.Allocator, attributes: []const ast.ExtendedAttribute, field_name: []const u8) Error!void {
    if (attributes.len == 0) return;
    try emit(out, allocator, ", .");
    try emit(out, allocator, field_name);
    try emit(out, allocator, " = &.{");
    for (attributes) |attribute| {
        try emit(out, allocator, " binding.ExtendedAttribute{ .name = ");
        try emitStringLiteral(out, allocator, attribute.name);
        if (attribute.value) |value| {
            try emit(out, allocator, ", .value = ");
            try emitStringLiteral(out, allocator, value);
        }
        if (attribute.arguments.len != 0) {
            try emit(out, allocator, ", .arguments = &.{");
            for (attribute.arguments) |argument| {
                try emit(out, allocator, " ");
                try emitStringLiteral(out, allocator, argument);
                try emit(out, allocator, ",");
            }
            try emit(out, allocator, " }");
        }
        try emit(out, allocator, " },");
    }
    try emit(out, allocator, " }");
}

fn isIdentifierSyntax(name: []const u8) bool {
    if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name[1..]) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    return true;
}

fn isKeyword(name: []const u8) bool {
    const keywords = .{ "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async", "await", "break", "callconv", "catch", "comptime", "const", "continue", "defer", "else", "enum", "errdefer", "error", "export", "extern", "fn", "for", "if", "inline", "noalias", "noinline", "nosuspend", "opaque", "or", "orelse", "packed", "pub", "resume", "return", "struct", "suspend", "test", "threadlocal", "try", "union", "unreachable", "usingnamespace", "var", "volatile", "while" };
    inline for (keywords) |keyword| if (std.mem.eql(u8, name, keyword)) return true;
    return false;
}

fn emitIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8) Error!void {
    if (isIdentifierSyntax(name) and !isKeyword(name)) return emit(out, allocator, name);
    try emit(out, allocator, "@\"");
    for (name) |byte| switch (byte) {
        '"' => try emit(out, allocator, "\\\""),
        '\\' => try emit(out, allocator, "\\\\"),
        '\n' => try emit(out, allocator, "\\n"),
        '\r' => try emit(out, allocator, "\\r"),
        else => try out.append(allocator, byte),
    };
    try emit(out, allocator, "\"");
}

fn hasAttribute(attributes: []const ast.ExtendedAttribute, name: []const u8) bool {
    for (attributes) |attribute| if (std.mem.eql(u8, attribute.name, name)) return true;
    return false;
}

fn numericPolicy(ty: ir.Type, extra: []const ast.ExtendedAttribute) Error![]const u8 {
    const clamp = hasAttribute(ty.extended_attributes, "Clamp") or hasAttribute(extra, "Clamp");
    const enforce_range = hasAttribute(ty.extended_attributes, "EnforceRange") or hasAttribute(extra, "EnforceRange");
    if (clamp and enforce_range) return error.UnsupportedBindingType;
    if (clamp) return "clamp";
    if (enforce_range) return "enforce_range";
    return "modulo";
}

fn stringPolicy(ty: ir.Type, extra: []const ast.ExtendedAttribute) []const u8 {
    return if (hasAttribute(ty.extended_attributes, "LegacyNullToEmptyString") or hasAttribute(extra, "LegacyNullToEmptyString"))
        "legacy_null_to_empty"
    else
        "normal";
}

fn namedConversionKind(module: ir.Module, name: []const u8) ?[]const u8 {
    for (module.dictionaries) |item| if (std.mem.eql(u8, item.name, name)) return "dictionary";
    for (module.enumerations) |item| if (std.mem.eql(u8, item.name, name)) return "enumeration";
    for (module.callbacks) |item| if (std.mem.eql(u8, item.name, name)) return "callback_function";
    for (module.interfaces) |item| {
        if (std.mem.eql(u8, item.name, name)) return if (item.callback) "callback_interface" else "interface";
    }
    return null;
}

fn namedInheritance(module: ir.Module, name: []const u8) ?[]const u8 {
    var fallback: ?[]const u8 = null;
    for (module.interfaces) |item| {
        if (std.mem.eql(u8, item.name, name)) {
            fallback = item.inheritance;
            if (!item.partial) return item.inheritance;
        }
    }
    for (module.dictionaries) |item| {
        if (std.mem.eql(u8, item.name, name)) {
            fallback = item.inheritance;
            if (!item.partial) return item.inheritance;
        }
    }
    return fallback;
}

fn namedDictionary(module: ir.Module, name: []const u8) ?ir.Dictionary {
    var fallback: ?ir.Dictionary = null;
    for (module.dictionaries) |item| {
        if (std.mem.eql(u8, item.name, name)) {
            fallback = item;
            if (!item.partial) return item;
        }
    }
    return fallback;
}

fn namedCallback(module: ir.Module, name: []const u8) ?ir.Callback {
    for (module.callbacks) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }
    return null;
}

fn namedCallbackInterfaceOperation(module: ir.Module, name: []const u8) ?ir.Operation {
    for (module.interfaces) |interface| {
        if (!interface.callback or !std.mem.eql(u8, interface.name, name)) continue;
        const members = if (interface.materialized) interface.effective_members else interface.members;
        for (members) |member| switch (member) {
            .operation => |operation| return operation,
            else => {},
        };
    }
    return null;
}

fn bufferPolicy(ty: ir.Type, extra: []const ast.ExtendedAttribute) BufferPolicy {
    return .{
        .shared = hasAttribute(ty.extended_attributes, "AllowShared") or hasAttribute(extra, "AllowShared"),
        .resizable = hasAttribute(ty.extended_attributes, "AllowResizable") or hasAttribute(extra, "AllowResizable"),
    };
}

fn emitBufferPolicy(out: *std.ArrayList(u8), allocator: std.mem.Allocator, policy: BufferPolicy, field_name: []const u8) Error!void {
    if (!policy.shared and !policy.resizable) return;
    try emit(out, allocator, ", .");
    try emit(out, allocator, field_name);
    try emit(out, allocator, " = .{");
    if (policy.shared) try emit(out, allocator, " .allow_shared = true,");
    if (policy.resizable) try emit(out, allocator, " .allow_resizable = true,");
    try emit(out, allocator, " }");
}

fn conversionKind(module: ir.Module, ty: ir.Type) Error![]const u8 {
    return switch (ty.kind) {
        .undefined => "undefined",
        .boolean => "boolean",
        .byte => "byte",
        .octet => "octet",
        .short => "short",
        .unsigned_short => "unsigned_short",
        .long => "long",
        .unsigned_long => "unsigned_long",
        .long_long => "long_long",
        .unsigned_long_long => "unsigned_long_long",
        .float => "float",
        .unrestricted_float => "unrestricted_float",
        .double => "double",
        .unrestricted_double => "unrestricted_double",
        .bigint => "bigint",
        .dom_string => "dom_string",
        .byte_string => "byte_string",
        .usv_string => "usv_string",
        .array_buffer => "array_buffer",
        .data_view => "data_view",
        .array_buffer_view => "array_buffer_view",
        .buffer_source => "buffer_source",
        .typed_array => if (std.mem.eql(u8, ty.name, "Int8Array")) "int8_array" else if (std.mem.eql(u8, ty.name, "Uint8Array")) "uint8_array" else if (std.mem.eql(u8, ty.name, "Uint8ClampedArray")) "uint8_clamped_array" else if (std.mem.eql(u8, ty.name, "Int16Array")) "int16_array" else if (std.mem.eql(u8, ty.name, "Uint16Array")) "uint16_array" else if (std.mem.eql(u8, ty.name, "Int32Array")) "int32_array" else if (std.mem.eql(u8, ty.name, "Uint32Array")) "uint32_array" else if (std.mem.eql(u8, ty.name, "Float16Array")) "float16_array" else if (std.mem.eql(u8, ty.name, "Float32Array")) "float32_array" else if (std.mem.eql(u8, ty.name, "Float64Array")) "float64_array" else if (std.mem.eql(u8, ty.name, "BigInt64Array")) "bigint64_array" else if (std.mem.eql(u8, ty.name, "BigUint64Array")) "biguint64_array" else if (std.mem.eql(u8, ty.name, "SharedArrayBuffer")) "shared_array_buffer" else error.UnsupportedBindingType,
        .sequence => "sequence",
        .frozen_array => "frozen_array",
        .observable_array => "observable_array",
        .record => "record",
        .promise => "promise",
        .union_type => "union_type",
        .named => if (std.mem.eql(u8, ty.name, "Function") or std.mem.eql(u8, ty.name, "VoidFunction")) "callback_function" else namedConversionKind(module, ty.name) orelse error.UnsupportedBindingType,
        .object => "object",
        .any => "any",
        .symbol => "symbol",
    };
}

/// Emit the complete recursive type descriptor alongside the flattened ABI
/// kind.  The latter remains useful for fast dispatch, while this descriptor
/// carries generic element/key/value types, union branches, typedef identity,
/// nullability, and source extended attributes to the host conversion layer.
fn emitTypeDescriptor(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, ty: ir.Type) Error!void {
    return emitTypeDescriptorDepth(out, allocator, module, ty, 0, false);
}

fn emitTypeDescriptorWithUndefined(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, ty: ir.Type) Error!void {
    return emitTypeDescriptorDepth(out, allocator, module, ty, 0, true);
}

fn emitTypeDescriptorDepth(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, ty: ir.Type, depth: usize, allows_undefined: bool) Error!void {
    // IR types are normally finite after semantic typedef-cycle validation,
    // but hand-built modules and recursive callback schemas can still feed a
    // backend cyclic data. Fail deterministically before stack exhaustion.
    if (depth >= 256) return error.UnsupportedBindingType;
    const kind = try conversionKind(module, ty);
    try emit(out, allocator, ".{ .kind = .");
    try emit(out, allocator, kind);
    if (ty.nullable) try emit(out, allocator, ", .nullable = true");
    if (allows_undefined) try emit(out, allocator, ", .allows_undefined = true");
    const type_numeric_policy = try numericPolicy(ty, &.{});
    if (!std.mem.eql(u8, type_numeric_policy, "modulo")) {
        try emit(out, allocator, ", .numeric_policy = .");
        try emit(out, allocator, type_numeric_policy);
    }
    const type_string_policy = stringPolicy(ty, &.{});
    if (!std.mem.eql(u8, type_string_policy, "normal")) {
        try emit(out, allocator, ", .string_policy = .");
        try emit(out, allocator, type_string_policy);
    }
    try emitBufferPolicy(out, allocator, bufferPolicy(ty, &.{}), "buffer_policy");
    if (ty.name.len != 0) {
        try emit(out, allocator, ", .name = ");
        try emitStringLiteral(out, allocator, ty.name);
    }
    if (ty.reference) |reference| {
        try emit(out, allocator, ", .reference = ");
        try emitStringLiteral(out, allocator, reference);
    }
    if (namedInheritance(module, ty.name)) |inheritance| {
        try emit(out, allocator, ", .inheritance = ");
        try emitStringLiteral(out, allocator, inheritance);
    }
    if (ty.arguments.len != 0) {
        try emit(out, allocator, ", .arguments = &.{");
        for (ty.arguments) |argument| {
            try emit(out, allocator, " ");
            try emitTypeDescriptorDepth(out, allocator, module, argument, depth + 1, false);
            try emit(out, allocator, ",");
        }
        try emit(out, allocator, " }");
    }
    if (std.mem.eql(u8, kind, "enumeration")) {
        for (module.enumerations) |item| {
            if (!std.mem.eql(u8, item.name, ty.name)) continue;
            try emit(out, allocator, ", .values = &.{");
            for (item.values) |value| {
                try emit(out, allocator, " ");
                // IR keeps the source quotes of each enumeration value.
                try emitStringLiteral(out, allocator, std.mem.trim(u8, value, "\""));
                try emit(out, allocator, ",");
            }
            try emit(out, allocator, " }");
            break;
        }
    }
    if (std.mem.eql(u8, kind, "dictionary")) {
        if (namedDictionary(module, ty.name)) |dictionary| {
            const fields = if (dictionary.materialized) dictionary.effective_members else dictionary.members;
            if (fields.len != 0) {
                try emit(out, allocator, ", .fields = &.{");
                for (fields) |field| {
                    try emit(out, allocator, " binding.TypeFieldDescriptor{ .name = ");
                    try emitStringLiteral(out, allocator, field.name);
                    try emit(out, allocator, ", .type_descriptor = ");
                    try emitTypeDescriptorDepth(out, allocator, module, field.ty, depth + 1, false);
                    if (field.required) try emit(out, allocator, ", .required = true");
                    if (field.default_value) |default_value| {
                        try emit(out, allocator, ", .default_value = ");
                        try emitStringLiteral(out, allocator, default_value);
                    }
                    try emitExtendedAttributes(out, allocator, field.extended_attributes, "extended_attributes");
                    try emit(out, allocator, " },");
                }
                try emit(out, allocator, " }");
            }
        }
    }
    if (std.mem.eql(u8, kind, "callback_function")) {
        if (namedCallback(module, ty.name)) |callback| {
            try emitCallbackSignature(out, allocator, module, callback.result, callback.parameters, depth + 1);
        } else if (namedCallbackInterfaceOperation(module, ty.name)) |operation| {
            try emitCallbackSignature(out, allocator, module, operation.result, operation.parameters, depth + 1);
        }
    } else if (std.mem.eql(u8, kind, "callback_interface")) {
        if (namedCallbackInterfaceOperation(module, ty.name)) |operation| {
            try emitCallbackSignature(out, allocator, module, operation.result, operation.parameters, depth + 1);
        }
    }
    try emitExtendedAttributes(out, allocator, ty.extended_attributes, "extended_attributes");
    if (ty.id != 0) {
        var encoded: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&encoded, ", .id = {d}", .{ty.id}) catch return error.OutOfMemory;
        try emit(out, allocator, text);
    }
    try emit(out, allocator, " }");
}

fn emitCallbackSignature(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, result: ir.Type, parameters: []const ir.Parameter, depth: usize) Error!void {
    try emit(out, allocator, ", .callback_result = &");
    try emitTypeDescriptorDepth(out, allocator, module, result, depth, false);
    if (parameters.len == 0) return;
    try emit(out, allocator, ", .callback_parameters = ");
    try emitCallbackParameters(out, allocator, module, parameters, depth);
}

fn emitCallbackParameters(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, parameters: []const ir.Parameter, depth: usize) Error!void {
    try emit(out, allocator, "&.{");
    for (parameters) |parameter| {
        const parameter_numeric_policy = try numericPolicy(parameter.ty, parameter.extended_attributes);
        const parameter_string_policy = stringPolicy(parameter.ty, parameter.extended_attributes);
        const parameter_buffer_policy = bufferPolicy(parameter.ty, parameter.extended_attributes);
        try emit(out, allocator, " binding.CallbackParameterDescriptor{ .name = ");
        try emitStringLiteral(out, allocator, parameter.name);
        try emit(out, allocator, ", .type_descriptor = ");
        try emitTypeDescriptorDepth(out, allocator, module, parameter.ty, depth, false);
        if (parameter.optional) try emit(out, allocator, ", .optional = true");
        if (parameter.variadic) try emit(out, allocator, ", .variadic = true");
        if (!std.mem.eql(u8, parameter_numeric_policy, "modulo")) {
            try emit(out, allocator, ", .numeric_policy = .");
            try emit(out, allocator, parameter_numeric_policy);
        }
        if (!std.mem.eql(u8, parameter_string_policy, "normal")) {
            try emit(out, allocator, ", .string_policy = .");
            try emit(out, allocator, parameter_string_policy);
        }
        try emitBufferPolicy(out, allocator, parameter_buffer_policy, "buffer_policy");
        if (parameter.default_value) |default_value| {
            try emit(out, allocator, ", .default_value = ");
            try emitStringLiteral(out, allocator, default_value);
        }
        try emitExtendedAttributes(out, allocator, parameter.extended_attributes, "extended_attributes");
        try emit(out, allocator, " },");
    }
    try emit(out, allocator, " }");
}

fn emitCallbackBinding(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, name: []const u8, result: ir.Type, parameters: []const ir.Parameter, callback_interface: bool, operation: ?[]const u8, extended_attributes: []const ast.ExtendedAttribute) Error!void {
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, name);
    try emit(out, allocator, "Callback = struct {\n    pub const descriptor = binding.CallbackDescriptor{ .name = ");
    try emitStringLiteral(out, allocator, name);
    try emit(out, allocator, ", .result_type = ");
    try emitTypeDescriptor(out, allocator, module, result);
    if (parameters.len != 0) {
        try emit(out, allocator, ", .parameters = ");
        try emitCallbackParameters(out, allocator, module, parameters, 0);
    }
    if (callback_interface) try emit(out, allocator, ", .callback_interface = true");
    if (operation) |operation_name| {
        if (operation_name.len != 0) {
            try emit(out, allocator, ", .operation = ");
            try emitStringLiteral(out, allocator, operation_name);
        }
    }
    try emitExtendedAttributes(out, allocator, extended_attributes, "extended_attributes");
    try emit(out, allocator, " };\n\n    pub fn call(instance: *const binding.Binding, callback: binding.Value, this_value: binding.Value, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeCallback(callback, this_value, &descriptor, arguments);\n    }\n};\n\n");
}

fn emitReceiverDescriptor(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8) Error!void {
    try emit(out, allocator, ", .receiver_type = .{ .kind = .interface, .name = ");
    try emitStringLiteral(out, allocator, interface_name);
    if (namedInheritance(module, interface_name)) |inheritance| {
        try emit(out, allocator, ", .inheritance = ");
        try emitStringLiteral(out, allocator, inheritance);
    }
    try emit(out, allocator, " }");
}

fn membersFor(interface: ir.Interface) []const ir.Member {
    return if (interface.materialized) interface.effective_members else interface.members;
}

fn namespaceMembers(namespace: ir.Namespace) []const ir.Member {
    return if (namespace.materialized) namespace.effective_members else namespace.members;
}

fn operationName(operation: ir.Operation, ordinal: usize) []const u8 {
    if (operation.name.len != 0) return operation.name;
    return if (ordinal == 0) "__koko_idl_unnamed_operation" else "__koko_idl_unnamed_operation_overload";
}

fn operationSuffix(out: *std.ArrayList(u8), allocator: std.mem.Allocator, operation: ir.Operation, ordinal: usize) Error!void {
    try emitIdentifier(out, allocator, operationName(operation, ordinal));
    if (operation.name.len == 0 and ordinal != 0) {
        var suffix: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&suffix, "_{d}", .{ordinal}) catch return error.OutOfMemory;
        try emit(out, allocator, text);
    } else if (operation.name.len != 0 and ordinal != 0) {
        var suffix: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&suffix, "_overload_{d}", .{ordinal}) catch return error.OutOfMemory;
        try emit(out, allocator, text);
    }
}

fn emitGeneratedOperation(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8, operation: ir.Operation, allows_undefined: bool) Error!void {
    const result_kind = try conversionKind(module, operation.result);
    const result_numeric_policy = try numericPolicy(operation.result, &.{});
    const result_string_policy = stringPolicy(operation.result, &.{});
    const result_buffer_policy = bufferPolicy(operation.result, &.{});
    try emitParameters(out, allocator, module, operation.parameters, operation.name, operation, 0);
    try emit(out, allocator, "    pub fn make_");
    try emitIdentifier(out, allocator, operation.name);
    try emit(out, allocator, "(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, invoke: binding.NativeMethod) binding.Binding {\n        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .method = .{ .name = ");
    try emitStringLiteral(out, allocator, operation.name);
    try emit(out, allocator, ", .parameters = &");
    try emitIdentifier(out, allocator, operation.name);
    try emit(out, allocator, "_parameters, .return_kind = .");
    try emit(out, allocator, result_kind);
    try emit(out, allocator, ", .result_type = ");
    if (allows_undefined) try emitTypeDescriptorWithUndefined(out, allocator, module, operation.result) else try emitTypeDescriptor(out, allocator, module, operation.result);
    try emitReceiverDescriptor(out, allocator, module, interface_name);
    if (operation.result.nullable) try emit(out, allocator, ", .return_nullable = true");
    if (!std.mem.eql(u8, result_numeric_policy, "modulo")) {
        try emit(out, allocator, ", .return_numeric_policy = .");
        try emit(out, allocator, result_numeric_policy);
    }
    if (!std.mem.eql(u8, result_string_policy, "normal")) {
        try emit(out, allocator, ", .return_string_policy = .");
        try emit(out, allocator, result_string_policy);
    }
    try emitBufferPolicy(out, allocator, result_buffer_policy, "return_buffer_policy");
    if (operation.static) try emit(out, allocator, ", .static = true");
    if (operation.special) |special| {
        try emit(out, allocator, ", .special = ");
        try emitStringLiteral(out, allocator, special);
    }
    try emitExtendedAttributes(out, allocator, operation.extended_attributes, "extended_attributes");
    try emit(out, allocator, ", .invoke = invoke } };\n    }\n\n    pub fn call_");
    try emitIdentifier(out, allocator, operation.name);
    if (operation.static) {
        try emit(out, allocator, "(instance: *const binding.Binding, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeStaticMethod(arguments);\n    }\n\n");
    } else {
        try emit(out, allocator, "(instance: *const binding.Binding, receiver: binding.Value, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeMethod(receiver, arguments);\n    }\n\n");
    }
    try emit(out, allocator, "    pub fn descriptor_");
    try emitIdentifier(out, allocator, operation.name);
    try emit(out, allocator, "(invoke: binding.NativeMethod) binding.MethodDescriptor {\n        return .{ .name = ");
    try emitStringLiteral(out, allocator, operation.name);
    try emit(out, allocator, ", .parameters = &");
    try emitIdentifier(out, allocator, operation.name);
    try emit(out, allocator, "_parameters, .return_kind = .");
    try emit(out, allocator, result_kind);
    try emit(out, allocator, ", .result_type = ");
    if (allows_undefined) try emitTypeDescriptorWithUndefined(out, allocator, module, operation.result) else try emitTypeDescriptor(out, allocator, module, operation.result);
    try emitReceiverDescriptor(out, allocator, module, interface_name);
    if (operation.result.nullable) try emit(out, allocator, ", .return_nullable = true");
    if (!std.mem.eql(u8, result_numeric_policy, "modulo")) {
        try emit(out, allocator, ", .return_numeric_policy = .");
        try emit(out, allocator, result_numeric_policy);
    }
    if (!std.mem.eql(u8, result_string_policy, "normal")) {
        try emit(out, allocator, ", .return_string_policy = .");
        try emit(out, allocator, result_string_policy);
    }
    try emitBufferPolicy(out, allocator, result_buffer_policy, "return_buffer_policy");
    if (operation.static) try emit(out, allocator, ", .static = true");
    if (operation.special) |special| {
        try emit(out, allocator, ", .special = ");
        try emitStringLiteral(out, allocator, special);
    }
    try emitExtendedAttributes(out, allocator, operation.extended_attributes, "extended_attributes");
    try emit(out, allocator, ", .invoke = invoke };\n    }\n\n");
}

fn collectionType(kind: ir.Kind, name: []const u8) ir.Type {
    return .{ .kind = kind, .nullable = false, .name = name };
}

fn emitCollectionOperation(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8, name: []const u8, result: ir.Type, parameters: []const ir.Parameter, special: []const u8, extended_attributes: []const ast.ExtendedAttribute) Error!void {
    try emitGeneratedOperation(out, allocator, module, interface_name, .{ .name = name, .result = result, .parameters = parameters, .special = special, .extended_attributes = extended_attributes }, std.mem.eql(u8, special, "maplike.get"));
}

fn emitMaplikeOperations(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8, item: ir.Maplike) Error!void {
    const size_type = collectionType(.unsigned_long, "unsigned long");
    const boolean_type = collectionType(.boolean, "boolean");
    const object_type = collectionType(.object, "object");
    const undefined_type = collectionType(.undefined, "undefined");
    const self_type = collectionType(.named, interface_name);
    const function_type = collectionType(.named, "Function");
    const get_parameters = [_]ir.Parameter{.{ .name = "key", .ty = item.key }};
    const has_parameters = get_parameters;
    const set_parameters = [_]ir.Parameter{ .{ .name = "key", .ty = item.key }, .{ .name = "value", .ty = item.value } };
    // Web IDL's synthesized forEach has an optional thisArg. It is an `any`
    // value, not part of the collection's key/value type, and must remain
    // omitted when the caller does not supply it so the runtime adapter can
    // pass a null `this_value` through its existing contract.
    const callback_parameters = [_]ir.Parameter{
        .{ .name = "callback", .ty = function_type },
        .{ .name = "thisArg", .ty = collectionType(.any, "any"), .optional = true },
    };
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_size", size_type, &.{}, "maplike.size", item.extended_attributes);
    const optional_value = item.value;
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_get", optional_value, &get_parameters, "maplike.get", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_has", boolean_type, &has_parameters, "maplike.has", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_keys", object_type, &.{}, "maplike.keys", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_values", object_type, &.{}, "maplike.values", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_entries", object_type, &.{}, "maplike.entries", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_iterator", object_type, &.{}, "maplike.iterator", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "maplike_for_each", undefined_type, &callback_parameters, "maplike.forEach", item.extended_attributes);
    if (!item.readonly) {
        try emitCollectionOperation(out, allocator, module, interface_name, "maplike_set", self_type, &set_parameters, "maplike.set", item.extended_attributes);
        try emitCollectionOperation(out, allocator, module, interface_name, "maplike_delete", boolean_type, &get_parameters, "maplike.delete", item.extended_attributes);
        try emitCollectionOperation(out, allocator, module, interface_name, "maplike_clear", undefined_type, &.{}, "maplike.clear", item.extended_attributes);
    }
}

fn emitSetlikeOperations(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8, item: ir.Setlike) Error!void {
    const size_type = collectionType(.unsigned_long, "unsigned long");
    const boolean_type = collectionType(.boolean, "boolean");
    const object_type = collectionType(.object, "object");
    const undefined_type = collectionType(.undefined, "undefined");
    const self_type = collectionType(.named, interface_name);
    const function_type = collectionType(.named, "Function");
    const value_parameters = [_]ir.Parameter{.{ .name = "value", .ty = item.value }};
    const callback_parameters = [_]ir.Parameter{
        .{ .name = "callback", .ty = function_type },
        .{ .name = "thisArg", .ty = collectionType(.any, "any"), .optional = true },
    };
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_size", size_type, &.{}, "setlike.size", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_has", boolean_type, &value_parameters, "setlike.has", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_keys", object_type, &.{}, "setlike.keys", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_values", object_type, &.{}, "setlike.values", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_entries", object_type, &.{}, "setlike.entries", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_iterator", object_type, &.{}, "setlike.iterator", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "setlike_for_each", undefined_type, &callback_parameters, "setlike.forEach", item.extended_attributes);
    if (!item.readonly) {
        try emitCollectionOperation(out, allocator, module, interface_name, "setlike_add", self_type, &value_parameters, "setlike.add", item.extended_attributes);
        try emitCollectionOperation(out, allocator, module, interface_name, "setlike_delete", boolean_type, &value_parameters, "setlike.delete", item.extended_attributes);
        try emitCollectionOperation(out, allocator, module, interface_name, "setlike_clear", undefined_type, &.{}, "setlike.clear", item.extended_attributes);
    }
}

fn emitIterableOperations(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface_name: []const u8, item: ir.Iterable) Error!void {
    const object_type = collectionType(.object, "object");
    try emitCollectionOperation(out, allocator, module, interface_name, "iterable_values", object_type, &.{}, "iterable.values", item.extended_attributes);
    if (item.key != null) try emitCollectionOperation(out, allocator, module, interface_name, "iterable_keys", object_type, &.{}, "iterable.keys", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "iterable_entries", object_type, &.{}, "iterable.entries", item.extended_attributes);
    try emitCollectionOperation(out, allocator, module, interface_name, "iterable_iterator", object_type, item.parameters, "iterable.iterator", item.extended_attributes);
    if (item.async) try emitCollectionOperation(out, allocator, module, interface_name, "iterable_async_iterator", object_type, item.parameters, "iterable.async_iterator", item.extended_attributes);
}

fn emitParameters(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, parameters: []const ir.Parameter, member_name: []const u8, operation: ?ir.Operation, ordinal: usize) Error!void {
    try emit(out, allocator, "    pub const ");
    if (operation) |item| try operationSuffix(out, allocator, item, ordinal) else try emitIdentifier(out, allocator, member_name);
    try emit(out, allocator, "_parameters = [_]binding.Parameter{\n");
    for (parameters) |parameter| {
        const kind = try conversionKind(module, parameter.ty);
        const parameter_numeric_policy = try numericPolicy(parameter.ty, parameter.extended_attributes);
        const parameter_string_policy = stringPolicy(parameter.ty, parameter.extended_attributes);
        const parameter_buffer_policy = bufferPolicy(parameter.ty, parameter.extended_attributes);
        try emit(out, allocator, "        .{ .name = ");
        try emitStringLiteral(out, allocator, parameter.name);
        try emit(out, allocator, ", .kind = .");
        try emit(out, allocator, kind);
        try emit(out, allocator, ", .type_descriptor = ");
        try emitTypeDescriptor(out, allocator, module, parameter.ty);
        if (parameter.optional) try emit(out, allocator, ", .optional = true");
        if (parameter.ty.nullable) try emit(out, allocator, ", .nullable = true");
        if (parameter.variadic) try emit(out, allocator, ", .variadic = true");
        if (!std.mem.eql(u8, parameter_numeric_policy, "modulo")) {
            try emit(out, allocator, ", .numeric_policy = .");
            try emit(out, allocator, parameter_numeric_policy);
        }
        if (!std.mem.eql(u8, parameter_string_policy, "normal")) {
            try emit(out, allocator, ", .string_policy = .");
            try emit(out, allocator, parameter_string_policy);
        }
        try emitBufferPolicy(out, allocator, parameter_buffer_policy, "buffer_policy");
        try emitExtendedAttributes(out, allocator, parameter.extended_attributes, "extended_attributes");
        if (parameter.default_value) |default_value| {
            try emit(out, allocator, ", .default_value = ");
            try emitStringLiteral(out, allocator, default_value);
        }
        try emit(out, allocator, " },\n");
    }
    try emit(out, allocator, "    };\n");
}

fn emitInterface(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, interface: ir.Interface) Error!void {
    if (interface.partial or interface.mixin) return;
    try emit(out, allocator, "pub const ");
    try emitIdentifier(out, allocator, interface.name);
    try emit(out, allocator, " = struct {\n");
    var operation_counts = std.StringHashMap(usize).init(allocator);
    defer operation_counts.deinit();
    var overload_factories = std.StringHashMap(bool).init(allocator);
    defer overload_factories.deinit();
    var constructor_ordinal: usize = 0;
    for (membersFor(interface)) |member| switch (member) {
        .operation => |operation| {
            const ordinal = operation_counts.get(operation.name) orelse 0;
            try operation_counts.put(operation.name, ordinal + 1);
            const name = operationName(operation, ordinal);
            const result_kind = try conversionKind(module, operation.result);
            const result_numeric_policy = try numericPolicy(operation.result, &.{});
            const result_string_policy = stringPolicy(operation.result, &.{});
            const result_buffer_policy = bufferPolicy(operation.result, &.{});
            try emitParameters(out, allocator, module, operation.parameters, name, operation, ordinal);
            try emit(out, allocator, "    pub fn make_");
            try operationSuffix(out, allocator, operation, ordinal);
            try emit(out, allocator, "(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, invoke: binding.NativeMethod) binding.Binding {\n");
            try emit(out, allocator, "        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .method = .{ .name = ");
            try emitStringLiteral(out, allocator, operation.name);
            try emit(out, allocator, ", .parameters = &");
            try operationSuffix(out, allocator, operation, ordinal);
            try emit(out, allocator, "_parameters, .return_kind = .");
            try emit(out, allocator, result_kind);
            try emit(out, allocator, ", .result_type = ");
            try emitTypeDescriptor(out, allocator, module, operation.result);
            if (!operation.static) try emitReceiverDescriptor(out, allocator, module, interface.name);
            if (operation.result.nullable) try emit(out, allocator, ", .return_nullable = true");
            if (!std.mem.eql(u8, result_numeric_policy, "modulo")) {
                try emit(out, allocator, ", .return_numeric_policy = .");
                try emit(out, allocator, result_numeric_policy);
            }
            if (!std.mem.eql(u8, result_string_policy, "normal")) {
                try emit(out, allocator, ", .return_string_policy = .");
                try emit(out, allocator, result_string_policy);
            }
            try emitBufferPolicy(out, allocator, result_buffer_policy, "return_buffer_policy");
            if (operation.static) try emit(out, allocator, ", .static = true");
            if (operation.special) |special| {
                try emit(out, allocator, ", .special = ");
                try emitStringLiteral(out, allocator, special);
            }
            try emitExtendedAttributes(out, allocator, operation.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .invoke = invoke } };\n    }\n\n    pub fn call_");
            try operationSuffix(out, allocator, operation, ordinal);
            if (operation.static) {
                try emit(out, allocator, "(instance: *const binding.Binding, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeStaticMethod(arguments);\n    }\n\n");
            } else {
                try emit(out, allocator, "(instance: *const binding.Binding, receiver: binding.Value, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeMethod(receiver, arguments);\n    }\n\n");
            }
            try emit(out, allocator, "    pub fn descriptor_");
            try operationSuffix(out, allocator, operation, ordinal);
            try emit(out, allocator, "(invoke: binding.NativeMethod) binding.MethodDescriptor {\n        return .{ .name = ");
            try emitStringLiteral(out, allocator, operation.name);
            try emit(out, allocator, ", .parameters = &");
            try operationSuffix(out, allocator, operation, ordinal);
            try emit(out, allocator, "_parameters, .return_kind = .");
            try emit(out, allocator, result_kind);
            try emit(out, allocator, ", .result_type = ");
            try emitTypeDescriptor(out, allocator, module, operation.result);
            if (!operation.static) try emitReceiverDescriptor(out, allocator, module, interface.name);
            if (operation.result.nullable) try emit(out, allocator, ", .return_nullable = true");
            if (!std.mem.eql(u8, result_numeric_policy, "modulo")) {
                try emit(out, allocator, ", .return_numeric_policy = .");
                try emit(out, allocator, result_numeric_policy);
            }
            if (!std.mem.eql(u8, result_string_policy, "normal")) {
                try emit(out, allocator, ", .return_string_policy = .");
                try emit(out, allocator, result_string_policy);
            }
            try emitBufferPolicy(out, allocator, result_buffer_policy, "return_buffer_policy");
            if (operation.static) try emit(out, allocator, ", .static = true");
            if (operation.special) |special| {
                try emit(out, allocator, ", .special = ");
                try emitStringLiteral(out, allocator, special);
            }
            try emitExtendedAttributes(out, allocator, operation.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .invoke = invoke };\n    }\n\n");
            if (overload_factories.get(operation.name) == null) {
                try overload_factories.put(operation.name, operation.static);
                try emit(out, allocator, "    pub fn make_");
                try operationSuffix(out, allocator, operation, 0);
                try emit(out, allocator, "_overloads(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, methods: []const binding.MethodDescriptor) binding.Binding {\n        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .methods = methods };\n    }\n\n    pub fn call_");
                try operationSuffix(out, allocator, operation, 0);
                if (operation.static) {
                    try emit(out, allocator, "_overloads(instance: *const binding.Binding, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeStaticMethod(arguments);\n    }\n\n");
                } else {
                    try emit(out, allocator, "_overloads(instance: *const binding.Binding, receiver: binding.Value, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeMethod(receiver, arguments);\n    }\n\n");
                }
            }
        },
        .constructor => |constructor| {
            var name: [64]u8 = undefined;
            const name_text = if (constructor_ordinal == 0)
                std.fmt.bufPrint(&name, "init", .{}) catch return error.OutOfMemory
            else
                std.fmt.bufPrint(&name, "init_overload_{d}", .{constructor_ordinal}) catch return error.OutOfMemory;
            try emitParameters(out, allocator, module, constructor.parameters, name_text, null, 0);
            try emit(out, allocator, "    pub fn make_");
            try emit(out, allocator, name_text);
            try emit(out, allocator, "(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, invoke: binding.NativeConstructor) binding.Binding {\n");
            try emit(out, allocator, "        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .constructor = .{ .name = ");
            try emitStringLiteral(out, allocator, interface.name);
            try emit(out, allocator, ", .parameters = &");
            try emit(out, allocator, name_text);
            try emit(out, allocator, "_parameters");
            try emit(out, allocator, ", .result_type = .{ .kind = .interface, .name = ");
            try emitStringLiteral(out, allocator, interface.name);
            if (interface.inheritance) |inheritance| {
                try emit(out, allocator, ", .inheritance = ");
                try emitStringLiteral(out, allocator, inheritance);
            }
            try emit(out, allocator, " }");
            try emitExtendedAttributes(out, allocator, constructor.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .invoke = invoke } };\n    }\n\n    pub fn call_");
            try emit(out, allocator, name_text);
            try emit(out, allocator, "(instance: *const binding.Binding, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeConstructor(arguments);\n    }\n\n");
            try emit(out, allocator, "    pub fn descriptor_");
            try emit(out, allocator, name_text);
            try emit(out, allocator, "(invoke: binding.NativeConstructor) binding.ConstructorDescriptor {\n        return .{ .name = ");
            try emitStringLiteral(out, allocator, interface.name);
            try emit(out, allocator, ", .parameters = &");
            try emit(out, allocator, name_text);
            try emit(out, allocator, "_parameters, .result_type = .{ .kind = .interface, .name = ");
            try emitStringLiteral(out, allocator, interface.name);
            if (interface.inheritance) |inheritance| {
                try emit(out, allocator, ", .inheritance = ");
                try emitStringLiteral(out, allocator, inheritance);
            }
            try emit(out, allocator, " }");
            try emitExtendedAttributes(out, allocator, constructor.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .invoke = invoke };\n    }\n\n");
            if (constructor_ordinal == 0) {
                try emit(out, allocator, "    pub fn make_init_overloads(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, constructors: []const binding.ConstructorDescriptor) binding.Binding {\n        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .constructors = constructors };\n    }\n\n    pub fn call_init_overloads(instance: *const binding.Binding, arguments: []const binding.Value) binding.Error!binding.Value {\n        return instance.invokeConstructor(arguments);\n    }\n\n");
            }
            constructor_ordinal += 1;
        },
        .attribute => |attribute| {
            const kind = try conversionKind(module, attribute.ty);
            const attribute_numeric_policy = try numericPolicy(attribute.ty, attribute.extended_attributes);
            const attribute_string_policy = stringPolicy(attribute.ty, attribute.extended_attributes);
            const attribute_buffer_policy = bufferPolicy(attribute.ty, attribute.extended_attributes);
            try emit(out, allocator, "    pub fn make_");
            try emitIdentifier(out, allocator, attribute.name);
            try emit(out, allocator, "(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, get: binding.NativeGetter, set: ?binding.NativeSetter) binding.Binding {\n");
            try emit(out, allocator, "        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .attribute = .{ .name = ");
            try emitStringLiteral(out, allocator, attribute.name);
            try emit(out, allocator, ", .kind = .");
            try emit(out, allocator, kind);
            try emit(out, allocator, ", .type_descriptor = ");
            try emitTypeDescriptor(out, allocator, module, attribute.ty);
            if (!attribute.static) try emitReceiverDescriptor(out, allocator, module, interface.name);
            if (attribute.readonly) try emit(out, allocator, ", .readonly = true");
            if (attribute.ty.nullable) try emit(out, allocator, ", .nullable = true");
            if (!std.mem.eql(u8, attribute_numeric_policy, "modulo")) {
                try emit(out, allocator, ", .numeric_policy = .");
                try emit(out, allocator, attribute_numeric_policy);
            }
            if (!std.mem.eql(u8, attribute_string_policy, "normal")) {
                try emit(out, allocator, ", .string_policy = .");
                try emit(out, allocator, attribute_string_policy);
            }
            try emitBufferPolicy(out, allocator, attribute_buffer_policy, "buffer_policy");
            if (attribute.static) try emit(out, allocator, ", .static = true");
            if (attribute.stringifier) try emit(out, allocator, ", .stringifier = true");
            try emitExtendedAttributes(out, allocator, attribute.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .get = get, .set = set } };\n    }\n\n    pub fn get_");
            try emitIdentifier(out, allocator, attribute.name);
            if (attribute.static) {
                try emit(out, allocator, "(instance: *const binding.Binding) binding.Error!binding.Value {\n        return instance.getStaticAttribute();\n    }\n\n");
            } else {
                try emit(out, allocator, "(instance: *const binding.Binding, receiver: binding.Value) binding.Error!binding.Value {\n        return instance.getAttribute(receiver);\n    }\n\n");
            }
            if (!attribute.readonly) {
                try emit(out, allocator, "    pub fn set_");
                try emitIdentifier(out, allocator, attribute.name);
                if (attribute.static) {
                    try emit(out, allocator, "(instance: *const binding.Binding, value: binding.Value) binding.Error!void {\n        return instance.setStaticAttribute(value);\n    }\n\n");
                } else {
                    try emit(out, allocator, "(instance: *const binding.Binding, receiver: binding.Value, value: binding.Value) binding.Error!void {\n        return instance.setAttribute(receiver, value);\n    }\n\n");
                }
            }
        },
        .constant => |constant| {
            const kind = try conversionKind(module, constant.ty);
            const constant_numeric_policy = try numericPolicy(constant.ty, constant.extended_attributes);
            const constant_string_policy = stringPolicy(constant.ty, constant.extended_attributes);
            const constant_buffer_policy = bufferPolicy(constant.ty, constant.extended_attributes);
            try emit(out, allocator, "    pub fn make_");
            try emitIdentifier(out, allocator, constant.name);
            try emit(out, allocator, "(host: *const binding.Host, native_userdata: *anyopaque, allocator: std.mem.Allocator, get: binding.NativeGetter) binding.Binding {\n        return .{ .host = host, .native_userdata = native_userdata, .allocator = allocator, .constant = .{ .name = ");
            try emitStringLiteral(out, allocator, constant.name);
            try emit(out, allocator, ", .kind = .");
            try emit(out, allocator, kind);
            try emit(out, allocator, ", .type_descriptor = ");
            try emitTypeDescriptor(out, allocator, module, constant.ty);
            if (constant.ty.nullable) try emit(out, allocator, ", .nullable = true");
            if (!std.mem.eql(u8, constant_numeric_policy, "modulo")) {
                try emit(out, allocator, ", .numeric_policy = .");
                try emit(out, allocator, constant_numeric_policy);
            }
            if (!std.mem.eql(u8, constant_string_policy, "normal")) {
                try emit(out, allocator, ", .string_policy = .");
                try emit(out, allocator, constant_string_policy);
            }
            try emitBufferPolicy(out, allocator, constant_buffer_policy, "buffer_policy");
            try emitExtendedAttributes(out, allocator, constant.extended_attributes, "extended_attributes");
            try emit(out, allocator, ", .get = get } };\n    }\n\n    pub fn get_");
            try emitIdentifier(out, allocator, constant.name);
            try emit(out, allocator, "(instance: *const binding.Binding) binding.Error!binding.Value {\n        return instance.getConstant();\n    }\n\n");
        },
        .iterable => |item| try emitIterableOperations(out, allocator, module, interface.name, item),
        .maplike => |item| try emitMaplikeOperations(out, allocator, module, interface.name, item),
        .setlike => |item| try emitSetlikeOperations(out, allocator, module, interface.name, item),
    };
    try emit(out, allocator, "};\n\n");
}

fn emitNamespace(out: *std.ArrayList(u8), allocator: std.mem.Allocator, module: ir.Module, namespace: ir.Namespace) Error!void {
    if (namespace.partial) return;
    const source_members = namespaceMembers(namespace);
    var members = try allocator.alloc(ir.Member, source_members.len);
    defer allocator.free(members);
    for (source_members, 0..) |member, index| {
        members[index] = switch (member) {
            .operation => |operation| .{ .operation = .{ .name = operation.name, .result = operation.result, .parameters = operation.parameters, .static = true, .special = operation.special, .extended_attributes = operation.extended_attributes, .span = operation.span } },
            .attribute => |attribute| .{ .attribute = .{ .name = attribute.name, .ty = attribute.ty, .readonly = attribute.readonly, .inherit = attribute.inherit, .static = true, .stringifier = attribute.stringifier, .extended_attributes = attribute.extended_attributes, .span = attribute.span } },
            .constant => member,
            else => return error.UnsupportedBindingType,
        };
    }
    try emitInterface(out, allocator, module, .{ .name = namespace.name, .members = members });
}

/// Generate executable wrapper factories for the supported native ABI slice.
/// The host callback is supplied by the embedding implementation; every
/// emitted operation still performs conversion, receiver validation, cleanup
/// and error propagation through `binding.Binding`.
pub fn generateIR(allocator: std.mem.Allocator, module: ir.Module, runtime_import: []const u8) Error![]u8 {
    if (runtime_import.len == 0) return error.InvalidBindingImport;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try emit(&out, allocator, "//! Generated by koko-idl. Executable native binding wrappers.\n");
    try emit(&out, allocator, "const std = @import(\"std\");\nconst binding = @import(");
    try emitStringLiteral(&out, allocator, runtime_import);
    try emit(&out, allocator, ");\n\n");
    for (module.callbacks) |callback| {
        try emitCallbackBinding(&out, allocator, module, callback.name, callback.result, callback.parameters, false, null, callback.extended_attributes);
    }
    for (module.interfaces) |interface| {
        if (!interface.callback or interface.partial or interface.mixin) continue;
        const operation = namedCallbackInterfaceOperation(module, interface.name) orelse return error.UnsupportedBindingType;
        try emitCallbackBinding(&out, allocator, module, interface.name, operation.result, operation.parameters, true, operation.name, interface.extended_attributes);
    }
    if (module.definitions.len != 0) {
        for (module.definitions) |definition| switch (definition) {
            .interface => |interface| try emitInterface(&out, allocator, module, interface),
            .namespace => |namespace| try emitNamespace(&out, allocator, module, namespace),
            else => {},
        };
    } else {
        for (module.interfaces) |interface| try emitInterface(&out, allocator, module, interface);
        for (module.namespaces) |namespace| try emitNamespace(&out, allocator, module, namespace);
    }
    return out.toOwnedSlice(allocator);
}

test "generate executable wrappers for constructor method and attribute slices" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface Example { constructor(long seed); long repeat(DOMString label, optional long count); readonly attribute long size; attribute boolean enabled; };"));
    const first = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(first);
    const second = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(first, second);
    try std.testing.expect(std.mem.indexOf(u8, first, "pub const Example = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "make_init") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "instance.invokeConstructor") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, ".kind = .dom_string") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "make_repeat") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "get_size") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, ".kind = .boolean") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "instance.invokeMethod") != null);
}

test "reject invalid executable binding import" {
    const module = ir.Module{
        .interfaces = &.{},
        .namespaces = &.{},
        .definitions = &.{},
    };
    try std.testing.expectError(error.InvalidBindingImport, generateIR(std.testing.allocator, module, ""));
}

test "generate collection member operation descriptors" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface MapSurface { maplike<DOMString, long>; }; interface SetSurface { setlike<DOMString>; }; interface IterableSurface { iterable<DOMString>; };";
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_maplike_get") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".special = \"maplike.get\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".allows_undefined = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".name = \"thisArg\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".optional = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_maplike_set") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_setlike_add") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".special = \"setlike.entries\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_iterable_values") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_iterable_iterator") != null);
}

test "generate static special constant and namespace dispatch metadata" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface Surface { static long version(); const long VALUE = 7; getter DOMString (unsigned long index); }; namespace Tools { long add(long value); const boolean enabled = true; };";
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".static = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".special = \"getter\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "make_VALUE") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "pub const Tools = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "invokeStaticMethod") != null);
}

test "preserve primitive width and map every typed-array kind" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface Primitive { byte b(byte value); octet o(octet value); unsigned short us(unsigned short value); long long ll(long long value); float f(float value); unrestricted double d(unrestricted double value); bigint bi(bigint value); ByteString bytes(ByteString value); };"));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .byte") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .octet") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .unsigned_short") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .long_long") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .float") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .unrestricted_double") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .bigint") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".kind = .byte_string") != null);

    const views = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface Views { Int8Array i8(Int8Array input); Uint8Array u8(Uint8Array input); Uint8ClampedArray c8(Uint8ClampedArray input); Int16Array i16(Int16Array input); Uint16Array u16(Uint16Array input); Int32Array i32(Int32Array input); Uint32Array u32(Uint32Array input); Float16Array f16(Float16Array input); Float32Array f32(Float32Array input); Float64Array f64(Float64Array input); BigInt64Array bi64(BigInt64Array input); BigUint64Array bu64(BigUint64Array input); SharedArrayBuffer shared(SharedArrayBuffer input); };"));
    const views_generated = try generateIR(std.testing.allocator, views, "src/binding.zig");
    defer std.testing.allocator.free(views_generated);
    for ([_][]const u8{ ".kind = .int8_array", ".kind = .uint8_array", ".kind = .uint8_clamped_array", ".kind = .int16_array", ".kind = .uint16_array", ".kind = .int32_array", ".kind = .uint32_array", ".kind = .float16_array", ".kind = .float32_array", ".kind = .float64_array", ".kind = .bigint64_array", ".kind = .biguint64_array", ".kind = .shared_array_buffer" }) |expected| {
        try std.testing.expect(std.mem.indexOf(u8, views_generated, expected) != null);
    }
}

test "map composite and named declarations without object fallback" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "enum Mode { \"fast\" }; dictionary Options { long count; }; callback Handler = undefined(); callback interface CallbackObject { undefined invoke(); }; interface Target {}; interface Surface { Mode mode(); Options options(); Target target(); Handler handler(); CallbackObject callback(); sequence<long> list(); record<DOMString, long> map(); Promise<long> promise(); (long or DOMString) choose(); };";
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    for ([_][]const u8{ ".return_kind = .enumeration", ".values = &.{ \"fast\", }", ".return_kind = .dictionary", ".return_kind = .interface", ".return_kind = .callback_function", ".return_kind = .callback_interface", ".return_kind = .sequence", ".return_kind = .record", ".return_kind = .promise", ".return_kind = .union_type" }) |expected| {
        try std.testing.expect(std.mem.indexOf(u8, generated, expected) != null);
    }
}

test "generate overload descriptors and one overload-set factory" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), "interface Overloads { long choose(DOMString value); long choose(long value); };"));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, generated, "make_choose_overloads"));
    try std.testing.expect(std.mem.indexOf(u8, generated, "descriptor_choose") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, "descriptor_choose_overload_1") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".methods = methods") != null);
}

test "preserve nullable variadic and conversion policy metadata" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "interface Metadata { octet clamp([Clamp] octet value); DOMString? maybe(); undefined take(DOMString? value); undefined many(DOMString... values); attribute octet clamped; };";
    const module = try ir.lower(arena.allocator(), try parser.parseDocument(arena.allocator(), source));
    const generated = try generateIR(std.testing.allocator, module, "src/binding.zig");
    defer std.testing.allocator.free(generated);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".numeric_policy = .clamp") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".extended_attributes = &.{ binding.ExtendedAttribute") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".return_nullable = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".variadic = true") != null);
    try std.testing.expect(std.mem.indexOf(u8, generated, ".nullable = true") != null);
}
