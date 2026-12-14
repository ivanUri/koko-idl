const std = @import("std");
const idl = @import("koko_idl");

pub fn main(init: std.process.Init) !void {
    const source =
        "interface Base {}; interface Benchmark : Base { readonly attribute DOMString name; sequence<long> values(); long add(long a, long b); };" ++
        "dictionary Options { boolean enabled = true; sequence<DOMString> labels; };";
    const iterations: usize = 1000;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const start = std.Io.Clock.awake.now(init.io);
    for (0..iterations) |_| {
        const document = try idl.parser.parseDocument(arena.allocator(), source);
        try idl.semantic.analyze(document);
    }
    const elapsed_ns = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    std.debug.print("{{\"iterations\":{d},\"elapsed_ns\":{d},\"ns_per_document\":{d}}}\n", .{
        iterations,
        elapsed_ns,
        @divTrunc(elapsed_ns, @as(i96, iterations)),
    });
}
