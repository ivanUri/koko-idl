//! Multi-file compiler facade with deterministic global symbols.
const std = @import("std");
const ast = @import("ast.zig");
const parser = @import("parser.zig");
const semantic = @import("semantic.zig");
const diagnostic = @import("diagnostic.zig");
const ir = @import("ir.zig");

pub const Input = struct {
    path: []const u8,
    source: []const u8,
};

pub const Limits = struct {
    pub const max_total_source_bytes: usize = 128 * 1024 * 1024;
    pub const max_total_definitions: usize = 100_000;
    pub const max_dependencies: usize = 500_000;
};

pub const SymbolKind = enum { interface, callback_interface, dictionary, enumeration, typedef, callback, namespace };
pub const Symbol = struct {
    id: u64,
    name: []const u8,
    path: []const u8,
    kind: SymbolKind,
};

pub const DependencyKind = enum { inheritance, include, type_reference };
pub const Dependency = struct {
    path: []const u8,
    from: []const u8,
    to: []const u8,
    kind: DependencyKind,
};
pub const Compilation = struct {
    document: ast.Document,
    symbols: []const Symbol,
    dependencies: []const Dependency,
};
pub const Error = parser.Error || semantic.Error || ir.Error || error{ OutOfMemory, ResourceLimit };

fn hash(kind: SymbolKind, name: []const u8) u64 {
    var result: u64 = 14695981039346656037;
    result ^= @backingInt(kind);
    result *%= 1099511628211;
    for (name) |byte| {
        result ^= byte;
        result *%= 1099511628211;
    }
    return result;
}

fn lessThan(left: Symbol, right: Symbol) bool {
    const name_order = std.mem.order(u8, left.name, right.name);
    if (name_order != .eq) return name_order == .lt;
    if (left.kind != right.kind) return @backingInt(left.kind) < @backingInt(right.kind);
    return std.mem.lessThan(u8, left.path, right.path);
}

fn appendSymbol(symbols: *std.ArrayList(Symbol), allocator: std.mem.Allocator, symbol: Symbol) !void {
    try symbols.append(allocator, symbol);
    var i = symbols.items.len - 1;
    while (i != 0 and lessThan(symbols.items[i], symbols.items[i - 1])) {
        std.mem.swap(Symbol, &symbols.items[i], &symbols.items[i - 1]);
        i -= 1;
    }
}

fn appendDependency(dependencies: *std.ArrayList(Dependency), allocator: std.mem.Allocator, dependency: Dependency) !void {
    if (dependencies.items.len >= Limits.max_dependencies) return error.ResourceLimit;
    try dependencies.append(allocator, dependency);
}

fn freeDocument(allocator: std.mem.Allocator, document: ast.Document) void {
    if (document.interfaces.len != 0) allocator.free(document.interfaces);
    if (document.dictionaries.len != 0) allocator.free(document.dictionaries);
    if (document.enumerations.len != 0) allocator.free(document.enumerations);
    if (document.typedefs.len != 0) allocator.free(document.typedefs);
    if (document.callbacks.len != 0) allocator.free(document.callbacks);
    if (document.namespaces.len != 0) allocator.free(document.namespaces);
    if (document.includes.len != 0) allocator.free(document.includes);
    if (document.definitions.len != 0) allocator.free(document.definitions);
}

fn lessDependency(left: Dependency, right: Dependency) bool {
    const path_order = std.mem.order(u8, left.path, right.path);
    if (path_order != .eq) return path_order == .lt;
    const from_order = std.mem.order(u8, left.from, right.from);
    if (from_order != .eq) return from_order == .lt;
    const to_order = std.mem.order(u8, left.to, right.to);
    if (to_order != .eq) return to_order == .lt;
    return @backingInt(left.kind) < @backingInt(right.kind);
}

