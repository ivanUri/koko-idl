//! Source-backed AST. Every identifier borrows the original source bytes.
//! Node arrays are allocated by the caller's allocator, ideally an arena.
pub const Type = struct {
    name: []const u8,
    nullable: bool = false,
};

pub const Argument = struct {
    name: []const u8,
    ty: Type,
};

pub const Attribute = struct {
    name: []const u8,
    ty: Type,
    readonly: bool,
};

pub const Operation = struct {
    name: []const u8,
    result: Type,
    arguments: []const Argument,
};

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,

    pub fn name(self: Member) []const u8 {
        return switch (self) {
            .attribute => |a| a.name,
            .operation => |o| o.name,
        };
    }
};

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
};

pub const Document = struct {
    interfaces: []const Interface,
};
