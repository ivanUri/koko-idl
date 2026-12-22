//! Standalone CLI for parsing, validating, inspecting and generating WebIDL.
const std = @import("std");
const idl = @import("koko_idl");

const version = "0.2.0";

fn usage() void {
    std.debug.print(
        "Usage:\n" ++
            "  koko-idl check <file.idl> [more.idl ...]\n" ++
            "  koko-idl validate <file.idl> [more.idl ...]\n" ++
            "  koko-idl parse <file.idl>\n" ++
            "  koko-idl inspect <file.idl>\n" ++
            "  koko-idl dump-ir <file.idl>\n" ++
            "  koko-idl generate [--utf8-strings] <file.idl> [more.idl ...] <output.zig>\n" ++
            "  koko-idl generate-bindings [--runtime-import <path>] <file.idl> [more.idl ...] <output.zig>\n" ++
            "  koko-idl version | help\n",
        .{},
    );
}

fn readDocument(init: std.process.Init, allocator: std.mem.Allocator, path: []const u8) !struct { source: []u8, document: idl.ast.Document, arena: std.heap.ArenaAllocator } {
    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, allocator, .limited(64 * 1024 * 1024));
    errdefer allocator.free(source);
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const document = idl.parser.parseDocument(arena.allocator(), source) catch |err| {
        std.debug.print("{s}: parse error: {s}\n", .{ path, @errorName(err) });
        return err;
    };
    return .{ .source = source, .document = document, .arena = arena };
}

fn validate(init: std.process.Init, allocator: std.mem.Allocator, paths: []const []const u8, json: bool) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var inputs: std.ArrayList(idl.compiler.Input) = .empty;
    var sources: std.ArrayList([]u8) = .empty;
    defer {
        for (sources.items) |source| allocator.free(source);
        sources.deinit(allocator);
        inputs.deinit(allocator);
    }
    for (paths) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, allocator, .limited(64 * 1024 * 1024));
        try sources.append(allocator, source);
        try inputs.append(allocator, .{ .path = path, .source = source });
    }
    var report = idl.diagnostic.Report.init(allocator);
    defer report.deinit();
    const result = idl.compiler.compile(arena.allocator(), inputs.items, &report) catch |err| {
        const output = try report.toJson(allocator);
        defer allocator.free(output);
        if (json) std.debug.print("{s}\n", .{output}) else std.debug.print("validation failed: {s}\n{s}\n", .{ @errorName(err), output });
        return err;
    };
    if (json) {
        std.debug.print("{{\"valid\":true,\"symbols\":{d},\"interfaces\":{d},\"dictionaries\":{d},\"enums\":{d}}}\n", .{
            result.symbols.len, result.document.interfaces.len, result.document.dictionaries.len, result.document.enumerations.len,
        });
    } else {
        std.debug.print("valid ({d} symbols, {d} interfaces, {d} dictionaries, {d} enums)\n", .{
            result.symbols.len, result.document.interfaces.len, result.document.dictionaries.len, result.document.enumerations.len,
        });
    }
}

fn generate(init: std.process.Init, allocator: std.mem.Allocator, paths: []const []const u8, output_path: []const u8, strings: idl.codegen.StringEncoding) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var inputs: std.ArrayList(idl.compiler.Input) = .empty;
    var sources: std.ArrayList([]u8) = .empty;
    defer {
        for (sources.items) |source| allocator.free(source);
        sources.deinit(allocator);
        inputs.deinit(allocator);
    }
    for (paths) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, allocator, .limited(64 * 1024 * 1024));
        try sources.append(allocator, source);
        try inputs.append(allocator, .{ .path = path, .source = source });
    }
    var report = idl.diagnostic.Report.init(allocator);
    defer report.deinit();
    const module = idl.compiler.compileIR(arena.allocator(), inputs.items, &report) catch |err| {
        const diagnostics = try report.toJson(allocator);
        defer allocator.free(diagnostics);
        std.debug.print("generation failed: {s}\n{s}\n", .{ @errorName(err), diagnostics });
        return err;
    };
    const output = try idl.codegen.generateIRWithOptions(allocator, module, .{ .strings = strings });
    defer allocator.free(output);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output_path, .data = output });
}