fn appendTypeDependencies(
    dependencies: *std.ArrayList(Dependency),
    allocator: std.mem.Allocator,
    path: []const u8,
    from: []const u8,
    ty: ast.Type,
) !void {
    if (ty.union_types.len != 0) {
        for (ty.union_types) |member| try appendTypeDependencies(dependencies, allocator, path, from, member);
        return;
    }
    if (ty.generic_args.len != 0) {
        for (ty.generic_args) |argument| try appendTypeDependencies(dependencies, allocator, path, from, argument);
        if (std.mem.eql(u8, ty.name, "sequence") or std.mem.eql(u8, ty.name, "FrozenArray") or
            std.mem.eql(u8, ty.name, "ObservableArray") or std.mem.eql(u8, ty.name, "Promise") or
            std.mem.eql(u8, ty.name, "record")) return;
    }
    const builtins = [_][]const u8{
        "any",          "boolean",            "byte",         "octet",              "short",          "unsigned short",      "long",         "unsigned long",
        "long long",    "unsigned long long", "float",        "unrestricted float", "double",         "unrestricted double", "DOMString",    "USVString",
        "bigint",       "ByteString",         "undefined",    "object",             "symbol",         "ArrayBuffer",         "DataView",     "ArrayBufferView",
        "BufferSource", "Int8Array",          "Int16Array",   "Int32Array",         "Uint8Array",     "Uint8ClampedArray",   "Uint16Array",  "Uint32Array",
        "Float16Array", "Float32Array",       "Float64Array", "BigInt64Array",      "BigUint64Array", "Function",            "VoidFunction",
    };
    for (builtins) |builtin| if (std.mem.eql(u8, ty.name, builtin)) return;
    try appendDependency(dependencies, allocator, .{ .path = path, .from = from, .to = ty.name, .kind = .type_reference });
}

fn appendMemberDependencies(
    dependencies: *std.ArrayList(Dependency),
    allocator: std.mem.Allocator,
    path: []const u8,
    owner: []const u8,
    members: []const ast.Member,
) !void {
    for (members) |member| switch (member) {
        .attribute => |item| try appendTypeDependencies(dependencies, allocator, path, owner, item.ty),
        .operation => |item| {
            try appendTypeDependencies(dependencies, allocator, path, owner, item.result);
            for (item.arguments) |argument| try appendTypeDependencies(dependencies, allocator, path, owner, argument.ty);
        },
        .constant => |item| try appendTypeDependencies(dependencies, allocator, path, owner, item.ty),
        .constructor => |item| for (item.arguments) |argument| try appendTypeDependencies(dependencies, allocator, path, owner, argument.ty),
        .iterable => |item| {
            try appendTypeDependencies(dependencies, allocator, path, owner, item.value);
            if (item.key) |key| try appendTypeDependencies(dependencies, allocator, path, owner, key);
        },
        .maplike => |item| {
            try appendTypeDependencies(dependencies, allocator, path, owner, item.key);
            try appendTypeDependencies(dependencies, allocator, path, owner, item.value);
        },
        .setlike => |item| try appendTypeDependencies(dependencies, allocator, path, owner, item.value),
    };
}

