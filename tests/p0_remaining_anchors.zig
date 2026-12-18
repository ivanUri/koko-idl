//! Audit manifest for the 27 residual P0 anchors.
//!
//! This standalone test is an audit guard, not a conformance ledger. It keeps
//! the residual set explicit and deliberately does not mark any entry PASS.

const std = @import("std");

const remaining_anchor_ids = [_][]const u8{
    "whatwg.sections.introduction",
    "whatwg.sections.idl",
    "whatwg.sections.idl-exceptions",
    "whatwg.sections.idl-DOMException-error-names",
    "whatwg.sections.javascript-binding",
    "whatwg.sections.common",
    "whatwg.sections.idl-DOMException",
    "whatwg.sections.legacy-constructs",
    "whatwg.sections.acknowledgements",
    "whatwg.sections.idl-grammar",
    "whatwg.sections.conventions",
    "whatwg.sections.conformance",
    "whatwg.algorithm_blocks.algorithm-line-707",
    "whatwg.algorithm_blocks.algorithm-line-802",
    "whatwg.algorithm_blocks.algorithm-line-2388",
    "whatwg.algorithm_blocks.algorithm-line-3825",
    "whatwg.algorithm_blocks.algorithm-line-3843",
    "whatwg.algorithm_blocks.algorithm-line-5348",
    "whatwg.algorithm_blocks.algorithm-line-10079",
    "whatwg.algorithm_blocks.algorithm-line-10094",
    "whatwg.algorithm_blocks.algorithm-line-11904",
    "whatwg.algorithm_blocks.algorithm-line-12648",
    "whatwg.algorithm_blocks.algorithm-line-13912",
    "whatwg.algorithm_blocks.algorithm-line-13970",
    "whatwg.algorithm_blocks.algorithm-line-14264",
    "whatwg.algorithm_blocks.algorithm-line-14286",
    "whatwg.algorithm_blocks.algorithm-line-14385",
};

test "P0 residual anchor manifest contains all 27 entries" {
    try std.testing.expectEqual(@as(usize, 27), remaining_anchor_ids.len);
    for (remaining_anchor_ids) |id| {
        try std.testing.expect(id.len != 0);
    }
}

test "P0 residual anchor manifest has unique IDs" {
    for (remaining_anchor_ids, 0..) |id, index| {
        for (remaining_anchor_ids[index + 1 ..]) |other| {
            try std.testing.expect(!std.mem.eql(u8, id, other));
        }
    }
}
