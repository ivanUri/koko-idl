//! CLI for the initial compiler slice.
const std = @import("std");
const idl = @import("koko_idl");

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.page_allocator;
    const args = try init.minimal.args.toSlice(allocator);
    defer allocator.free(args);

    if (args.len < 3 or
        (!std.mem.eql(u8, args[1], "check") and !std.mem.eql(u8, args[1], "generate")))
    {
        std.debug.print("Usage: koko-idl check <file.idl> | generate <file.idl> <output.zig>\n", .{});
        return error.InvalidArguments;
    }
    const generating = std.mem.eql(u8, args[1], "generate");
    if (args.len != (if (generating) @as(usize, 4) else @as(usize, 3))) return error.InvalidArguments;

    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], allocator, .limited(16 * 1024 * 1024));
    defer allocator.free(source);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const doc = try idl.parser.parseDocument(arena.allocator(), source);
    try idl.semantic.analyze(doc);

    if (generating) {
        const output = try idl.codegen.generate(allocator, doc);
        defer allocator.free(output);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = output });
        std.debug.print("Generated {s}\n", .{args[3]});
        return;
    }

    var attributes: usize = 0;
    var operations: usize = 0;
    for (doc.interfaces) |iface| {
        for (iface.members) |member| switch (member) {
            .attribute => attributes += 1,
            .operation => operations += 1,
        };
    }
    std.debug.print("Valid initial-subset WebIDL: {d} interfaces, {d} attributes, {d} operations\n", .{
        doc.interfaces.len, attributes, operations,
    });
}
