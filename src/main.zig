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
            "  koko-idl generate <file.idl> <output.zig>\n" ++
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

fn validate(init: std.process.Init, allocator: std.mem.Allocator, paths: []const []const u8) !void {
    for (paths) |path| {
        var loaded = try readDocument(init, allocator, path);
        defer loaded.arena.deinit();
        defer allocator.free(loaded.source);
        idl.semantic.analyze(loaded.document) catch |err| {
            std.debug.print("{s}: semantic error: {s}\n", .{ path, @errorName(err) });
            return err;
        };
        std.debug.print("{s}: valid ({d} interfaces, {d} dictionaries, {d} enums)\n", .{
            path, loaded.document.interfaces.len, loaded.document.dictionaries.len, loaded.document.enumerations.len,
        });
    }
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
        return validate(init, allocator, args[2..]);
    }
    if (args.len < 3) {
        usage();
        return error.InvalidArguments;
    }

    var loaded = try readDocument(init, allocator, args[2]);
    defer loaded.arena.deinit();
    defer allocator.free(loaded.source);
    try idl.semantic.analyze(loaded.document);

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
    if (std.mem.eql(u8, args[1], "dump-ir")) {
        const module = try idl.ir.lower(loaded.arena.allocator(), loaded.document);
        for (module.enumerations) |item| std.debug.print("enum {s} ({d} values)\n", .{ item.name, item.values.len });
        for (module.dictionaries) |item| std.debug.print("dictionary {s} ({d} members)\n", .{ item.name, item.members.len });
        for (module.interfaces) |item| std.debug.print("interface {s} ({d} members)\n", .{ item.name, item.members.len });
        return;
    }
    if (std.mem.eql(u8, args[1], "generate")) {
        if (args.len != 4) return error.InvalidArguments;
        const output = try idl.codegen.generate(allocator, loaded.document);
        defer allocator.free(output);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = output });
        std.debug.print("Generated {s}\n", .{args[3]});
        return;
    }
    usage();
    return error.InvalidArguments;
}
