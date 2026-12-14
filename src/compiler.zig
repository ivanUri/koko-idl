//! Multi-file compiler facade with deterministic global symbols.
const std = @import("std");
const ast = @import("ast.zig");
const parser = @import("parser.zig");
const semantic = @import("semantic.zig");
const diagnostic = @import("diagnostic.zig");

pub const Input = struct {
    path: []const u8,
    source: []const u8,
};

pub const SymbolKind = enum { interface, dictionary, enumeration, typedef, callback, namespace };
pub const Symbol = struct {
    id: u64,
    name: []const u8,
    path: []const u8,
    kind: SymbolKind,
};
pub const Compilation = struct {
    document: ast.Document,
    symbols: []const Symbol,
};
pub const Error = parser.Error || semantic.Error || error{OutOfMemory};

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

    for (inputs) |input| {
        const doc = parser.parseDocumentWithDiagnostics(allocator, input.source, report, input.path) catch |err| return err;
        for (doc.interfaces) |item| {
            try interfaces.append(allocator, item);
            try definitions.append(allocator, .{ .interface = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.interface, item.name), .name = item.name, .path = input.path, .kind = .interface });
        }
        for (doc.dictionaries) |item| {
            try dictionaries.append(allocator, item);
            try definitions.append(allocator, .{ .dictionary = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.dictionary, item.name), .name = item.name, .path = input.path, .kind = .dictionary });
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
        }
        for (doc.callbacks) |item| {
            try callbacks.append(allocator, item);
            try definitions.append(allocator, .{ .callback = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.callback, item.name), .name = item.name, .path = input.path, .kind = .callback });
        }
        for (doc.namespaces) |item| {
            try namespaces.append(allocator, item);
            try definitions.append(allocator, .{ .namespace = item });
            try appendSymbol(&symbols, allocator, .{ .id = hash(.namespace, item.name), .name = item.name, .path = input.path, .kind = .namespace });
        }
        for (doc.includes) |item| {
            try includes.append(allocator, item);
            try definitions.append(allocator, .{ .include = item });
        }
    }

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
    semantic.analyze(document) catch |err| {
        try report.add(.{ .code = .semantic_error, .message = @errorName(err) });
        return err;
    };
    return .{ .document = document, .symbols = try symbols.toOwnedSlice(allocator) };
}

test "compile multiple files with cross-file references and stable symbols" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const inputs = [_]Input{
        .{ .path = "child.idl", .source = "interface Child : Base {};" },
        .{ .path = "base.idl", .source = "interface Base {};" },
    };
    const result = try compile(arena.allocator(), &inputs, &report);
    try std.testing.expectEqual(@as(usize, 2), result.document.interfaces.len);
    try std.testing.expectEqualStrings("Base", result.symbols[0].name);
    try std.testing.expectEqualStrings("Child", result.symbols[1].name);
    try std.testing.expectEqual(@as(usize, 0), report.items.items.len);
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
