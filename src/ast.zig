//! Source-backed WebIDL AST. Every identifier borrows the original source bytes.
//! Node arrays are allocated by the caller's allocator, ideally an arena.
pub const Span = struct {
    start: usize = 0,
    end: usize = 0,
    line: usize = 1,
    column: usize = 1,
};

pub const ExtendedAttribute = struct {
    name: []const u8,
    value: ?[]const u8 = null,
    arguments: []const []const u8 = &.{},
    span: Span = .{},
};

/// Deepest accepted nesting of `<>` and union types. Types are the only
/// recursive grammar production, so this also bounds later walks over them.
/// Walks that expand typedefs add it to their cycle bound, because nesting and
/// typedef hops share one depth counter.
pub const max_type_depth = 128;

pub const Type = struct {
    name: []const u8,
    nullable: bool = false,
    generic_args: []const Type = &.{},
    union_types: []const Type = &.{},
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Argument = struct {
    name: []const u8,
    ty: Type,
    optional: bool = false,
    variadic: bool = false,
    default_value: ?[]const u8 = null,
    extended_attributes: []const ExtendedAttribute = &.{},
    // Covers the complete argument declaration, including its optional
    // extended attributes and default value, but not surrounding trivia.
    span: Span = .{},
};

pub const Attribute = struct {
    name: []const u8,
    ty: Type,
    readonly: bool,
    inherit: bool = false,
    static: bool = false,
    stringifier: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Operation = struct {
    name: []const u8,
    result: Type,
    arguments: []const Argument,
    static: bool = false,
    special: ?[]const u8 = null,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Constant = struct {
    name: []const u8,
    ty: Type,
    value: []const u8,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Constructor = struct {
    arguments: []const Argument,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Iterable = struct {
    key: ?Type = null,
    value: Type,
    async: bool = false,
    arguments: []const Argument = &.{},
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Maplike = struct {
    key: Type,
    value: Type,
    readonly: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Setlike = struct {
    value: Type,
    readonly: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Member = union(enum) {
    attribute: Attribute,
    operation: Operation,
    constant: Constant,
    constructor: Constructor,
    iterable: Iterable,
    maplike: Maplike,
    setlike: Setlike,

    pub fn name(self: Member) []const u8 {
        return switch (self) {
            .attribute => |a| a.name,
            .operation => |o| o.name,
            .constant => |c| c.name,
            .constructor => "constructor",
            .iterable => "@@iterator",
            .maplike => "maplike",
            .setlike => "setlike",
        };
    }
};

pub const Interface = struct {
    name: []const u8,
    members: []const Member,
    inheritance: ?[]const u8 = null,
    partial: bool = false,
    mixin: bool = false,
    callback: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const DictionaryMember = struct {
    name: []const u8,
    ty: Type,
    required: bool = false,
    default_value: ?[]const u8 = null,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Dictionary = struct {
    name: []const u8,
    inheritance: ?[]const u8 = null,
    members: []const DictionaryMember = &.{},
    partial: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Enum = struct {
    name: []const u8,
    values: []const []const u8,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};

pub const Typedef = struct {
    name: []const u8,
    ty: Type,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};
pub const Callback = struct {
    name: []const u8,
    result: Type,
    arguments: []const Argument,
    constructor: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};
pub const Namespace = struct {
    name: []const u8,
    members: []const Member,
    partial: bool = false,
    extended_attributes: []const ExtendedAttribute = &.{},
    span: Span = .{},
};
pub const Include = struct {
    target: []const u8,
    mixin: []const u8,
    span: Span = .{},
};

pub const Definition = union(enum) {
    interface: Interface,
    dictionary: Dictionary,
    enumeration: Enum,
    typedef: Typedef,
    callback: Callback,
    namespace: Namespace,
    include: Include,
};

pub const Document = struct {
    interfaces: []const Interface = &.{},
    dictionaries: []const Dictionary = &.{},
    enumerations: []const Enum = &.{},
    typedefs: []const Typedef = &.{},
    callbacks: []const Callback = &.{},
    namespaces: []const Namespace = &.{},
    includes: []const Include = &.{},
    definitions: []const Definition = &.{},
};