pub fn compile(allocator: std.mem.Allocator, inputs: []const Input, report: *diagnostic.Report) Error!Compilation {
    var interfaces: std.ArrayList(ast.Interface) = .empty;
    var dictionaries: std.ArrayList(ast.Dictionary) = .empty;
    var enumerations: std.ArrayList(ast.Enum) = .empty;
    var typedefs: std.ArrayList(ast.Typedef) = .empty;
    var callbacks: std.ArrayList(ast.Callback) = .empty;
    var namespaces: std.ArrayList(ast.Namespace) = .empty;
    var includes: std.ArrayList(ast.Include) = .empty;
    var definitions: std.ArrayList(ast.Definition) = .empty;
    var symbols: std.ArrayList(Symbol) = .empty;
    var dependencies: std.ArrayList(Dependency) = .empty;
    defer interfaces.deinit(allocator);
    defer dictionaries.deinit(allocator);
    defer enumerations.deinit(allocator);
    defer typedefs.deinit(allocator);
    defer callbacks.deinit(allocator);
    defer namespaces.deinit(allocator);
    defer includes.deinit(allocator);
    defer definitions.deinit(allocator);
    defer symbols.deinit(allocator);
    defer dependencies.deinit(allocator);
    var total_source_bytes: usize = 0;
    var total_definitions: usize = 0;

    for (inputs, 0..) |input, source_index| {
        total_source_bytes = std.math.add(usize, total_source_bytes, input.source.len) catch return error.ResourceLimit;
        if (total_source_bytes > Limits.max_total_source_bytes) return error.ResourceLimit;
        const doc = parser.parseDocumentWithDiagnostics(allocator, input.source, report, input.path) catch |err| return err;
        defer freeDocument(allocator, doc);
        total_definitions = std.math.add(usize, total_definitions, doc.definitions.len) catch return error.ResourceLimit;
        if (total_definitions > Limits.max_total_definitions) return error.ResourceLimit;
        for (doc.interfaces) |parsed| {
            var item = parsed;
            item.span.source = source_index;
            try interfaces.append(allocator, item);
            try definitions.append(allocator, .{ .interface = item });
            const symbol_kind: SymbolKind = if (item.callback) .callback_interface else .interface;
            try appendSymbol(&symbols, allocator, .{ .id = hash(symbol_kind, item.name), .name = item.name, .path = input.path, .kind = symbol_kind });
            if (item.inheritance) |parent| try appendDependency(&dependencies, allocator, .{ .path = input.path, .from = item.name, .to = parent, .kind = .inheritance });
            try appendMemberDependencies(&dependencies, allocator, input.path, item.name, item.members);
        }
        for (doc.dictionaries) |parsed| {
            var item = parsed;
            item.span.source = source_index;
            try dictionaries.append(allocator, item);
            try definitions.append(allocator, .{ .dictionary = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.dictionary, item.name), .name = item.name, .path = input.path, .kind = .dictionary });
            if (item.inheritance) |parent| try appendDependency(&dependencies, allocator, .{ .path = input.path, .from = item.name, .to = parent, .kind = .inheritance });
            for (item.members) |member| try appendTypeDependencies(&dependencies, allocator, input.path, item.name, member.ty);
        }
        for (doc.enumerations) |item| {
            try enumerations.append(allocator, item);
            try definitions.append(allocator, .{ .enumeration = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.enumeration, item.name), .name = item.name, .path = input.path, .kind = .enumeration });
        }
        for (doc.typedefs) |item| {
            try typedefs.append(allocator, item);
            try definitions.append(allocator, .{ .typedef = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.typedef, item.name), .name = item.name, .path = input.path, .kind = .typedef });
            try appendTypeDependencies(&dependencies, allocator, input.path, item.name, item.ty);
        }
        for (doc.callbacks) |item| {
            try callbacks.append(allocator, item);
            try definitions.append(allocator, .{ .callback = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.callback, item.name), .name = item.name, .path = input.path, .kind = .callback });
            try appendTypeDependencies(&dependencies, allocator, input.path, item.name, item.result);
            for (item.arguments) |argument| try appendTypeDependencies(&dependencies, allocator, input.path, item.name, argument.ty);
        }
        for (doc.namespaces) |parsed| {
            var item = parsed;
            item.span.source = source_index;
            try namespaces.append(allocator, item);
            try definitions.append(allocator, .{ .namespace = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.namespace, item.name), .name = item.name, .path = input.path, .kind = .namespace });
            try appendMemberDependencies(&dependencies, allocator, input.path, item.name, item.members);
        }
        for (doc.includes) |item| {
            try includes.append(allocator, item);
            try definitions.append(allocator, .{ .include = item });
            try appendDependency(&dependencies, allocator, .{ .path = input.path, .from = item.target, .to = item.mixin, .kind = .include });
        }
    }

    if (dependencies.items.len > Limits.max_dependencies) return error.ResourceLimit;

    const document: ast.Document = .{
        .interfaces = try interfaces.toOwnedSlice(allocator),
        .dictionaries = try dictionaries.toOwnedSlice(allocator),
        .enumerations = try enumerations.toOwnedSlice(allocator),
        .typedefs = try typedefs.toOwnedSlice(allocator),
        .callbacks = try callbacks.toOwnedSlice(allocator),
        .namespaces = try namespaces.toOwnedSlice(allocator),
        .includes = try includes.toOwnedSlice(allocator),
        .definitions = try definitions.toOwnedSlice(allocator),
    };
    errdefer freeDocument(allocator, document);
    var subject: ?[]const u8 = null;
    semantic.analyzeWithSubject(allocator, document, &subject) catch |err| {
        try report.add(.{ .code = diagnostic.codeFor(err), .message = @errorName(err), .subject = subject });
        return err;
    };
    const dependency_items = try dependencies.toOwnedSlice(allocator);
    std.mem.sort(Dependency, dependency_items, {}, struct {
        fn lessThan(_: void, left: Dependency, right: Dependency) bool {
            return lessDependency(left, right);
        }
    }.lessThan);
    return .{ .document = document, .symbols = try symbols.toOwnedSlice(allocator), .dependencies = dependency_items };
}

/// Compile a set of IDL fragments directly into the canonical backend IR.
///
/// The returned module borrows the caller-provided allocator-owned source
/// graph. This is the integration boundary for code generators: consumers do
/// not need to re-parse or re-analyze the AST, and the same semantic/IR
/// validation path is used by the CLI and library callers.
pub fn compileIR(allocator: std.mem.Allocator, inputs: []const Input, report: *diagnostic.Report) Error!ir.Module {
    const compilation = try compile(allocator, inputs, report);
    return ir.lower(allocator, compilation.document);
}

