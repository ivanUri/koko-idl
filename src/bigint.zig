//! Shared runtime-neutral owned BigInt representation.
//!
//! This small module is intentionally independent of the JavaScript adapter so
//! executable bindings can expose the same canonical BigInt ABI without
//! importing the complete conversion graph.

pub const BigInt = struct {
    negative: bool,
    limbs: []u64,
    allocator: @import("std").mem.Allocator,

    pub fn deinit(self: *BigInt) void {
        self.allocator.free(self.limbs);
        self.limbs = &.{};
        self.negative = false;
    }
};
