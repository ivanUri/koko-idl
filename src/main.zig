//! Simple CLI for the initial compiler slice.
const std = @import("std");
const idl = @import("koko_idl");

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.page_allocator;
    const args = try init.minimal.args.toSlice(allocator);
    defer allocator.free(args);

    if (args.len != 3 or !std.mem.eql(u8, args[1], "check")) {
        std.debug.print("Usage: koko-idl check <file.idl>\n", .{});
        return error.InvalidArguments;
    }
    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], allocator, .limited(16 * 1024 * 1024));
    defer allocator.free(source);
    const summary = try idl.parser.parse(source);
    std.debug.print("Valid initial-subset WebIDL: {d} interfaces, {d} attributes, {d} operations\n", .{
        summary.interfaces, summary.attributes, summary.operations,
    });
}