test "compile multiple files with cross-file references and stable symbols" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const inputs = [_]Input{
        .{ .path = "child.idl", .source = "interface Child : Base { Base getBase(); sequence<Base> getMany(); }; Child includes Mixin;" },
        .{ .path = "base.idl", .source = "interface Base {}; interface mixin Mixin {};" },
    };
    const result = try compile(arena.allocator(), &inputs, &report);
    try std.testing.expectEqual(@as(usize, 3), result.document.interfaces.len);
    try std.testing.expectEqualStrings("Base", result.symbols[0].name);
    try std.testing.expectEqualStrings("Child", result.symbols[1].name);
    try std.testing.expectEqual(@as(usize, 4), result.dependencies.len);
    try std.testing.expectEqualStrings("Base", result.dependencies[0].to);
    try std.testing.expectEqualStrings("Base", result.dependencies[1].to);
    try std.testing.expectEqual(DependencyKind.inheritance, result.dependencies[0].kind);
    try std.testing.expectEqual(DependencyKind.type_reference, result.dependencies[1].kind);
    try std.testing.expectEqual(DependencyKind.type_reference, result.dependencies[2].kind);
    try std.testing.expectEqual(DependencyKind.include, result.dependencies[3].kind);
    try std.testing.expectEqual(@as(usize, 0), report.items.items.len);
}

test "compile resolves typedef nullability across files in either declaration order" {
    const typedef_sources = [_][]const u8{
        "typedef long Base; typedef Base? Nullable; typedef Nullable Alias;",
        "typedef Nullable Alias; typedef Base? Nullable; typedef long Base;",
    };
    for (typedef_sources) |typedef_source| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var report = diagnostic.Report.init(arena.allocator());
        const inputs = [_]Input{
            .{ .path = "use.idl", .source = "interface Use { undefined f((Base or DOMString) value); };" },
            .{ .path = "types.idl", .source = typedef_source },
        };
        _ = try compile(arena.allocator(), &inputs, &report);
        try std.testing.expectEqual(@as(usize, 0), report.items.items.len);
    }
}

test "compile reports malformed source with a path and location" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const inputs = [_]Input{.{ .path = "broken.idl", .source = "interface X {" }};
    try std.testing.expectError(error.UnexpectedToken, compile(arena.allocator(), &inputs, &report));
    try std.testing.expectEqual(@as(usize, 1), report.items.items.len);
    try std.testing.expectEqualStrings("broken.idl", report.items.items[0].path.?);
}

test "compileIR exposes one canonical module for multi-file input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const inputs = [_]Input{
        .{ .path = "api.idl", .source = "interface Child : Base { Base parent(); };" },
        .{ .path = "base.idl", .source = "interface Base {};" },
    };
    const module = try compileIR(arena.allocator(), &inputs, &report);
    try std.testing.expectEqual(@as(usize, 2), module.interfaces.len);
    try std.testing.expectEqualStrings("Child", module.interfaces[0].name);
    try std.testing.expectEqualStrings("Base", module.interfaces[1].name);
    try std.testing.expect(module.interfaces[0].inheritance != null);
    try std.testing.expectEqual(@as(usize, 0), report.items.items.len);
}

test "compiler treats bigint as builtin without a synthetic dependency" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const inputs = [_]Input{.{ .path = "values.idl", .source = "interface Values { bigint echo(bigint value); };" }};
    const result = try compile(arena.allocator(), &inputs, &report);
    try std.testing.expectEqual(@as(usize, 0), result.dependencies.len);
    try std.testing.expectEqual(@as(usize, 0), report.items.items.len);
}

test "dependency limit is checked before append or buffer growth" {
    var dependencies: std.ArrayList(Dependency) = .empty;
    defer dependencies.deinit(std.testing.allocator);
    try dependencies.ensureTotalCapacity(std.testing.allocator, Limits.max_dependencies);
    dependencies.items.len = Limits.max_dependencies;
    try std.testing.expectError(error.ResourceLimit, appendDependency(&dependencies, std.testing.allocator, .{
        .path = "limit.idl",
        .from = "Owner",
        .to = "Target",
        .kind = .type_reference,
    }));
}

test "partial declarations from later files lower and generate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    // The partials sit at smaller offsets than the primary declaration.
    const inputs = [_]Input{
        .{ .path = "primary.idl", .source = "// a long leading comment\ninterface X {}; dictionary D { required long a; };" },
        .{ .path = "first.idl", .source = "partial dictionary D { long b; }; partial interface X { attribute long a; };" },
        .{ .path = "second.idl", .source = "partial interface X { undefined f(D options); };" },
    };
    const module = try compileIR(arena.allocator(), &inputs, &report);
    const output = try @import("codegen.zig").generateIR(std.testing.allocator, module);
    defer std.testing.allocator.free(output);
    try std.testing.expect(output.len != 0);
}
