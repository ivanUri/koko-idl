const std = @import("std");
const idl = @import("koko_idl");

fn lessThan(_: void, left: i96, right: i96) bool {
    return left < right;
}

pub fn main(init: std.process.Init) !void {
    const source =
        "interface Base {}; interface Benchmark : Base { readonly attribute DOMString name; sequence<long> values(); long add(long a, long b); };" ++
        "dictionary Options { boolean enabled = true; sequence<DOMString> labels; };";
    const iterations: usize = 1000;
    const samples: usize = 7;
    var elapsed: [samples]i96 = undefined;
    for (&elapsed) |*sample| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            const document = try idl.parser.parseDocument(arena.allocator(), source);
            try idl.semantic.analyze(document);
        }
        sample.* = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
    }
    std.mem.sort(i96, &elapsed, {}, lessThan);
    const median = elapsed[samples / 2];
    std.debug.print("{{\"iterations\":{d},\"samples\":{d},\"median_elapsed_ns\":{d},\"median_ns_per_document\":{d},\"min_elapsed_ns\":{d},\"max_elapsed_ns\":{d}}}\n", .{
        iterations,
        samples,
        median,
        @divTrunc(median, @as(i96, iterations)),
        elapsed[0],
        elapsed[samples - 1],
    });
}