fn generateBindings(init: std.process.Init, allocator: std.mem.Allocator, paths: []const []const u8, output_path: []const u8, runtime_import: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var inputs: std.ArrayList(idl.compiler.Input) = .empty;
    var sources: std.ArrayList([]u8) = .empty;
    defer {
        for (sources.items) |source| allocator.free(source);
        sources.deinit(allocator);
        inputs.deinit(allocator);
    }
    for (paths) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, allocator, .limited(64 * 1024 * 1024));
        try sources.append(allocator, source);
        try inputs.append(allocator, .{ .path = path, .source = source });
    }
    var report = idl.diagnostic.Report.init(allocator);
    defer report.deinit();
    const module = idl.compiler.compileIR(arena.allocator(), inputs.items, &report) catch |err| {
        const diagnostics = try report.toJson(allocator);
        defer allocator.free(diagnostics);
        std.debug.print("binding generation failed: {s}\n{s}\n", .{ @errorName(err), diagnostics });
        return err;
    };
    const output = try idl.binding_codegen.generateIR(allocator, module, runtime_import);
    defer allocator.free(output);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output_path, .data = output });
}

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.page_allocator;
    const args = try init.minimal.args.toSlice(allocator);
    defer allocator.free(args);
    if (args.len < 2 or std.mem.eql(u8, args[1], "help") or std.mem.eql(u8, args[1], "--help")) {
        usage();
        return;
    }
    if (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version")) {
        std.debug.print("koko-idl {s}\n", .{version});
        return;
    }
    if (std.mem.eql(u8, args[1], "check") or std.mem.eql(u8, args[1], "validate")) {
        if (args.len < 3) return error.InvalidArguments;
        const json = std.mem.eql(u8, args[2], "--json");
        const paths = if (json) args[3..] else args[2..];
        if (paths.len == 0) return error.InvalidArguments;
        return validate(init, allocator, paths, json);
    }
    if (args.len < 3) {
        usage();
        return error.InvalidArguments;
    }

    if (std.mem.eql(u8, args[1], "generate")) {
        const utf8 = args.len > 2 and std.mem.eql(u8, args[2], "--utf8-strings");
        const first_path: usize = if (utf8) 3 else 2;
        if (args.len < first_path + 2) return error.InvalidArguments;
        return generate(init, allocator, args[first_path .. args.len - 1], args[args.len - 1], if (utf8) .utf8 else .utf16);
    }
    if (std.mem.eql(u8, args[1], "generate-bindings")) {
        var first_path: usize = 2;
        var runtime_import: []const u8 = "src/binding.zig";
        if (args.len >= 4 and std.mem.eql(u8, args[2], "--runtime-import")) {
            runtime_import = args[3];
            first_path = 4;
        }
        if (args.len - first_path < 2) return error.InvalidArguments;
        return generateBindings(init, allocator, args[first_path .. args.len - 1], args[args.len - 1], runtime_import);
    }

    const dump_json = std.mem.eql(u8, args[1], "dump-ir") and args.len == 4 and std.mem.eql(u8, args[2], "--json");
    const input_path = if (dump_json) args[3] else args[2];
    var loaded = try readDocument(init, allocator, input_path);
    defer loaded.arena.deinit();
    defer allocator.free(loaded.source);

    if (std.mem.eql(u8, args[1], "parse") or std.mem.eql(u8, args[1], "inspect")) {
        std.debug.print("interfaces={d} dictionaries={d} enums={d} typedefs={d} callbacks={d} namespaces={d} includes={d}\n", .{
            loaded.document.interfaces.len,
            loaded.document.dictionaries.len,
            loaded.document.enumerations.len,
            loaded.document.typedefs.len,
            loaded.document.callbacks.len,
            loaded.document.namespaces.len,
            loaded.document.includes.len,
        });
        return;
    }
    try idl.semantic.analyze(loaded.document);
    if (std.mem.eql(u8, args[1], "dump-ir")) {
        const module = try idl.ir.lower(loaded.arena.allocator(), loaded.document);
        if (dump_json) {
            const json = try idl.ir.toJson(allocator, module);
            defer allocator.free(json);
            std.debug.print("{s}\n", .{json});
            return;
        }
        for (module.enumerations) |item| std.debug.print("enum {s} ({d} values)\n", .{ item.name, item.values.len });
        for (module.dictionaries) |item| std.debug.print("dictionary {s} ({d} members)\n", .{ item.name, item.members.len });
        for (module.interfaces) |item| std.debug.print("interface {s} ({d} members)\n", .{ item.name, item.members.len });
        return;
    }
    usage();
    return error.InvalidArguments;
}
