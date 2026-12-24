//! Deterministic semantic validation for the source-backed WebIDL AST.
//! This pass deliberately reports unsupported semantic combinations instead
//! of letting them leak into code generation.
const std = @import("std");
const ast = @import("ast.zig");

pub const Error = error{
    DuplicateInterface,
    DuplicateDefinition,
    DuplicateMember,
    DuplicateArgument,
    DuplicateDictionaryMember,
    InvalidNullableVoid,
    InvalidArgumentOrder,
    UnknownType,
    UnknownInheritance,
    InheritanceCycle,
    UnknownMixin,
    InvalidUnion,
    InvalidGenericArity,
    InvalidRecordKey,
    InvalidOverload,
    MissingPrimaryDefinition,
    InvalidDictionaryInheritanceCycle,
    TypedefCycle,
    InvalidMixinInheritance,
    InvalidDictionaryDefault,
    InvalidNullableDictionary,
    InvalidNamespaceMember,
    InvalidMixinMember,
    InvalidAsyncIterableArguments,
    InvalidCollectionMember,
    MultipleCollectionDeclarations,
    ConflictingCollectionDeclarations,
    InvalidConstantValue,
    InvalidCallbackInterface,
    InvalidStringifier,
    InvalidInheritedAttribute,
    InvalidIdentifier,
    InvalidArgumentDefault,
    InvalidDictionaryMemberCycle,
    DuplicateEnumValue,
    InvalidIncludesTarget,
    InvalidNullableType,
    InvalidUndefinedArgument,
    InvalidSpecialOperation,
    DuplicateSpecialOperation,
    MissingSpecialGetter,
    InvalidIterableArguments,
    InvalidTypeExtendedAttribute,
    InvalidExposedAttribute,
    InvalidGlobalAttribute,
    InvalidExtendedAttribute,
    InvalidObservableArrayType,
    InvalidObservableArrayUse,
    InvalidEnumeration,
    InvalidOperation,
    InvalidAttributeType,
    InvalidIterableDeclaration,
    InvalidCollectionOperation,
    InvalidDOMExceptionDerivedInterface,
    OutOfMemory,
};

const CollectionKind = enum { none, iterable, async_iterable, maplike, setlike };

const CollectionInfo = struct {
    kind: CollectionKind,
    readonly: bool = false,
    async_pair: bool = false,
    key: ?ast.Type = null,
    value: ?ast.Type = null,
    owner_name: []const u8 = "",
};

const CollectionDeclarations = struct {
    count: usize = 0,
    has_iterable: bool = false,
    has_async_iterable: bool = false,
    has_maplike: bool = false,
    has_setlike: bool = false,
};

fn equal(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn validateIdentifier(name: []const u8, allow_empty: bool) Error!void {
    if (allow_empty and name.len == 0) return;
    if (name.len == 0 or name[0] == '_' or equal(name, "constructor") or equal(name, "toString")) return error.InvalidIdentifier;
}

fn builtin(name: []const u8) bool {
    const names = [_][]const u8{
        "any",             "boolean",            "byte",           "octet",              "short",           "unsigned short",      "long",         "unsigned long",
        "long long",       "unsigned long long", "float",          "unrestricted float", "double",          "unrestricted double", "DOMString",    "USVString",
        "bigint",          "ByteString",         "undefined",      "object",             "symbol",          "ArrayBuffer",         "DataView",     "Int8Array",
        "Int16Array",      "Int32Array",         "Uint8Array",     "Uint8ClampedArray",  "Uint16Array",     "Uint32Array",         "Float32Array", "Float64Array",
        "BigInt64Array",   "BigUint64Array",     "Float16Array",   "SharedArrayBuffer",  "ArrayBufferView", "BufferSource",        "sequence",     "FrozenArray",
        "ObservableArray", "Promise",            "async_sequence", "record",             "Function",        "VoidFunction",
    };
    for (names) |item| if (equal(name, item)) return true;
    return false;
}

/// Built-in platform objects participate in the same object-valued semantic
/// categories as declared interfaces even though they are not declared in the
/// input IDL document.
fn interfaceObjectBuiltin(name: []const u8) bool {
    const names = [_][]const u8{
        "ArrayBuffer",       "SharedArrayBuffer", "DataView",      "ArrayBufferView",
        "Int8Array",         "Int16Array",        "Int32Array",    "Uint8Array",
        "Uint8ClampedArray", "Uint16Array",       "Uint32Array",   "Float16Array",
        "Float32Array",      "Float64Array",      "BigInt64Array", "BigUint64Array",
    };
    for (names) |candidate| if (equal(candidate, name)) return true;
    return false;
}

fn typeExists(doc: ast.Document, name: []const u8) bool {
    if (builtin(name)) return true;
    if (doc.symbol_index) |index| {
        const declared_interface = if (index.interfaces.get(name)) |interface_index| !doc.interfaces[interface_index].mixin else false;
        return declared_interface or index.dictionaries.get(name) != null or
            index.enumerations.get(name) != null or index.typedefs.get(name) != null or index.callbacks.get(name) != null;
    }
    for (doc.interfaces) |item| if (equal(item.name, name) and !item.mixin) return true;
    for (doc.dictionaries) |item| if (equal(item.name, name)) return true;
    for (doc.enumerations) |item| if (equal(item.name, name)) return true;
    for (doc.typedefs) |item| if (equal(item.name, name)) return true;
    for (doc.callbacks) |item| if (equal(item.name, name)) return true;
    return false;
}

fn typeEquivalent(a: ast.Type, b: ast.Type) bool {
    if (!equal(a.name, b.name) or a.nullable != b.nullable or a.generic_args.len != b.generic_args.len or a.union_types.len != b.union_types.len) return false;
    for (a.generic_args, b.generic_args) |left, right| if (!typeEquivalent(left, right)) return false;
    for (a.union_types, b.union_types) |left, right| if (!typeEquivalent(left, right)) return false;
    return true;
}

fn resolvedType(doc: ast.Document, ty: ast.Type, depth: usize) ast.Type {
    if (depth > doc.typedefs.len + ast.max_type_depth or ty.union_types.len != 0 or ty.generic_args.len != 0) return ty;
    if (doc.symbol_index) |index| if (index.typedefs.get(ty.name)) |typedef_index| if (index.resolved_typedefs) |resolved| if (resolved[typedef_index]) |cached| {
        var result = cached;
        result.nullable = result.nullable or ty.nullable;
        return result;
    };
    var current = ty;
    var nullable = ty.nullable;
    var hops: usize = 0;
    while (typedefIndex(doc, current.name)) |index| {
        if (hops > doc.typedefs.len + ast.max_type_depth) {
            current.nullable = current.nullable or nullable;
            return current;
        }
        nullable = nullable or current.nullable or doc.typedefs[index].ty.nullable;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (current.union_types.len != 0 or current.generic_args.len != 0) {
            current.nullable = current.nullable or nullable;
            return current;
        }
    }
    current.nullable = current.nullable or nullable;
    return current;
}

/// Precompute the terminal type and accumulated nullability for every direct
/// typedef chain once per compilation. The semantic pass still keeps the
/// iterative fallback for callers that provide an unindexed AST directly.
fn cacheTypedefResolutions(allocator: std.mem.Allocator, doc: ast.Document) Error!void {
    const symbol_index = doc.symbol_index orelse return;
    const resolved = symbol_index.resolved_typedefs orelse return;
    var path: std.ArrayList(usize) = .empty;
    defer path.deinit(allocator);

    for (doc.typedefs, 0..) |_, start| {
        if (resolved[start] != null) continue;
        path.clearRetainingCapacity();
        var current = start;
        var terminal: ast.Type = doc.typedefs[start].ty;
        var terminal_is_direct_target = false;
        while (true) {
            if (resolved[current]) |cached| {
                terminal = cached;
                break;
            }
            try path.append(allocator, current);
            const target = doc.typedefs[current].ty;
            if (target.union_types.len != 0 or target.generic_args.len != 0) {
                terminal = target;
                terminal_is_direct_target = true;
                break;
            }
            const next = typedefIndex(doc, target.name) orelse {
                terminal = target;
                terminal_is_direct_target = true;
                break;
            };
            current = next;
        }
        var path_index = path.items.len;
        while (path_index != 0) {
            path_index -= 1;
            var cached = terminal;
            // The terminal typedef already contains its own target's
            // nullability. Every earlier alias must add only its direct
            // target nullability while walking back toward the root.
            if (!(terminal_is_direct_target and path_index == path.items.len - 1)) {
                cached.nullable = cached.nullable or doc.typedefs[path.items[path_index]].ty.nullable;
            }
            resolved[path.items[path_index]] = cached;
            terminal = cached;
        }
    }
}

fn typeEquivalentResolved(doc: ast.Document, left: ast.Type, right: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return false;
    const a = resolvedType(doc, left, depth);
    const b = resolvedType(doc, right, depth);
    if (!equal(a.name, b.name) or a.nullable != b.nullable or a.generic_args.len != b.generic_args.len or
        a.union_types.len != b.union_types.len) return false;
    for (a.generic_args, b.generic_args) |left_arg, right_arg| if (!typeEquivalentResolved(doc, left_arg, right_arg, depth + 1)) return false;
    for (a.union_types, b.union_types) |left_member, right_member| if (!typeEquivalentResolved(doc, left_member, right_member, depth + 1)) return false;
    return true;
}

fn validateTypeImpl(doc: ast.Document, ty: ast.Type, depth: usize) Error!void {
    if (depth > doc.typedefs.len + ast.max_type_depth) return error.TypedefCycle;
    if (ty.union_types.len == 0 and ty.generic_args.len == 0) {
        if (typedefIndex(doc, ty.name)) |index| {
            // The typedef graph is validated once up front. Do not recursively
            // re-walk a long alias chain for every use site.
            _ = index;
            return;
        }
    }
    if (ty.nullable and equal(ty.name, "undefined")) return error.InvalidNullableVoid;
    if (ty.nullable and (equal(ty.name, "any") or equal(ty.name, "Promise") or equal(ty.name, "ObservableArray"))) return error.InvalidNullableType;
    if (ty.union_types.len != 0) {
        if (ty.union_types.len < 2) return error.InvalidUnion;
        for (ty.union_types) |item| {
            try validateType(doc, item);
            // A typedef whose target is nullable is not itself a nullable
            // union-member syntax node. Preserve that distinction while
            // still allowing the explicit `long?` member form from the
            // union grammar.
            if (item.union_types.len == 0 and !item.nullable and typeIncludesNullableResolved(doc, item, 0))
                return error.InvalidUnion;
        }

        // The WHATWG union algorithms operate on flattened member types. A
        // nullable nested union contributes its inner flattened members and
        // one nullable-member count; it is not itself a single opaque member.
        const nullable_members = nullableUnionMemberCountResolved(doc, ty, 0);
        if (nullable_members > 1) return error.InvalidUnion;
        const flattened_count = flattenedUnionMemberCount(ty);
        for (0..flattened_count) |i| {
            const item = flattenedUnionMemberAt(ty, i);
            if (equal(item.name, "any")) return error.InvalidUnion;
            if (nullable_members == 1 and includesDictionaryType(doc, item)) return error.InvalidNullableType;
            for (0..i) |j| {
                const previous = flattenedUnionMemberAt(ty, j);
                if (typeEquivalentResolved(doc, previous, item, 0) or !typesDistinguishable(doc, previous, item)) return error.InvalidUnion;
            }
        }
        if (ty.nullable and nullable_members == 0) {
            for (0..flattened_count) |i| if (includesDictionaryType(doc, flattenedUnionMemberAt(ty, i))) return error.InvalidNullableType;
        }
        return;
    }
    if (!typeExists(doc, ty.name)) return error.UnknownType;
    for (ty.generic_args) |arg| try validateType(doc, arg);
    if (equal(ty.name, "sequence") or equal(ty.name, "FrozenArray") or
        equal(ty.name, "ObservableArray") or equal(ty.name, "async_sequence") or equal(ty.name, "Promise"))
    {
        if (ty.generic_args.len != 1) return error.InvalidGenericArity;
    } else if (equal(ty.name, "record")) {
        if (ty.generic_args.len != 2) return error.InvalidGenericArity;
        if (ty.generic_args[0].nullable or ty.generic_args[0].union_types.len != 0 or
            (!equal(ty.generic_args[0].name, "DOMString") and !equal(ty.generic_args[0].name, "USVString") and !equal(ty.generic_args[0].name, "ByteString"))) return error.InvalidRecordKey;
    } else if (ty.generic_args.len != 0) return error.InvalidGenericArity;
}

fn validateType(doc: ast.Document, ty: ast.Type) Error!void {
    try validateTypeExtendedAttributes(doc, ty);
    // A non-nullable direct alias has already had its target checked by the
    // typedef graph pass. Avoid expanding a long chain once per declaration;
    // nullable aliases still need the resolved target for restriction checks.
    if (!ty.nullable and ty.union_types.len == 0 and ty.generic_args.len == 0 and typedefIndex(doc, ty.name) != null) {
        try validateTypeImpl(doc, ty, 0);
        return;
    }
    const resolved = resolvedType(doc, ty, 0);
    if (resolved.nullable and equal(resolved.name, "undefined")) return error.InvalidNullableVoid;
    if (resolved.nullable and (equal(resolved.name, "any") or equal(resolved.name, "Promise") or
        equal(resolved.name, "ObservableArray"))) return error.InvalidNullableType;
    try validateTypeImpl(doc, ty, 0);
}

fn isDirectType(doc: ast.Document, ty: ast.Type, name: []const u8) bool {
    const resolved = resolvedType(doc, ty, 0);
    return resolved.union_types.len == 0 and equal(resolved.name, name);
}

fn containsTopLevelTypeNameResolved(doc: ast.Document, ty: ast.Type, name: []const u8, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return false;
    const resolved = resolvedType(doc, ty, depth);
    if (resolved.union_types.len != 0) {
        for (resolved.union_types) |member| if (containsTopLevelTypeNameResolved(doc, member, name, depth + 1)) return true;
        return false;
    }
    return equal(resolved.name, name);
}

/// Async-sequence values are references without an IDL literal representation
/// and are not valid attribute values.  Sequence and record attributes remain
/// accepted for compatibility with the project's existing IR/codegen fixtures;
/// those fixtures intentionally exercise their canonical lowering paths.
fn validateAttributeValueType(doc: ast.Document, ty: ast.Type) Error!void {
    if (containsTopLevelTypeNameResolved(doc, ty, "async_sequence", 0))
        return error.InvalidAttributeType;
}

const DistinguishCategory = enum {
    unknown,
    undefined,
    boolean,
    numeric,
    bigint,
    string,
    object,
    symbol,
    interface_like,
    callback_function,
    dictionary_like,
    async_sequence,
    sequence_like,
};

fn distinguishCategory(doc: ast.Document, ty: ast.Type) DistinguishCategory {
    const resolved = resolvedType(doc, ty, 0);
    if (resolved.name.ptr != ty.name.ptr or resolved.nullable != ty.nullable or
        resolved.generic_args.len != ty.generic_args.len or resolved.union_types.len != ty.union_types.len)
        return distinguishCategory(doc, resolved);
    if (equal(ty.name, "undefined")) return .undefined;
    if (equal(ty.name, "boolean")) return .boolean;
    if (equal(ty.name, "byte") or equal(ty.name, "octet") or equal(ty.name, "short") or
        equal(ty.name, "unsigned short") or equal(ty.name, "long") or equal(ty.name, "unsigned long") or
        equal(ty.name, "long long") or equal(ty.name, "unsigned long long") or equal(ty.name, "float") or
        equal(ty.name, "unrestricted float") or equal(ty.name, "double") or equal(ty.name, "unrestricted double")) return .numeric;
    if (equal(ty.name, "bigint")) return .bigint;
    if (equal(ty.name, "Function") or equal(ty.name, "VoidFunction")) return .callback_function;
    if (equal(ty.name, "DOMString") or equal(ty.name, "USVString") or equal(ty.name, "ByteString")) return .string;
    if (equal(ty.name, "object")) return .object;
    if (equal(ty.name, "symbol")) return .symbol;
    if (equal(ty.name, "sequence") or equal(ty.name, "FrozenArray") or equal(ty.name, "ObservableArray")) return .sequence_like;
    if (equal(ty.name, "async_sequence")) return .async_sequence;
    if (equal(ty.name, "record")) return .dictionary_like;
    if (equal(ty.name, "Promise") and resolved.generic_args.len == 1) return .interface_like;
    for (doc.interfaces) |item| if (equal(item.name, ty.name)) return if (item.callback) .dictionary_like else .interface_like;
    for (doc.dictionaries) |item| if (equal(item.name, ty.name)) return .dictionary_like;
    for (doc.callbacks) |item| if (equal(item.name, ty.name)) return .callback_function;
    for (doc.enumerations) |item| if (equal(item.name, ty.name)) return .string;
    if (interfaceObjectBuiltin(ty.name) or equal(ty.name, "BufferSource")) return .interface_like;
    return .unknown;
}

fn callbackTreatsNonObjectAsNull(doc: ast.Document, name: []const u8) bool {
    for (doc.callbacks) |callback| if (equal(callback.name, name)) return extendedAttribute(callback.extended_attributes, "LegacyTreatNonObjectAsNull") != null;
    return false;
}

fn includesNullable(ty: ast.Type) bool {
    if (ty.nullable) return true;
    return ty.union_types.len != 0 and nullableUnionMemberCount(ty) == 1;
}

fn nullableUnionMemberCount(ty: ast.Type) usize {
    if (ty.union_types.len == 0) return if (ty.nullable) 1 else 0;
    var count: usize = 0;
    for (ty.union_types) |member| count += nullableUnionMemberCount(member);
    return count;
}

fn nullableUnionMemberCountResolved(doc: ast.Document, ty: ast.Type, depth: usize) usize {
    if (depth > doc.typedefs.len + ast.max_type_depth) return 2;
    var current = ty;
    var nullable = ty.nullable;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        const index = typedefIndex(doc, current.name) orelse break;
        nullable = nullable or current.nullable or doc.typedefs[index].ty.nullable;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return 2;
    }
    current.nullable = current.nullable or nullable;
    if (current.union_types.len == 0) return if (current.nullable) 1 else 0;
    var count: usize = 0;
    for (current.union_types) |member| count += nullableUnionMemberCountResolved(doc, member, depth + 1);
    return count;
}

fn flattenedUnionMemberCount(ty: ast.Type) usize {
    if (ty.union_types.len == 0) return 1;
    var count: usize = 0;
    for (ty.union_types) |member| count += flattenedUnionMemberCount(member);
    return count;
}

fn flattenedUnionMemberAt(ty: ast.Type, index: usize) ast.Type {
    if (ty.union_types.len == 0) {
        var member = ty;
        member.nullable = false;
        return member;
    }
    var remaining = index;
    for (ty.union_types) |nested| {
        const count = flattenedUnionMemberCount(nested);
        if (remaining < count) return flattenedUnionMemberAt(nested, remaining);
        remaining -= count;
    }
    unreachable;
}

fn typeIncludesNullableResolved(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return true;
    var current = ty;
    var nullable = ty.nullable;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        const index = typedefIndex(doc, current.name) orelse break;
        nullable = nullable or current.nullable or doc.typedefs[index].ty.nullable;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return true;
    }
    if (nullable or current.nullable) return true;
    return current.union_types.len != 0 and nullableUnionMemberCount(current) == 1;
}

fn includesDictionaryType(doc: ast.Document, ty: ast.Type) bool {
    return resolvesDictionaryType(doc, ty, 0);
}

fn typeContainsUndefined(ty: ast.Type) bool {
    if (equal(ty.name, "undefined")) return true;
    for (ty.union_types) |member| if (typeContainsUndefined(member)) return true;
    for (ty.generic_args) |member| if (typeContainsUndefined(member)) return true;
    return false;
}

fn typeContainsUndefinedResolved(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return true;
    var current = ty;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        if (equal(current.name, "undefined")) return true;
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return true;
    }
    if (equal(current.name, "undefined")) return true;
    for (current.union_types) |member| if (typeContainsUndefinedResolved(doc, member, depth + 1)) return true;
    // `Promise<undefined>` holds no undefined value of its own, and a record
    // entry may be undefined, as in URLPatternComponentResult.groups.
    if (equal(current.name, "Promise") or equal(current.name, "record")) return false;
    for (current.generic_args) |member| if (typeContainsUndefinedResolved(doc, member, depth + 1)) return true;
    return false;
}

fn resolvesDictionaryType(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    var current = ty;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        if (dictionaryIndex(doc, current.name) != null) return true;
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    }
    if (dictionaryIndex(doc, current.name) != null) return true;
    for (current.union_types) |member| if (resolvesDictionaryType(doc, member, depth + 1)) return true;
    return false;
}

fn typeContainsNullableDictionaryDepth(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    var current = ty;
    var nullable = ty.nullable;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        nullable = nullable or current.nullable;
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    }
    nullable = nullable or current.nullable;
    if (nullable and resolvesDictionaryType(doc, current, depth + 1)) return true;
    for (current.union_types) |member| if (typeContainsNullableDictionaryDepth(doc, member, depth + 1)) return true;
    // Elements of a sequence or record may be null dictionaries.
    return false;
}

fn typeContainsNullableDictionary(doc: ast.Document, ty: ast.Type) bool {
    return typeContainsNullableDictionaryDepth(doc, ty, 0);
}

fn isIntegerType(name: []const u8) bool {
    return equal(name, "byte") or equal(name, "octet") or equal(name, "short") or
        equal(name, "unsigned short") or equal(name, "long") or equal(name, "unsigned long") or
        equal(name, "long long") or equal(name, "unsigned long long");
}

fn isPrimitiveConstantType(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return false;
    const resolved = resolvedType(doc, ty, depth);
    if (resolved.nullable or resolved.union_types.len != 0 or resolved.generic_args.len != 0) return false;
    return equal(resolved.name, "bigint") or equal(resolved.name, "boolean") or
        isIntegerType(resolved.name) or equal(resolved.name, "float") or
        equal(resolved.name, "unrestricted float") or equal(resolved.name, "double") or
        equal(resolved.name, "unrestricted double");
}

fn validateConstantIdentifier(name: []const u8) Error!void {
    try validateIdentifier(name, false);
    if (equal(name, "length") or equal(name, "name") or equal(name, "prototype")) return error.InvalidIdentifier;
}

fn constantLiteral(value: []const u8) bool {
    return equal(value, "true") or equal(value, "false") or isNumericLiteral(value) or isBigIntLiteral(value);
}

fn constantMatchesType(doc: ast.Document, ty: ast.Type, value: []const u8) bool {
    return isPrimitiveConstantType(doc, ty, 0) and constantLiteral(value) and
        defaultMatchesType(doc, ty, value, 0);
}

fn hasTypeExtendedAttribute(ty: ast.Type, name: []const u8) bool {
    for (ty.extended_attributes) |attribute| if (equal(attribute.name, name)) return true;
    for (ty.generic_args) |argument| if (hasTypeExtendedAttribute(argument, name)) return true;
    for (ty.union_types) |member| if (hasTypeExtendedAttribute(member, name)) return true;
    return false;
}

fn knownExtendedAttribute(name: []const u8) bool {
    // Keep this list closed.  An attribute which is not part of the pinned
    // Web IDL vocabulary must not silently pass semantic analysis and later
    // disappear in IR/code generation.  Constructor/Reflect/TreatNullAs are
    // retained because the parser and Gecko corpus use these legacy spellings.
    const names = [_][]const u8{
        "AllowResizable",         "AllowShared",             "Clamp",                   "Constructor",            "CrossOriginIsolated",        "Default",
        "EnforceRange",           "Exposed",                 "Global",                  "LegacyFactoryFunction",  "LegacyLenientSetter",        "LegacyLenientThis",
        "LegacyNamespace",        "LegacyNoInterfaceObject", "LegacyNullToEmptyString", "LegacyOverrideBuiltIns", "LegacyTreatNonObjectAsNull", "LegacyUnenumerableNamedProperties",
        "TreatNonCallableAsNull", "LenientFloat",            "LegacyUnforgeable",       "LegacyWindowAlias",      "NewObject",                  "PutForwards",
        "Reflect",                "Replaceable",             "SameObject",              "SecureContext",          "TreatNullAs",                "Unscopable",
        "CEReactions",            "Serializable",
        // Defined by HTML, WebGL and structured cloning rather than by Web IDL.
                   "HTMLConstructor",         "Transferable",           "SameAgentCluster",           "WebGLHandlesContextLoss",
    };
    for (names) |candidate| if (equal(candidate, name)) return true;
    return isReflectionAttribute(name);
}

/// HTML's refinements of `[Reflect]`.
fn isReflectionAttribute(name: []const u8) bool {
    const names = [_][]const u8{ "ReflectDefault", "ReflectNonNegative", "ReflectPositive", "ReflectPositiveWithFallback", "ReflectRange", "ReflectSetter", "ReflectURL" };
    for (names) |candidate| if (equal(candidate, name)) return true;
    return false;
}

fn validateLegacyNullToEmptyString(ty: ast.Type, attribute: ast.ExtendedAttribute) Error!void {
    if (attribute.value != null or attribute.arguments.len != 0 or ty.nullable or
        (!equal(ty.name, "DOMString") and !equal(ty.name, "USVString"))) return error.InvalidTypeExtendedAttribute;
}

fn validateLegacyTypeExtendedAttribute(ty: ast.Type, attribute: ast.ExtendedAttribute) Error!void {
    if (equal(attribute.name, "LegacyNullToEmptyString")) {
        try validateLegacyNullToEmptyString(ty, attribute);
    } else if (equal(attribute.name, "LegacyTreatNonObjectAsNull") or
        equal(attribute.name, "LegacyOverrideBuiltIns") or
        equal(attribute.name, "LegacyUnenumerableNamedProperties"))
    {
        return error.InvalidTypeExtendedAttribute;
    }
}

fn allBuffers(doc: ast.Document, ty: ast.Type, allow_storage: bool, depth: usize) bool {
    if (depth > ast.max_type_depth) return false;
    const resolved = resolvedType(doc, ty, 0);
    if (resolved.union_types.len != 0) {
        for (resolved.union_types) |member| if (!allBuffers(doc, member, allow_storage, depth + 1)) return false;
        return true;
    }
    if (equal(resolved.name, "ArrayBuffer") or equal(resolved.name, "SharedArrayBuffer") or equal(resolved.name, "BufferSource"))
        return allow_storage;
    return interfaceObjectBuiltin(resolved.name);
}

fn validateTypeExtendedAttributesWithExtra(doc: ast.Document, ty: ast.Type, extra: []const ast.ExtendedAttribute) Error!void {
    if (ty.extended_attributes.len == 0 and extra.len == 0 and !ty.nullable and
        ty.union_types.len == 0 and ty.generic_args.len == 0 and typedefIndex(doc, ty.name) != null) return;
    try validateExtendedAttributeMultiplicity(ty.extended_attributes);
    try validateExtendedAttributeMultiplicity(extra);
    for (ty.extended_attributes) |attribute| if (!knownExtendedAttribute(attribute.name)) return error.InvalidTypeExtendedAttribute;
    for (extra) |attribute| if (!knownExtendedAttribute(attribute.name)) return error.InvalidTypeExtendedAttribute;
    var clamp = false;
    var enforce_range = false;
    const resolved = resolvedType(doc, ty, 0);
    const is_integer = isIntegerType(resolved.name);
    // A union such as AllowSharedBufferSource carries the attribute to each member.
    const is_buffer_view = allBuffers(doc, resolved, false, 0);
    const is_buffer_source = allBuffers(doc, resolved, true, 0);
    const allowed_type_attribute = struct {
        fn check(attribute: ast.ExtendedAttribute) bool {
            return equal(attribute.name, "AllowResizable") or equal(attribute.name, "AllowShared") or
                equal(attribute.name, "Clamp") or equal(attribute.name, "EnforceRange") or
                equal(attribute.name, "LegacyNullToEmptyString");
        }
    }.check;
    for (ty.extended_attributes) |attribute| {
        if (!allowed_type_attribute(attribute)) return error.InvalidTypeExtendedAttribute;
        if (equal(attribute.name, "CrossOriginIsolated") or equal(attribute.name, "SecureContext")) {
            return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "LegacyNullToEmptyString") or
            equal(attribute.name, "LegacyTreatNonObjectAsNull") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or
            equal(attribute.name, "LegacyUnenumerableNamedProperties"))
        {
            try validateLegacyTypeExtendedAttribute(resolved, attribute);
        } else if (equal(attribute.name, "Clamp")) {
            clamp = true;
            if (attribute.value != null or attribute.arguments.len != 0 or !is_integer) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "EnforceRange")) {
            enforce_range = true;
            if (attribute.value != null or attribute.arguments.len != 0 or !is_integer) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "AllowResizable")) {
            if (attribute.value != null or attribute.arguments.len != 0 or !is_buffer_source) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "AllowShared")) {
            if (attribute.value != null or attribute.arguments.len != 0 or !is_buffer_view) return error.InvalidTypeExtendedAttribute;
        }
    }
    for (extra) |attribute| {
        if (!allowed_type_attribute(attribute)) return error.InvalidTypeExtendedAttribute;
        if (equal(attribute.name, "CrossOriginIsolated") or equal(attribute.name, "SecureContext")) {
            return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "LegacyNullToEmptyString") or
            equal(attribute.name, "LegacyTreatNonObjectAsNull") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or
            equal(attribute.name, "LegacyUnenumerableNamedProperties"))
        {
            try validateLegacyTypeExtendedAttribute(resolved, attribute);
        } else if (equal(attribute.name, "Clamp")) {
            clamp = true;
            if (attribute.value != null or attribute.arguments.len != 0 or !is_integer) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "EnforceRange")) {
            enforce_range = true;
            if (attribute.value != null or attribute.arguments.len != 0 or !is_integer) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "AllowResizable")) {
            if (attribute.value != null or attribute.arguments.len != 0 or !is_buffer_source) return error.InvalidTypeExtendedAttribute;
        } else if (equal(attribute.name, "AllowShared")) {
            if (attribute.value != null or attribute.arguments.len != 0 or !is_buffer_view) return error.InvalidTypeExtendedAttribute;
        }
    }
    if (clamp and enforce_range) return error.InvalidTypeExtendedAttribute;
    for (ty.generic_args) |argument| try validateTypeExtendedAttributes(doc, argument);
    for (ty.union_types) |member| try validateTypeExtendedAttributes(doc, member);
}

fn validateTypeExtendedAttributes(doc: ast.Document, ty: ast.Type) Error!void {
    try validateTypeExtendedAttributesWithExtra(doc, ty, &.{});
}

fn extendedAttribute(attrs: []const ast.ExtendedAttribute, name: []const u8) ?ast.ExtendedAttribute {
    for (attrs) |attribute| if (equal(attribute.name, name)) return attribute;
    return null;
}

fn isSingletonExtendedAttribute(name: []const u8) bool {
    // Constructor is deliberately absent: repeated [Constructor(...)]
    // attributes form a constructor overload set.
    const names = [_][]const u8{
        "Exposed",                    "Global",                  "SecureContext",                     "CrossOriginIsolated",
        "AllowShared",                "AllowResizable",          "Clamp",                             "EnforceRange",
        "Default",                    "NewObject",               "PutForwards",                       "Replaceable",
        "SameObject",                 "Unscopable",              "LegacyLenientSetter",               "LegacyLenientThis",
        "LegacyNamespace",            "LegacyNoInterfaceObject", "LegacyNullToEmptyString",           "LegacyOverrideBuiltIns",
        "LegacyTreatNonObjectAsNull", "TreatNonCallableAsNull",  "LegacyUnenumerableNamedProperties", "LenientFloat",
        "LegacyUnforgeable",          "LegacyWindowAlias",       "Reflect",                           "TreatNullAs",
        "CEReactions",                "Serializable",
    };
    for (names) |candidate| if (equal(candidate, name)) return true;
    return false;
}

fn validateExtendedAttributeMultiplicity(attrs: []const ast.ExtendedAttribute) Error!void {
    for (attrs, 0..) |attribute, i| {
        if (!knownExtendedAttribute(attribute.name)) return error.InvalidExtendedAttribute;
        if (!isSingletonExtendedAttribute(attribute.name)) continue;
        for (attrs[0..i]) |previous| if (equal(previous.name, attribute.name)) return error.InvalidExtendedAttribute;
    }
}

fn validateExposureValue(attribute: ast.ExtendedAttribute, allow_wildcard: bool) Error!void {
    const invalid: Error = if (allow_wildcard) error.InvalidExposedAttribute else error.InvalidGlobalAttribute;
    if (attribute.value) |value| {
        if (equal(value, "*")) {
            if (!allow_wildcard or attribute.arguments.len != 0) return invalid;
        } else {
            try validateIdentifier(value, false);
            if (attribute.arguments.len != 0) return invalid;
        }
        return;
    }
    if (attribute.arguments.len == 0) return invalid;
    for (attribute.arguments, 0..) |argument, i| {
        try validateIdentifier(argument, false);
        for (attribute.arguments[0..i]) |previous| if (equal(previous, argument)) return invalid;
    }
}

fn validateExposureAttributes(attrs: []const ast.ExtendedAttribute, allow_exposed: bool, allow_global: bool) Error!void {
    try validateExtendedAttributeMultiplicity(attrs);
    if (extendedAttribute(attrs, "Exposed")) |attribute| {
        if (!allow_exposed) return error.InvalidExposedAttribute;
        try validateExposureValue(attribute, true);
    }
    if (extendedAttribute(attrs, "Global")) |attribute| {
        if (!allow_global) return error.InvalidGlobalAttribute;
        try validateExposureValue(attribute, false);
    }
    try validateNoArgumentExtendedAttributes(attrs);
}

fn validateConditionalAttributeTarget(attrs: []const ast.ExtendedAttribute, allowed: bool) Error!void {
    const cross_origin_isolated = extendedAttribute(attrs, "CrossOriginIsolated") != null;
    const secure_context = extendedAttribute(attrs, "SecureContext") != null;
    if (cross_origin_isolated and secure_context) return error.InvalidExtendedAttribute;
    if (!allowed and (cross_origin_isolated or secure_context)) return error.InvalidExtendedAttribute;
}

fn validateConditionalMemberConflicts(owner: []const ast.ExtendedAttribute, members: []const ast.Member) Error!void {
    const owner_cross = extendedAttribute(owner, "CrossOriginIsolated") != null;
    const owner_secure = extendedAttribute(owner, "SecureContext") != null;
    for (members) |member| {
        const attrs = switch (member) {
            .attribute => |item| item.extended_attributes,
            .operation => |item| item.extended_attributes,
            .constant => |item| item.extended_attributes,
            .constructor => |item| item.extended_attributes,
            .iterable => |item| item.extended_attributes,
            .maplike => |item| item.extended_attributes,
            .setlike => |item| item.extended_attributes,
        };
        const member_cross = extendedAttribute(attrs, "CrossOriginIsolated") != null;
        const member_secure = extendedAttribute(attrs, "SecureContext") != null;
        if ((owner_cross and (member_cross or member_secure)) or
            (owner_secure and member_secure)) return error.InvalidExtendedAttribute;
    }
}

fn extendedAttributeSame(left: ?ast.ExtendedAttribute, right: ?ast.ExtendedAttribute) bool {
    if (left == null or right == null) return left == null and right == null;
    const a = left.?;
    const b = right.?;
    if (a.value == null or b.value == null) {
        if (a.value != null or b.value != null) return false;
    } else if (!equal(a.value.?, b.value.?)) return false;
    if (a.arguments.len != b.arguments.len) return false;
    for (a.arguments, b.arguments) |left_argument, right_argument| {
        if (!equal(left_argument, right_argument)) return false;
    }
    return true;
}

fn validateOverloadExtendedAttributes(left: []const ast.ExtendedAttribute, right: []const ast.ExtendedAttribute) Error!void {
    if (!extendedAttributeSame(extendedAttribute(left, "Exposed"), extendedAttribute(right, "Exposed")))
        return error.InvalidExposedAttribute;
    if (!extendedAttributeSame(extendedAttribute(left, "SecureContext"), extendedAttribute(right, "SecureContext")) or
        !extendedAttributeSame(extendedAttribute(left, "CrossOriginIsolated"), extendedAttribute(right, "CrossOriginIsolated")))
        return error.InvalidExtendedAttribute;
}

fn exposureContains(attribute: ast.ExtendedAttribute, name: []const u8) bool {
    if (attribute.value) |value| return equal(value, "*") or equal(value, name);
    for (attribute.arguments) |argument| if (equal(argument, name)) return true;
    return false;
}

/// Whether everything exposed to `name` is also exposed by `attribute`. A name
/// such as `Worker` covers each global interface that declares it in [Global],
/// so it includes the narrower `ServiceWorker`.
fn exposureCovers(doc: ast.Document, attribute: ast.ExtendedAttribute, name: []const u8) bool {
    if (exposureContains(attribute, name)) return true;
    var matched = false;
    for (doc.interfaces) |iface| {
        const global = extendedAttribute(iface.extended_attributes, "Global") orelse continue;
        if (!exposureContains(global, name)) continue;
        matched = true;
        const covered = if (global.value) |value| exposureContains(attribute, value) else for (global.arguments) |argument| {
            if (exposureContains(attribute, argument)) break true;
        } else false;
        if (!covered) return false;
    }
    return matched;
}

fn exposureIsSubset(doc: ast.Document, child: ast.ExtendedAttribute, parent: ast.ExtendedAttribute) bool {
    if (parent.value) |parent_value| if (equal(parent_value, "*")) return true;
    if (child.value) |child_value| {
        return !equal(child_value, "*") and exposureCovers(doc, parent, child_value);
    }
    for (child.arguments) |argument| if (!exposureCovers(doc, parent, argument)) return false;
    return child.arguments.len != 0;
}

fn primaryInterfaceAttributes(doc: ast.Document, name: []const u8) []const ast.ExtendedAttribute {
    for (doc.interfaces) |candidate| {
        if (equal(candidate.name, name) and !candidate.partial) return candidate.extended_attributes;
    }
    return &.{};
}

fn validatePartialInterfaceExposure(doc: ast.Document, iface: ast.Interface) Error!void {
    if (!iface.partial) return;
    const partial_exposure = extendedAttribute(iface.extended_attributes, "Exposed") orelse return;
    // This compiler keeps the existing engine-neutral convention that an
    // omitted primary [Exposed] is an unconstrained host contract. In that
    // convention there is no finite set against which a partial can be
    // compared, so leave the check to the later member/host validation.
    const primary_exposure = extendedAttribute(primaryInterfaceAttributes(doc, iface.name), "Exposed") orelse return;
    // WHATWG Web IDL @99ebca57cfef5f0e751c4171e46bff011b52278d, #L9178-L9183:
    // a partial interface's own exposure set must be a subset of its original
    // interface's exposure set.
    if (!exposureIsSubset(doc, partial_exposure, primary_exposure)) return error.InvalidExposedAttribute;
}

fn validateMemberExposureSubset(doc: ast.Document, owner: []const ast.ExtendedAttribute, members: []const ast.Member, skip_mixin: bool) Error!void {
    if (skip_mixin) return;
    const owner_exposure = extendedAttribute(owner, "Exposed");
    for (members) |member| {
        const attributes = switch (member) {
            .attribute => |item| item.extended_attributes,
            .operation => |item| item.extended_attributes,
            .constant => |item| item.extended_attributes,
            .constructor => |item| item.extended_attributes,
            .iterable => |item| item.extended_attributes,
            .maplike => |item| item.extended_attributes,
            .setlike => |item| item.extended_attributes,
        };
        const member_exposure = extendedAttribute(attributes, "Exposed") orelse continue;
        const parent = owner_exposure orelse return error.InvalidExposedAttribute;
        if (member_exposure.value) |value| {
            if (equal(value, "*")) {
                if (parent.value == null or !equal(parent.value.?, "*")) return error.InvalidExposedAttribute;
            } else if (!exposureCovers(doc, parent, value)) return error.InvalidExposedAttribute;
        } else {
            for (member_exposure.arguments) |argument| if (!exposureCovers(doc, parent, argument)) return error.InvalidExposedAttribute;
        }
    }
}

fn validateNoArgumentExtendedAttributes(attrs: []const ast.ExtendedAttribute) Error!void {
    for (attrs) |attribute| {
        if (equal(attribute.name, "CrossOriginIsolated") or equal(attribute.name, "SecureContext") or
            equal(attribute.name, "NewObject") or equal(attribute.name, "Default") or
            equal(attribute.name, "LegacyLenientSetter") or equal(attribute.name, "LegacyLenientThis") or
            equal(attribute.name, "Unscopable") or equal(attribute.name, "LegacyUnforgeable") or
            equal(attribute.name, "LegacyTreatNonObjectAsNull") or equal(attribute.name, "TreatNonCallableAsNull") or
            equal(attribute.name, "LenientFloat") or equal(attribute.name, "CEReactions"))
        {
            if (attribute.value != null or attribute.arguments.len != 0) return error.InvalidExtendedAttribute;
        }
    }
}

fn rejectNonTypeLegacyExtendedAttributes(attrs: []const ast.ExtendedAttribute) Error!void {
    for (attrs) |attribute| {
        if (equal(attribute.name, "LegacyNullToEmptyString") or
            equal(attribute.name, "LegacyTreatNonObjectAsNull") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or
            equal(attribute.name, "LegacyUnenumerableNamedProperties")) return error.InvalidExtendedAttribute;
    }
}

fn rejectNonArgumentExtendedAttributes(attrs: []const ast.ExtendedAttribute) Error!void {
    for (attrs) |attribute| {
        if (equal(attribute.name, "Exposed") or equal(attribute.name, "Global") or
            equal(attribute.name, "SecureContext") or equal(attribute.name, "CrossOriginIsolated") or
            equal(attribute.name, "NewObject") or equal(attribute.name, "Default") or
            equal(attribute.name, "PutForwards") or equal(attribute.name, "Replaceable") or
            equal(attribute.name, "SameObject") or equal(attribute.name, "LegacyLenientSetter") or
            equal(attribute.name, "LegacyLenientThis") or equal(attribute.name, "Unscopable") or
            equal(attribute.name, "LegacyUnforgeable") or equal(attribute.name, "LegacyTreatNonObjectAsNull") or
            equal(attribute.name, "TreatNonCallableAsNull") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or equal(attribute.name, "LegacyUnenumerableNamedProperties") or
            equal(attribute.name, "LenientFloat") or equal(attribute.name, "CEReactions"))
            return error.InvalidExtendedAttribute;
    }
}

fn rejectNonInterfaceLegacyExtendedAttributes(attrs: []const ast.ExtendedAttribute) Error!void {
    for (attrs) |attribute| {
        if (equal(attribute.name, "LegacyNullToEmptyString") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or
            equal(attribute.name, "LegacyUnenumerableNamedProperties") or
            equal(attribute.name, "LegacyFactoryFunction") or equal(attribute.name, "LegacyNamespace") or
            equal(attribute.name, "LegacyNoInterfaceObject") or equal(attribute.name, "LegacyWindowAlias") or
            equal(attribute.name, "Constructor") or equal(attribute.name, "Reflect") or
            equal(attribute.name, "TreatNullAs") or equal(attribute.name, "Serializable")) return error.InvalidExtendedAttribute;
    }
}

fn rejectCallbackOnlyExtendedAttributes(attrs: []const ast.ExtendedAttribute) Error!void {
    if (extendedAttribute(attrs, "TreatNonCallableAsNull") != null) return error.InvalidExtendedAttribute;
}

fn validateInterfaceDefinitionAttributes(iface: ast.Interface) Error!void {
    for (iface.extended_attributes) |attribute| {
        const allowed = equal(attribute.name, "Exposed") or equal(attribute.name, "Global") or
            equal(attribute.name, "SecureContext") or equal(attribute.name, "CrossOriginIsolated") or
            equal(attribute.name, "Serializable") or equal(attribute.name, "Transferable") or equal(attribute.name, "SameAgentCluster") or
            equal(attribute.name, "Constructor") or equal(attribute.name, "LegacyFactoryFunction") or
            equal(attribute.name, "LegacyNamespace") or equal(attribute.name, "LegacyNoInterfaceObject") or
            equal(attribute.name, "LegacyOverrideBuiltIns") or equal(attribute.name, "LegacyUnenumerableNamedProperties") or
            equal(attribute.name, "LegacyWindowAlias");
        if (!allowed) return error.InvalidExtendedAttribute;
        if (equal(attribute.name, "Serializable") and (attribute.value != null or attribute.arguments.len != 0))
            return error.InvalidExtendedAttribute;
        if ((iface.callback or iface.mixin) and (equal(attribute.name, "Constructor") or equal(attribute.name, "LegacyFactoryFunction") or
            equal(attribute.name, "LegacyNamespace") or equal(attribute.name, "LegacyNoInterfaceObject") or
            equal(attribute.name, "LegacyWindowAlias"))) return error.InvalidExtendedAttribute;
        if (iface.partial and (equal(attribute.name, "Constructor") or equal(attribute.name, "LegacyFactoryFunction") or
            equal(attribute.name, "LegacyNamespace") or equal(attribute.name, "LegacyNoInterfaceObject") or
            equal(attribute.name, "LegacyWindowAlias"))) return error.InvalidExtendedAttribute;
    }
}

fn isDOMExceptionName(name: []const u8) bool {
    const names = [_][]const u8{
        "IndexSizeError",             "HierarchyRequestError", "WrongDocumentError",       "InvalidCharacterError",
        "NoModificationAllowedError", "NotFoundError",         "NotSupportedError",        "InUseAttributeError",
        "InvalidStateError",          "SyntaxError",           "InvalidModificationError", "NamespaceError",
        "InvalidAccessError",         "TypeMismatchError",     "SecurityError",            "NetworkError",
        "AbortError",                 "URLMismatchError",      "QuotaExceededError",       "TimeoutError",
        "InvalidNodeTypeError",       "DataCloneError",        "EncodingError",            "NotReadableError",
        "UnknownError",               "ConstraintError",       "DataError",                "TransactionInactiveError",
        "ReadOnlyError",              "VersionError",          "OperationError",           "NotAllowedError",
        "OptOutError",
    };
    for (names) |candidate| if (equal(candidate, name)) return true;
    return false;
}

/// Enforce the declaration-level part of the pinned DOMException-derived
/// interface contract. Constructor prose and serialization hooks belong to
/// runtime, but the name and first-argument shape are represented in the AST.
fn validateDOMExceptionDerivedInterface(iface: ast.Interface) Error!void {
    const parent = iface.inheritance orelse return;
    if (!equal(parent, "DOMException") or iface.partial or iface.mixin or iface.callback) return;
    if (!std.mem.endsWith(u8, iface.name, "Error") or
        (isDOMExceptionName(iface.name) and !equal(iface.name, "QuotaExceededError")))
        return error.InvalidDOMExceptionDerivedInterface;

    var constructor: ?ast.Constructor = null;
    for (iface.members) |member| switch (member) {
        .constructor => |item| {
            if (constructor == null) constructor = item;
        },
        else => {},
    };
    const item = constructor orelse return error.InvalidDOMExceptionDerivedInterface;
    // RTCError and OverconstrainedError take their own data before `message`.
    const message = for (item.arguments) |argument| {
        if (equal(argument.name, "message")) break argument;
    } else return error.InvalidDOMExceptionDerivedInterface;
    if (!message.optional or message.variadic or
        message.ty.nullable or message.ty.generic_args.len != 0 or message.ty.union_types.len != 0 or
        !equal(message.ty.name, "DOMString") or message.default_value == null or
        !equal(message.default_value.?, "\"\""))
    {
        return error.InvalidDOMExceptionDerivedInterface;
    }
}

const MemberAttributeKind = enum { attribute, operation, constant, constructor, iterable, collection };

fn validateMemberAttributeTargets(attrs: []const ast.ExtendedAttribute, kind: MemberAttributeKind) Error!void {
    for (attrs) |attribute| {
        const allowed = if ((kind != .collection) and (equal(attribute.name, "CrossOriginIsolated") or
            equal(attribute.name, "Exposed") or equal(attribute.name, "SecureContext"))) true else switch (kind) {
            .attribute => equal(attribute.name, "SameObject") or equal(attribute.name, "LegacyLenientSetter") or
                equal(attribute.name, "LegacyLenientThis") or equal(attribute.name, "PutForwards") or
                equal(attribute.name, "Replaceable") or equal(attribute.name, "Reflect") or equal(attribute.name, "TreatNullAs") or isReflectionAttribute(attribute.name) or
                equal(attribute.name, "LegacyUnforgeable") or equal(attribute.name, "LenientFloat") or
                equal(attribute.name, "Unscopable") or equal(attribute.name, "CEReactions") or
                // Type attributes written before an attribute apply to its type.
                equal(attribute.name, "Clamp") or equal(attribute.name, "EnforceRange") or
                equal(attribute.name, "LegacyNullToEmptyString") or equal(attribute.name, "AllowShared") or
                equal(attribute.name, "AllowResizable"),
            .operation => equal(attribute.name, "Default") or equal(attribute.name, "LegacyUnforgeable") or
                equal(attribute.name, "LegacyLenientThis") or equal(attribute.name, "LenientFloat") or
                equal(attribute.name, "NewObject") or equal(attribute.name, "Unscopable") or equal(attribute.name, "CEReactions") or
                equal(attribute.name, "WebGLHandlesContextLoss") or equal(attribute.name, "SameObject"),
            .constant, .iterable => false,
            .constructor => equal(attribute.name, "HTMLConstructor"),
            .collection => false,
        };
        if (!allowed) return error.InvalidExtendedAttribute;
    }
}

fn isFloatType(doc: ast.Document, ty: ast.Type) bool {
    const resolved = resolvedType(doc, ty, 0);
    return resolved.union_types.len == 0 and resolved.generic_args.len == 0 and
        (equal(resolved.name, "float") or equal(resolved.name, "unrestricted float") or
            equal(resolved.name, "double") or equal(resolved.name, "unrestricted double"));
}

fn isUnrestrictedFloatType(doc: ast.Document, ty: ast.Type) bool {
    const resolved = resolvedType(doc, ty, 0);
    return resolved.union_types.len == 0 and resolved.generic_args.len == 0 and
        (equal(resolved.name, "unrestricted float") or equal(resolved.name, "unrestricted double"));
}

fn hasUnrestrictedFloatArgument(doc: ast.Document, args: []const ast.Argument) bool {
    for (args) |argument| if (isUnrestrictedFloatType(doc, argument.ty)) return true;
    return false;
}

fn isResolvedTypeNamed(doc: ast.Document, ty: ast.Type, name: []const u8) bool {
    const resolved = resolvedType(doc, ty, 0);
    return !resolved.nullable and resolved.union_types.len == 0 and
        resolved.generic_args.len == 0 and equal(resolved.name, name);
}

fn hasNamedPropertyGetter(doc: ast.Document, members: []const ast.Member) bool {
    for (members) |member| switch (member) {
        .operation => |operation| if (operation.special) |special| {
            if (equal(special, "getter") and operation.arguments.len == 1 and
                isResolvedTypeNamed(doc, operation.arguments[0].ty, "DOMString")) return true;
        },
        else => {},
    };
    return false;
}

fn indexedPropertyGetterType(doc: ast.Document, members: []const ast.Member) ?ast.Type {
    for (members) |member| switch (member) {
        .operation => |operation| if (operation.special) |special| {
            if (equal(special, "getter") and operation.arguments.len == 1 and
                isResolvedTypeNamed(doc, operation.arguments[0].ty, "unsigned long")) return operation.result;
        },
        else => {},
    };
    return null;
}

fn interfaceHasIndexedPropertyGetter(doc: ast.Document, name: []const u8, depth: usize) Error!?ast.Type {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (interfaceIndex(doc, current) == null) return error.UnknownInheritance;
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, current)) continue;
            if (indexedPropertyGetterType(doc, fragment.members)) |result| return result;
        }
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin)) {
                if (indexedPropertyGetterType(doc, mixin.members)) |result| return result;
            };
        }
        current = interfaceInheritance(doc, current) orelse return null;
        steps += 1;
    }
}

fn interfaceDefinesNamedPropertyGetter(doc: ast.Document, name: []const u8) bool {
    for (doc.interfaces) |iface| if (equal(iface.name, name) and hasNamedPropertyGetter(doc, iface.members)) return true;
    return false;
}

fn interfaceHasNamedPropertyGetter(doc: ast.Document, name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        for (doc.interfaces) |fragment| if (equal(fragment.name, current) and hasNamedPropertyGetter(doc, fragment.members)) return true;
        if (interfaceIndex(doc, current) == null) return error.UnknownInheritance;
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin) and hasNamedPropertyGetter(doc, mixin.members)) return true;
        }
        current = interfaceInheritance(doc, current) orelse return false;
        steps += 1;
    }
}

fn memberHasLegacyUnforgeable(member: ast.Member) bool {
    return switch (member) {
        .attribute => |attribute| extendedAttribute(attribute.extended_attributes, "LegacyUnforgeable") != null,
        .operation => |operation| operation.special == null and !operation.static and
            extendedAttribute(operation.extended_attributes, "LegacyUnforgeable") != null,
        else => false,
    };
}

fn memberIsUnforgeableShadowCandidate(member: ast.Member, name: []const u8) bool {
    return switch (member) {
        .attribute => |attribute| equal(attribute.name, name),
        .operation => |operation| equal(operation.name, name) and operation.special == null and !operation.static,
        else => false,
    };
}

fn interfaceHasUnforgeableMember(doc: ast.Document, name: []const u8, member_name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (interfaceIndex(doc, current) == null) return error.UnknownInheritance;
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, current)) continue;
            for (fragment.members) |member| if (equal(member.name(), member_name) and memberHasLegacyUnforgeable(member)) return true;
        }
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin)) {
                for (mixin.members) |member| if (equal(member.name(), member_name) and memberHasLegacyUnforgeable(member)) return true;
            };
        }
        current = interfaceInheritance(doc, current) orelse return false;
        steps += 1;
    }
}

fn validateLegacyUnforgeableRules(doc: ast.Document, iface: ast.Interface) Error!void {
    for (iface.members, 0..) |member, i| {
        if (!memberHasLegacyUnforgeable(member)) continue;
        const name = member.name();
        for (iface.members[0..i]) |previous| {
            if (memberIsUnforgeableShadowCandidate(previous, name) and !memberHasLegacyUnforgeable(previous)) return error.InvalidExtendedAttribute;
        }
        for (iface.members[i + 1 ..]) |next| {
            if (memberIsUnforgeableShadowCandidate(next, name) and !memberHasLegacyUnforgeable(next)) return error.InvalidExtendedAttribute;
        }
    }

    const parent = iface.inheritance orelse return;
    for (iface.members) |member| {
        if (memberIsUnforgeableShadowCandidate(member, member.name()) and
            try interfaceHasUnforgeableMember(doc, parent, member.name(), 0)) return error.InvalidExtendedAttribute;
    }
}

fn interfaceHasExtendedAttribute(doc: ast.Document, name: []const u8, attribute_name: []const u8) bool {
    for (doc.interfaces) |iface| {
        if (!equal(iface.name, name)) continue;
        if (extendedAttribute(iface.extended_attributes, attribute_name) != null) return true;
    }
    return false;
}

fn hasInterfaceAncestorExtendedAttribute(doc: ast.Document, start: usize, attribute_name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = start;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        const parent = interfaceInheritance(doc, doc.interfaces[current].name) orelse return false;
        const parent_index = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        if (interfaceHasExtendedAttribute(doc, parent, attribute_name)) return true;
        current = parent_index;
        steps += 1;
    }
}

fn validateInterfaceLegacyExtendedAttributes(doc: ast.Document, iface: ast.Interface) Error!void {
    if (extendedAttribute(iface.extended_attributes, "LegacyTreatNonObjectAsNull") != null or
        extendedAttribute(iface.extended_attributes, "LegacyNullToEmptyString") != null)
        return error.InvalidExtendedAttribute;

    if (extendedAttribute(iface.extended_attributes, "LegacyOverrideBuiltIns")) |override_built_ins| {
        if (iface.mixin or override_built_ins.value != null or override_built_ins.arguments.len != 0 or
            extendedAttribute(iface.extended_attributes, "Global") != null or
            !(try interfaceHasNamedPropertyGetter(doc, iface.name, 0)) or
            (iface.partial and !hasNamedPropertyGetter(doc, iface.members))) return error.InvalidExtendedAttribute;
    }

    if (extendedAttribute(iface.extended_attributes, "LegacyUnenumerableNamedProperties")) |unenumerable| {
        if (iface.mixin or iface.partial or unenumerable.value != null or unenumerable.arguments.len != 0 or
            !interfaceDefinesNamedPropertyGetter(doc, iface.name)) return error.InvalidExtendedAttribute;
        const interface_index = interfaceIndex(doc, iface.name) orelse return error.UnknownInheritance;
        if (try hasInterfaceAncestorExtendedAttribute(doc, interface_index, "LegacyUnenumerableNamedProperties", 0))
            return error.InvalidExtendedAttribute;
    }
}

fn namespaceDeclared(doc: ast.Document, name: []const u8) bool {
    if (doc.symbol_index) |index| return index.namespaces.get(name) != null;
    for (doc.namespaces) |item| if (equal(item.name, name)) return true;
    return false;
}

fn legacyAliasCount(attribute: ast.ExtendedAttribute) usize {
    return if (attribute.value != null) 1 else attribute.arguments.len;
}

fn legacyAliasAt(attribute: ast.ExtendedAttribute, index: usize) []const u8 {
    return if (attribute.value) |value| value else attribute.arguments[index];
}

fn validateLegacyInterfaceAttributes(doc: ast.Document, iface: ast.Interface) Error!void {
    const legacy_namespace = extendedAttribute(iface.extended_attributes, "LegacyNamespace");
    const no_interface_object = extendedAttribute(iface.extended_attributes, "LegacyNoInterfaceObject");
    var namespace_count: usize = 0;
    var no_interface_object_count: usize = 0;

    for (iface.extended_attributes) |attribute| {
        if (equal(attribute.name, "LegacyFactoryFunction")) {
            if (iface.partial or iface.mixin or iface.callback or attribute.value == null or attribute.arguments.len == 0)
                return error.InvalidExtendedAttribute;
            try validateIdentifier(attribute.value.?, false);
            if (extendedAttribute(iface.extended_attributes, "Global") != null)
                return error.InvalidExtendedAttribute;
        }
        if (equal(attribute.name, "Constructor") and attribute.value != null) return error.InvalidExtendedAttribute;
        if (equal(attribute.name, "LegacyNamespace")) namespace_count += 1;
        if (equal(attribute.name, "LegacyNoInterfaceObject")) no_interface_object_count += 1;
    }
    if (namespace_count > 1 or no_interface_object_count > 1) return error.InvalidExtendedAttribute;

    if (legacy_namespace != null) {
        const attribute = legacy_namespace.?;
        if (iface.partial or iface.mixin or iface.callback or attribute.value == null or attribute.arguments.len != 0 or
            !namespaceDeclared(doc, attribute.value.?)) return error.InvalidExtendedAttribute;
        try validateIdentifier(attribute.value.?, false);
        if (no_interface_object != null) return error.InvalidExtendedAttribute;
    }

    if (no_interface_object != null) {
        const attribute = no_interface_object.?;
        if (iface.partial or iface.mixin or iface.callback or attribute.value != null or attribute.arguments.len != 0)
            return error.InvalidExtendedAttribute;
        for (iface.members) |member| switch (member) {
            .constructor => return error.InvalidExtendedAttribute,
            .operation => |operation| if (operation.static) return error.InvalidExtendedAttribute,
            else => {},
        };
    }

    var window_alias_count: usize = 0;
    for (iface.extended_attributes) |attribute| if (equal(attribute.name, "LegacyWindowAlias")) {
        window_alias_count += 1;
        if (iface.partial or iface.mixin or iface.callback or
            (attribute.value == null and attribute.arguments.len == 0) or
            (attribute.value != null and attribute.arguments.len != 0) or
            extendedAttribute(iface.extended_attributes, "LegacyNoInterfaceObject") != null or
            extendedAttribute(iface.extended_attributes, "LegacyNamespace") != null)
            return error.InvalidExtendedAttribute;
        const exposure = extendedAttribute(iface.extended_attributes, "Exposed") orelse return error.InvalidExtendedAttribute;
        if (!exposureContains(exposure, "Window")) return error.InvalidExtendedAttribute;
        for (0..legacyAliasCount(attribute)) |i| {
            const identifier = legacyAliasAt(attribute, i);
            try validateIdentifier(identifier, false);
            for (0..i) |j| if (equal(identifier, legacyAliasAt(attribute, j))) return error.InvalidExtendedAttribute;
        }
    };
    if (window_alias_count > 1) return error.InvalidExtendedAttribute;
}

fn interfaceNameHasInterfaceObject(doc: ast.Document, name: []const u8) bool {
    var found = false;
    for (doc.interfaces) |iface| {
        if (!equal(iface.name, name) or iface.callback or iface.mixin) continue;
        found = true;
        if (extendedAttribute(iface.extended_attributes, "LegacyNoInterfaceObject") != null) return false;
    }
    return found;
}

fn validateLegacyInterfaceIdentifierCollisions(doc: ast.Document) Error!void {
    for (doc.interfaces, 0..) |iface, i| {
        const alias = extendedAttribute(iface.extended_attributes, "LegacyWindowAlias");
        for (iface.extended_attributes) |factory_attribute| if (equal(factory_attribute.name, "LegacyFactoryFunction")) {
            const identifier = factory_attribute.value.?;
            for (doc.interfaces) |other| {
                if (interfaceNameHasInterfaceObject(doc, identifier)) return error.InvalidExtendedAttribute;
                if (extendedAttribute(other.extended_attributes, "LegacyWindowAlias")) |other_alias| {
                    for (0..legacyAliasCount(other_alias)) |j| if (equal(identifier, legacyAliasAt(other_alias, j))) return error.InvalidExtendedAttribute;
                }
            }
            for (doc.interfaces[0..i]) |previous| for (previous.extended_attributes) |previous_factory| {
                if (equal(previous_factory.name, "LegacyFactoryFunction") and equal(identifier, previous_factory.value.?))
                    return error.InvalidExtendedAttribute;
            };
        };
        if (alias) |alias_attribute| {
            for (0..legacyAliasCount(alias_attribute)) |j| {
                const identifier = legacyAliasAt(alias_attribute, j);
                for (doc.interfaces) |other| {
                    if (interfaceNameHasInterfaceObject(doc, identifier)) return error.InvalidExtendedAttribute;
                    if (extendedAttribute(other.extended_attributes, "LegacyFactoryFunction")) |other_factory| {
                        if (equal(identifier, other_factory.value.?)) return error.InvalidExtendedAttribute;
                    }
                    if (extendedAttribute(other.extended_attributes, "LegacyWindowAlias")) |other_alias| {
                        for (0..legacyAliasCount(other_alias)) |k| {
                            if (other.name.ptr == iface.name.ptr and j == k) continue;
                            if (equal(identifier, legacyAliasAt(other_alias, k))) return error.InvalidExtendedAttribute;
                        }
                    }
                }
            }
        }
    }
}

fn declaredInterface(doc: ast.Document, name: []const u8) bool {
    for (doc.interfaces) |item| if (equal(item.name, name) and !item.mixin and !item.callback) return true;
    return false;
}

fn interfaceHasWritableAttribute(doc: ast.Document, name: []const u8, member_name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (interfaceIndex(doc, current) == null) return error.UnknownType;
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, current)) continue;
            for (fragment.members) |member| switch (member) {
                .attribute => |attribute| if (equal(attribute.name, member_name) and !attribute.readonly) return true,
                else => {},
            };
        }
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin)) {
                for (mixin.members) |member| switch (member) {
                    .attribute => |attribute| if (equal(attribute.name, member_name) and !attribute.readonly) return true,
                    else => {},
                };
            };
        }
        current = interfaceInheritance(doc, current) orelse return false;
        steps += 1;
    }
}

fn isInterfaceObjectType(doc: ast.Document, ty: ast.Type) bool {
    const resolved = resolvedType(doc, ty, 0);
    return resolved.union_types.len == 0 and resolved.generic_args.len == 0 and
        !resolved.nullable and (declaredInterface(doc, resolved.name) or interfaceObjectBuiltin(resolved.name));
}

/// Types whose attribute values have an identity that `[SameObject]` can keep,
/// as specifications apply it: platform objects, buffers, arrays and unions of
/// them, looking through typedefs and nullability.
fn holdsSameObject(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > ast.max_type_depth) return false;
    const resolved = resolvedType(doc, ty, 0);
    if (resolved.union_types.len != 0) {
        for (resolved.union_types) |member| if (!holdsSameObject(doc, member, depth + 1)) return false;
        return true;
    }
    if (equal(resolved.name, "FrozenArray") or equal(resolved.name, "ObservableArray")) return true;
    return equal(resolved.name, "object") or equal(resolved.name, "any") or declaredInterface(doc, resolved.name) or interfaceObjectBuiltin(resolved.name);
}

/// `Location?` forwards and returns new objects just as `Location` does.
fn isNullableInterfaceObjectType(doc: ast.Document, ty: ast.Type) bool {
    var resolved = resolvedType(doc, ty, 0);
    resolved.nullable = false;
    return isInterfaceObjectType(doc, resolved);
}

fn isPromiseType(doc: ast.Document, ty: ast.Type) bool {
    const resolved = resolvedType(doc, ty, 0);
    return equal(resolved.name, "Promise") and resolved.generic_args.len == 1;
}

fn interfaceAttribute(doc: ast.Document, name: []const u8, member_name: []const u8, depth: usize) Error!?ast.Attribute {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (interfaceIndex(doc, current) == null) return error.UnknownType;
        // Partial interface declarations contribute members to the same
        // exposed interface. Search every fragment before walking upward.
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, current)) continue;
            for (fragment.members) |member| switch (member) {
                .attribute => |attribute| if (equal(attribute.name, member_name)) return attribute,
                else => {},
            };
        }
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin)) {
                for (mixin.members) |member| switch (member) {
                    .attribute => |attribute| if (equal(attribute.name, member_name)) return attribute,
                    else => {},
                };
            };
        }
        current = interfaceInheritance(doc, current) orelse return null;
        steps += 1;
    }
}

fn forwardedAttributeChainValid(doc: ast.Document, name: []const u8, member_name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current_name = name;
    var current_member = member_name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len + doc.typedefs.len + ast.max_type_depth) return false;
        const source = try interfaceAttribute(doc, current_name, current_member, 0) orelse return false;
        const forward = extendedAttribute(source.extended_attributes, "PutForwards") orelse return !source.readonly;
        const target_type = resolvedType(doc, source.ty, 0);
        if (!isNullableInterfaceObjectType(doc, source.ty) or forward.value == null) return false;
        current_name = target_type.name;
        current_member = forward.value.?;
        const target_attribute = try interfaceAttribute(doc, current_name, current_member, 0) orelse return false;
        if (extendedAttribute(target_attribute.extended_attributes, "PutForwards") == null) return !target_attribute.readonly;
        steps += 1;
    }
}

fn validateOperationExtendedAttributes(doc: ast.Document, operation: ast.Operation) Error!void {
    if (extendedAttribute(operation.extended_attributes, "CEReactions")) |ce_reactions| {
        if (ce_reactions.value != null or ce_reactions.arguments.len != 0 or operation.static or
            (operation.special != null and
                (equal(operation.special.?, "getter") or equal(operation.special.?, "legacycaller"))))
            return error.InvalidExtendedAttribute;
    }
    if (equal(operation.name, "toJSON") and
        (operation.static or operation.special != null or operation.arguments.len != 0 or !isJsonType(doc, operation.result, 0)))
        return error.InvalidOperation;
    if (extendedAttribute(operation.extended_attributes, "NewObject")) |new_object| {
        if (new_object.value != null or new_object.arguments.len != 0 or operation.special != null) return error.InvalidExtendedAttribute;
        const resolved = resolvedType(doc, operation.result, 0);
        if (!isNullableInterfaceObjectType(doc, operation.result) and !equal(resolved.name, "Promise")) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(operation.extended_attributes, "SameObject") != null and
        !isNullableInterfaceObjectType(doc, operation.result)) return error.InvalidExtendedAttribute;
    if (extendedAttribute(operation.extended_attributes, "Default")) |default_attribute| {
        if (default_attribute.value != null or default_attribute.arguments.len != 0 or operation.static or
            operation.special != null or !equal(operation.name, "toJSON") or operation.arguments.len != 0 or
            (!equal(resolvedType(doc, operation.result, 0).name, "object") and
                dictionaryIndex(doc, resolvedType(doc, operation.result, 0).name) == null)) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(operation.extended_attributes, "LegacyUnforgeable")) |unforgeable| {
        if (operation.static or operation.special != null or unforgeable.value != null or unforgeable.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(operation.extended_attributes, "Unscopable")) |unscopable| {
        if (operation.static or operation.special != null or unscopable.value != null or unscopable.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(operation.extended_attributes, "LegacyLenientThis")) |lenient_this| {
        if (operation.static or operation.special != null or lenient_this.value != null or lenient_this.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(operation.extended_attributes, "LenientFloat") != null and
        (!isResolvedTypeNamed(doc, operation.result, "undefined") or !hasUnrestrictedFloatArgument(doc, operation.arguments)))
        return error.InvalidExtendedAttribute;
}

fn validateAttributeExtendedAttributes(doc: ast.Document, attribute: ast.Attribute, namespace: bool) Error!void {
    const resolved = resolvedType(doc, attribute.ty, 0);
    if (extendedAttribute(attribute.extended_attributes, "CEReactions")) |ce_reactions| {
        if (ce_reactions.value != null or ce_reactions.arguments.len != 0 or attribute.readonly or attribute.static or namespace)
            return error.InvalidExtendedAttribute;
    }
    if (isPromiseType(doc, attribute.ty)) {
        if (!attribute.readonly or
            extendedAttribute(attribute.extended_attributes, "LegacyLenientSetter") != null or
            extendedAttribute(attribute.extended_attributes, "PutForwards") != null or
            extendedAttribute(attribute.extended_attributes, "Replaceable") != null or
            extendedAttribute(attribute.extended_attributes, "SameObject") != null)
            return error.InvalidExtendedAttribute;
    }
    if (attribute.static and equal(attribute.name, "prototype")) return error.InvalidIdentifier;
    if (extendedAttribute(attribute.extended_attributes, "PutForwards")) |put_forwards| {
        if (!attribute.readonly or attribute.static or namespace or put_forwards.value == null or put_forwards.arguments.len != 0 or
            !isNullableInterfaceObjectType(doc, attribute.ty) or
            !(try forwardedAttributeChainValid(doc, resolved.name, put_forwards.value.?, 0))) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "Replaceable")) |replaceable| {
        if (!attribute.readonly or attribute.static or namespace or replaceable.value != null or replaceable.arguments.len != 0 or
            extendedAttribute(attribute.extended_attributes, "PutForwards") != null) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "SameObject")) |same_object| {
        if (!attribute.readonly or same_object.value != null or same_object.arguments.len != 0 or
            !holdsSameObject(doc, attribute.ty, 0)) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "LegacyLenientSetter")) |lenient_setter| {
        if (!attribute.readonly or attribute.static or namespace or lenient_setter.value != null or lenient_setter.arguments.len != 0 or
            extendedAttribute(attribute.extended_attributes, "PutForwards") != null or
            extendedAttribute(attribute.extended_attributes, "Replaceable") != null) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "LegacyLenientThis")) |lenient_this| {
        if (attribute.static or namespace or lenient_this.value != null or lenient_this.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "Unscopable")) |unscopable| {
        if (attribute.static or namespace or unscopable.value != null or unscopable.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "LegacyUnforgeable")) |unforgeable| {
        if (attribute.static or namespace or unforgeable.value != null or unforgeable.arguments.len != 0) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "LenientFloat") != null and
        (attribute.readonly or !isFloatType(doc, attribute.ty))) return error.InvalidExtendedAttribute;
    if (extendedAttribute(attribute.extended_attributes, "Reflect")) |reflect| {
        if (reflect.arguments.len != 0 or attribute.static or namespace) return error.InvalidExtendedAttribute;
    }
    if (extendedAttribute(attribute.extended_attributes, "TreatNullAs")) |treat_null_as| {
        if (treat_null_as.value == null or !equal(treat_null_as.value.?, "EmptyString") or
            treat_null_as.arguments.len != 0 or attribute.static or namespace or attribute.ty.nullable or
            (!equal(resolved.name, "DOMString") and !equal(resolved.name, "USVString") and !equal(resolved.name, "ByteString")))
            return error.InvalidExtendedAttribute;
    }
}

fn interfaceHasToJSON(doc: ast.Document, name: []const u8, depth: usize) bool {
    _ = depth;
    var current = name;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return false;
        if (interfaceIndex(doc, current) == null) return false;
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, current)) continue;
            for (fragment.members) |member| switch (member) {
                .operation => |operation| if (equal(operation.name, "toJSON")) return true,
                else => {},
            };
        }
        // Included interface mixins contribute to the effective interface.
        for (doc.includes) |include| {
            if (!equal(include.target, current)) continue;
            for (doc.interfaces) |mixin| {
                if (!mixin.mixin or !equal(mixin.name, include.mixin)) continue;
                for (mixin.members) |member| switch (member) {
                    .operation => |operation| if (equal(operation.name, "toJSON")) return true,
                    else => {},
                };
            }
        }
        current = interfaceInheritance(doc, current) orelse return false;
        steps += 1;
    }
}

fn isJsonType(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + doc.dictionaries.len + doc.interfaces.len + ast.max_type_depth) return false;
    const resolved = resolvedType(doc, ty, 0);
    if (resolved.nullable) {
        var nonnull = resolved;
        nonnull.nullable = false;
        return isJsonType(doc, nonnull, depth + 1);
    }
    if (resolved.union_types.len != 0) {
        for (resolved.union_types) |member| if (!isJsonType(doc, member, depth + 1)) return false;
        return true;
    }
    if (equal(resolved.name, "sequence") or equal(resolved.name, "FrozenArray"))
        return resolved.generic_args.len == 1 and isJsonType(doc, resolved.generic_args[0], depth + 1);
    if (equal(resolved.name, "record")) return resolved.generic_args.len == 2 and isJsonType(doc, resolved.generic_args[1], depth + 1);
    if (equal(resolved.name, "object") or isIntegerType(resolved.name) or equal(resolved.name, "float") or
        equal(resolved.name, "unrestricted float") or equal(resolved.name, "double") or
        equal(resolved.name, "unrestricted double") or equal(resolved.name, "boolean") or
        equal(resolved.name, "DOMString") or equal(resolved.name, "USVString") or equal(resolved.name, "ByteString")) return true;
    for (doc.enumerations) |enumeration| if (equal(enumeration.name, resolved.name)) return true;
    if (dictionaryIndex(doc, resolved.name)) |index| {
        for (doc.dictionaries[index].members) |member| if (!isJsonType(doc, member.ty, depth + 1)) return false;
        if (doc.dictionaries[index].inheritance) |parent| return isJsonType(doc, .{ .name = parent }, depth + 1);
        return true;
    }
    if (declaredInterface(doc, resolved.name)) return interfaceHasToJSON(doc, resolved.name, 0);
    return false;
}

fn baseTypesDistinguishable(doc: ast.Document, left: ast.Type, right: ast.Type) bool {
    const a = distinguishCategory(doc, left);
    const b = distinguishCategory(doc, right);
    if (a == .unknown or b == .unknown) return false;
    // This is the WHATWG distinguishability table, expressed as a symmetric
    // matrix.  Keeping the table here is important: a pairwise "different
    // category means true" rule incorrectly accepts object/sequence,
    // object/callback-interface and interface/async-sequence overloads.
    if (a == .interface_like and b == .interface_like) return !equal(left.name, right.name);
    if ((a == .callback_function and b == .dictionary_like) or
        (a == .dictionary_like and b == .callback_function))
    {
        const callback_name = if (a == .callback_function) left.name else right.name;
        return !callbackTreatsNonObjectAsNull(doc, callback_name);
    }

    const same = a == b;
    if (same) return false;

    // Blank cells in the table.  These are the object-like pairs which are
    // most often missed by a category-only implementation.
    if ((a == .object and (b == .callback_function or b == .dictionary_like or
        b == .async_sequence or b == .sequence_like)) or
        (b == .object and (a == .callback_function or a == .dictionary_like or
            a == .async_sequence or a == .sequence_like))) return false;
    if ((a == .interface_like and b == .async_sequence) or
        (b == .interface_like and a == .async_sequence)) return false;
    if ((a == .async_sequence and (b == .interface_like or b == .async_sequence or b == .sequence_like)) or
        (b == .async_sequence and (a == .interface_like or a == .async_sequence or a == .sequence_like))) return false;
    if (a == .sequence_like and (b == .async_sequence or b == .sequence_like)) return false;
    if (b == .sequence_like and (a == .async_sequence or a == .sequence_like)) return false;

    // All remaining non-blank cells are distinguishable.  In particular,
    // numeric/bigint and string/async-sequence are intentionally true here;
    // the former has an additional overload restriction checked below.
    return true;
}

fn typesDistinguishable(doc: ast.Document, left: ast.Type, right: ast.Type) bool {
    const resolved_left = resolvedType(doc, left, 0);
    const resolved_right = resolvedType(doc, right, 0);
    if (resolved_left.name.ptr != left.name.ptr or resolved_left.nullable != left.nullable or
        resolved_left.generic_args.len != left.generic_args.len or resolved_left.union_types.len != left.union_types.len or
        resolved_right.name.ptr != right.name.ptr or resolved_right.nullable != right.nullable or
        resolved_right.generic_args.len != right.generic_args.len or resolved_right.union_types.len != right.union_types.len)
        return typesDistinguishable(doc, resolved_left, resolved_right);

    const left_nullable = includesNullable(resolved_left);
    const right_nullable = includesNullable(resolved_right);
    if (left_nullable and (right_nullable or includesDictionaryType(doc, resolved_right))) return false;
    if (right_nullable and includesDictionaryType(doc, resolved_left)) return false;
    if (resolved_left.union_types.len != 0 and resolved_right.union_types.len != 0) {
        for (resolved_left.union_types) |a| for (resolved_right.union_types) |b| if (!typesDistinguishable(doc, a, b)) return false;
        return true;
    }
    if (resolved_left.union_types.len != 0) {
        for (resolved_left.union_types) |member| if (!typesDistinguishable(doc, member, resolved_right)) return false;
        return true;
    }
    if (resolved_right.union_types.len != 0) {
        for (resolved_right.union_types) |member| if (!typesDistinguishable(doc, resolved_left, member)) return false;
        return true;
    }
    return baseTypesDistinguishable(doc, resolved_left, resolved_right);
}

fn minimumArguments(args: []const ast.Argument) usize {
    // Optional arguments may precede a required argument in the grammar.  The
    // required suffix still determines the smallest callable arity; returning
    // the first optional index incorrectly makes such overloads look callable
    // with zero arguments and rejects otherwise distinguishable signatures.
    var minimum: usize = 0;
    for (args, 0..) |arg, i| {
        if (!arg.optional and !arg.variadic) minimum = i + 1;
    }
    return minimum;
}

fn maximumArguments(args: []const ast.Argument) ?usize {
    for (args) |arg| if (arg.variadic) return null;
    return args.len;
}

/// Returns true when two overloads have an arity at which their conversion
/// prefixes are indistinguishable. This catches duplicate signatures and the
/// common optional-argument ambiguity without pretending to implement an
/// engine-specific conversion probe.
fn operationReturnsPromise(doc: ast.Document, operation: ast.Operation) bool {
    return isPromiseType(doc, operation.result);
}

fn argumentTypeAt(args: []const ast.Argument, index: usize) ast.Type {
    if (index < args.len) return args[index].ty;
    return args[args.len - 1].ty;
}

fn argumentOptionalityAt(args: []const ast.Argument, index: usize) u8 {
    if (index >= args.len) return 2; // variadic tail
    if (args[index].variadic) return 2;
    return if (args[index].optional) 1 else 0;
}

fn numericBigIntPair(doc: ast.Document, left: ast.Type, right: ast.Type) bool {
    const a = distinguishCategory(doc, left);
    const b = distinguishCategory(doc, right);
    return (a == .numeric and b == .bigint) or (a == .bigint and b == .numeric);
}

fn argumentsDistinguishable(doc: ast.Document, left: []const ast.Argument, right: []const ast.Argument) bool {
    const min = @max(minimumArguments(left), minimumArguments(right));
    const amax = maximumArguments(left) orelse min + 64;
    const bmax = maximumArguments(right) orelse min + 64;
    const max = @min(amax, bmax);
    if (min > max) return true;
    var arity = min;
    while (arity <= max) : (arity += 1) {
        if (arity == 0) return false;
        var found = false;
        for (0..arity) |candidate| {
            if (!typesDistinguishable(doc, argumentTypeAt(left, candidate), argumentTypeAt(right, candidate))) continue;
            var prefix_matches = true;
            for (0..candidate) |prefix| {
                if (!typeEquivalentResolved(doc, argumentTypeAt(left, prefix), argumentTypeAt(right, prefix), 0) or
                    // URLPattern's constructors differ in whether an identical
                    // prefix argument is optional; only a variadic tail matters.
                    (argumentOptionalityAt(left, prefix) == 2) != (argumentOptionalityAt(right, prefix) == 2))
                {
                    prefix_matches = false;
                    break;
                }
            }
            if (!prefix_matches) continue;
            // WHATWG permits numeric/bigint to be distinguishable in the
            // table, but forbids that pair at the distinguishing index of an
            // effective overload set.
            if (numericBigIntPair(doc, argumentTypeAt(left, candidate), argumentTypeAt(right, candidate))) return false;
            found = true;
            break;
        }
        if (!found) return false;
    }
    return true;
}

fn distinguishable(doc: ast.Document, a: ast.Operation, b: ast.Operation) bool {
    // An effective overload set is homogeneous with respect to Promise
    // return types, even when its arguments are otherwise distinguishable.
    if (operationReturnsPromise(doc, a) != operationReturnsPromise(doc, b)) return false;
    return argumentsDistinguishable(doc, a.arguments, b.arguments);
}

/// Who supplies the arguments. Script may omit a dictionary that has no
/// required member; a callback function is always handed one by the platform.
const ArgumentCaller = enum { script, platform };

fn validateArguments(doc: ast.Document, args: []const ast.Argument, caller: ArgumentCaller) Error!void {
    for (args, 0..) |arg, i| {
        try validateType(doc, arg.ty);
        try validateTypeExtendedAttributesWithExtra(doc, arg.ty, arg.extended_attributes);
        try rejectNonArgumentExtendedAttributes(arg.extended_attributes);
        try validateObservableArrayUse(doc, arg.ty, false);
        if (typeContainsUndefinedResolved(doc, arg.ty, 0)) return error.InvalidUndefinedArgument;
        if (typeContainsNullableDictionary(doc, arg.ty)) return error.InvalidNullableDictionary;
        if (arg.variadic and i + 1 != args.len) return error.InvalidArgumentOrder;
        if (arg.variadic and arg.optional) return error.InvalidArgumentOrder;
        if (arg.default_value != null and (!arg.optional or arg.variadic)) return error.InvalidArgumentDefault;
        if (arg.default_value) |default_value| if (!defaultMatchesType(doc, arg.ty, default_value, 0)) return error.InvalidArgumentDefault;
        if (caller == .script and try includesDefaultableDictionary(doc, arg.ty, 0)) {
            var followed_only_by_optional = true;
            for (args[i + 1 ..]) |following| if (!following.optional and !following.variadic) {
                followed_only_by_optional = false;
                break;
            };
            if (followed_only_by_optional and (!arg.optional or arg.default_value == null)) return error.InvalidArgumentDefault;
        }
        for (args[0..i]) |previous| if (equal(arg.name, previous.name)) return error.DuplicateArgument;
    }
}

fn validateOperationOverloadPair(doc: ast.Document, operation: ast.Operation, previous: ast.Operation) Error!void {
    if (operation.static != previous.static) return;
    // Getter/setter/deleter/stringifier declarations use the unnamed member
    // slot. Different special-operation slots are intentionally independent,
    // just as they are in one declaration's member list.
    if (operation.special != null and previous.special != null and
        !equal(operation.special.?, previous.special.?)) return;
    if (!distinguishable(doc, operation, previous)) return error.InvalidOverload;
    try validateOverloadExtendedAttributes(operation.extended_attributes, previous.extended_attributes);
}

fn operationNameConflictAllowed(left: ast.Operation, right: ast.Operation) bool {
    // Static and instance operations live on different JavaScript objects and
    // may share an identifier.  Operations in the same dispatch surface must
    // still satisfy the normal overload distinguishability rule.
    return left.static != right.static;
}

fn validateMembers(doc: ast.Document, members: []const ast.Member, allow_observable_array_attribute: bool) Error!void {
    for (members, 0..) |member, i| {
        const attributes = switch (member) {
            .attribute => |item| item.extended_attributes,
            .operation => |item| item.extended_attributes,
            .constant => |item| item.extended_attributes,
            .constructor => |item| item.extended_attributes,
            .iterable => |item| item.extended_attributes,
            .maplike => |item| item.extended_attributes,
            .setlike => |item| item.extended_attributes,
        };
        const kind: MemberAttributeKind = switch (member) {
            .attribute => .attribute,
            .operation => .operation,
            .constant => .constant,
            .constructor => .constructor,
            .iterable => .iterable,
            .maplike, .setlike => .collection,
        };
        try validateMemberAttributeTargets(attributes, kind);
        try validateConditionalAttributeTarget(attributes, true);
        try rejectNonTypeLegacyExtendedAttributes(attributes);
        try validateExposureAttributes(attributes, true, false);
        switch (member) {
            .attribute => |attr| {
                try validateIdentifier(attr.name, false);
                try validateType(doc, attr.ty);
                try validateAttributeValueType(doc, attr.ty);
                try validateObservableArrayUse(doc, attr.ty, allow_observable_array_attribute and !attr.static);
                if (attr.readonly and (hasTypeExtendedAttribute(attr.ty, "Clamp") or hasTypeExtendedAttribute(attr.ty, "EnforceRange"))) return error.InvalidTypeExtendedAttribute;
                try validateAttributeExtendedAttributes(doc, attr, false);
                if (attr.inherit and (attr.readonly or attr.static)) return error.InvalidInheritedAttribute;
                if (attr.stringifier and !isResolvedTypeNamed(doc, attr.ty, "DOMString") and !isResolvedTypeNamed(doc, attr.ty, "USVString")) return error.InvalidStringifier;
            },
            .operation => |op| {
                try validateIdentifier(op.name, true);
                try validateType(doc, op.result);
                try validateObservableArrayUse(doc, op.result, false);
                try validateArguments(doc, op.arguments, .script);
                try validateSpecialOperation(doc, op);
                try validateOperationExtendedAttributes(doc, op);
                if (op.special) |special| if (equal(special, "stringifier") and
                    (op.static or op.arguments.len != 0 or (!equal(op.result.name, "DOMString") and !equal(op.result.name, "USVString")))) return error.InvalidStringifier;
            },
            .constant => |constant| {
                try validateConstantIdentifier(constant.name);
                try validateType(doc, constant.ty);
                try validateObservableArrayUse(doc, constant.ty, false);
                if (!constantMatchesType(doc, constant.ty, constant.value)) return error.InvalidConstantValue;
            },
            .constructor => |constructor| try validateArguments(doc, constructor.arguments, .script),
            .iterable => |item| {
                try validateType(doc, item.value);
                try validateObservableArrayUse(doc, item.value, false);
                if (item.key) |key| try validateType(doc, key);
                if (item.key) |key| try validateObservableArrayUse(doc, key, false);
                try validateArguments(doc, item.arguments, .script);
                if (item.async) {
                    // WHATWG permits any number of arguments here; the only
                    // declaration-level restriction is that every argument
                    // is optional so Symbol.asyncIterator() can initialize
                    // the iterator without arguments.
                    for (item.arguments) |argument| if (!argument.optional) return error.InvalidAsyncIterableArguments;
                } else if (item.arguments.len != 0) return error.InvalidIterableArguments;
            },
            .maplike => |item| {
                try validateType(doc, item.key);
                try validateType(doc, item.value);
                try validateObservableArrayUse(doc, item.key, false);
                try validateObservableArrayUse(doc, item.value, false);
            },
            .setlike => |item| {
                try validateType(doc, item.value);
                try validateObservableArrayUse(doc, item.value, false);
            },
        }
        for (members[0..i]) |previous| {
            if (!equal(member.name(), previous.name())) continue;
            switch (member) {
                .operation => |operation| switch (previous) {
                    .operation => |old| {
                        if (operationNameConflictAllowed(operation, old)) continue;
                        // Getter, setter and deleter declarations share the
                        // unnamed AST member slot, but occupy different
                        // special-operation slots in WebIDL.  They must not
                        // be compared as ordinary overloads (a named getter
                        // and deleter intentionally have the same key shape).
                        if (operation.special != null and old.special != null and
                            !equal(operation.special.?, old.special.?)) continue;
                        try validateOperationOverloadPair(doc, operation, old);
                    },
                    else => return error.DuplicateMember,
                },
                .constructor => |constructor| switch (previous) {
                    .constructor => |old| if (!argumentsDistinguishable(doc, constructor.arguments, old.arguments))
                        return error.InvalidOverload,
                    else => return error.DuplicateMember,
                },
                else => return error.DuplicateMember,
            }
        }
    }
}

fn validateSpecialOperation(doc: ast.Document, operation: ast.Operation) Error!void {
    const special = operation.special orelse return;
    if (operation.static) return error.InvalidSpecialOperation;
    if (equal(special, "stringifier")) {
        if (operation.arguments.len != 0 or
            (!isResolvedTypeNamed(doc, operation.result, "DOMString") and !isResolvedTypeNamed(doc, operation.result, "USVString")))
            return error.InvalidStringifier;
        return;
    }
    for (operation.arguments) |argument| if (argument.optional or argument.variadic) return error.InvalidSpecialOperation;
    if (equal(special, "getter")) {
        if (operation.arguments.len != 1 or isResolvedTypeNamed(doc, operation.result, "undefined")) return error.InvalidSpecialOperation;
        const index_type = operation.arguments[0].ty;
        if (!isResolvedTypeNamed(doc, index_type, "unsigned long") and
            !isResolvedTypeNamed(doc, index_type, "DOMString")) return error.InvalidSpecialOperation;
    } else if (equal(special, "setter")) {
        if (operation.arguments.len != 2) return error.InvalidSpecialOperation;
        const index_type = operation.arguments[0].ty;
        if (!isResolvedTypeNamed(doc, index_type, "unsigned long") and
            !isResolvedTypeNamed(doc, index_type, "DOMString")) return error.InvalidSpecialOperation;
        if (!isResolvedTypeNamed(doc, operation.result, "undefined")) return error.InvalidSpecialOperation;
    } else if (equal(special, "deleter")) {
        if (operation.arguments.len != 1 or !isResolvedTypeNamed(doc, operation.arguments[0].ty, "DOMString")) return error.InvalidSpecialOperation;
        if (!isResolvedTypeNamed(doc, operation.result, "undefined")) return error.InvalidSpecialOperation;
    } else if (equal(special, "legacycaller")) {
        // Legacy caller signatures use ordinary argument conversion but cannot
        // contain optional or variadic parameters.  There is one legacy caller
        // dispatch slot per interface; uniqueness is checked below.
        return;
    } else {
        return error.InvalidSpecialOperation;
    }
}

fn validateSpecialOperationSet(doc: ast.Document, name: []const u8) Error!void {
    var getter_indexed = false;
    var getter_named = false;
    var setter_indexed = false;
    var setter_named = false;
    var named_deleter = false;
    var legacy_caller = false;
    for (doc.interfaces) |fragment| {
        if (!equal(fragment.name, name)) continue;
        for (fragment.members) |member| {
            const operation = switch (member) {
                .operation => |item| item,
                else => continue,
            };
            const special = operation.special orelse continue;
            if (equal(special, "stringifier")) continue;
            if (equal(special, "legacycaller")) {
                if (legacy_caller) return error.DuplicateSpecialOperation;
                legacy_caller = true;
                continue;
            }
            const indexed = isResolvedTypeNamed(doc, operation.arguments[0].ty, "unsigned long");
            if (equal(special, "getter")) {
                if (indexed) {
                    if (getter_indexed) return error.DuplicateSpecialOperation;
                    getter_indexed = true;
                } else {
                    if (getter_named) return error.DuplicateSpecialOperation;
                    getter_named = true;
                }
            } else if (equal(special, "setter")) {
                if (indexed) {
                    if (setter_indexed) return error.DuplicateSpecialOperation;
                    setter_indexed = true;
                } else {
                    if (setter_named) return error.DuplicateSpecialOperation;
                    setter_named = true;
                }
            } else if (equal(special, "deleter")) {
                if (named_deleter) return error.DuplicateSpecialOperation;
                named_deleter = true;
            }
        }
    }
    // The getter may come from an ancestor or an included mixin.
    if (setter_indexed and !getter_indexed) getter_indexed = try interfaceHasIndexedPropertyGetter(doc, name, 0) != null;
    if ((setter_named or named_deleter) and !getter_named) getter_named = try interfaceHasNamedPropertyGetter(doc, name, 0);
    if ((setter_indexed and !getter_indexed) or (setter_named and !getter_named) or (named_deleter and !getter_named)) return error.MissingSpecialGetter;
}

fn validateNamespaceMembers(doc: ast.Document, members: []const ast.Member) Error!void {
    for (members) |member| {
        const attributes = switch (member) {
            .attribute => |item| item.extended_attributes,
            .operation => |item| item.extended_attributes,
            .constant => |item| item.extended_attributes,
            .constructor => |item| item.extended_attributes,
            .iterable => |item| item.extended_attributes,
            .maplike => |item| item.extended_attributes,
            .setlike => |item| item.extended_attributes,
        };
        const kind: MemberAttributeKind = switch (member) {
            .attribute => .attribute,
            .operation => .operation,
            .constant => .constant,
            .constructor => .constructor,
            .iterable => .iterable,
            .maplike, .setlike => .collection,
        };
        try validateMemberAttributeTargets(attributes, kind);
        try validateConditionalAttributeTarget(attributes, true);
        try rejectNonTypeLegacyExtendedAttributes(attributes);
        try validateExposureAttributes(attributes, true, false);
        switch (member) {
            .attribute => |item| {
                try validateIdentifier(item.name, false);
                if (!item.readonly or item.static) return error.InvalidNamespaceMember;
                try validateType(doc, item.ty);
                try validateAttributeValueType(doc, item.ty);
                try validateObservableArrayUse(doc, item.ty, false);
                try validateAttributeExtendedAttributes(doc, item, true);
            },
            .operation => |item| {
                try validateIdentifier(item.name, true);
                if (item.static or item.special != null) return error.InvalidNamespaceMember;
                try validateType(doc, item.result);
                try validateObservableArrayUse(doc, item.result, false);
                try validateArguments(doc, item.arguments, .script);
                try validateOperationExtendedAttributes(doc, item);
            },
            .constant => |item| {
                try validateConstantIdentifier(item.name);
                try validateType(doc, item.ty);
                try validateObservableArrayUse(doc, item.ty, false);
                if (!constantMatchesType(doc, item.ty, item.value)) return error.InvalidConstantValue;
            },
            else => return error.InvalidNamespaceMember,
        }
    }
    for (members, 0..) |member, i| {
        for (members[0..i]) |previous| {
            if (!equal(member.name(), previous.name())) continue;
            switch (member) {
                .operation => |operation| switch (previous) {
                    .operation => |old| {
                        if (operationNameConflictAllowed(operation, old)) continue;
                        if (!distinguishable(doc, operation, old)) return error.InvalidOverload;
                        try validateOverloadExtendedAttributes(operation.extended_attributes, old.extended_attributes);
                    },
                    else => return error.DuplicateMember,
                },
                else => return error.DuplicateMember,
            }
        }
    }
}

fn callbackOperationGroupCount(members: []const ast.Member) usize {
    var count: usize = 0;
    for (members, 0..) |member, i| {
        const operation = switch (member) {
            .operation => |item| item,
            else => continue,
        };
        if (operation.static or operation.special != null) continue;
        var previous = false;
        for (members[0..i]) |old_member| {
            switch (old_member) {
                .operation => |old| {
                    if (!old.static and old.special == null and equal(old.name, operation.name)) previous = true;
                },
                else => {},
            }
        }
        if (!previous) count += 1;
    }
    return count;
}

fn enumContains(doc: ast.Document, name: []const u8, value: []const u8) bool {
    if (doc.symbol_index) |index| {
        const item = doc.enumerations[index.enumerations.get(name) orelse return true];
        for (item.values) |candidate| if (equal(candidate, value)) return true;
        return false;
    }
    for (doc.enumerations) |item| {
        if (!equal(item.name, name)) continue;
        for (item.values) |candidate| if (equal(candidate, value)) return true;
        return false;
    }
    return true;
}

fn isStringLiteral(value: []const u8) bool {
    if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return false;
    for (value[1 .. value.len - 1]) |character| if (character == '"') return false;
    return validStringScalarValues(value, false);
}

fn validStringScalarValues(value: []const u8, byte_string: bool) bool {
    if (value.len < 2 or value[0] != '"' or value[value.len - 1] != '"') return false;
    var index: usize = 1;
    const end = value.len - 1;
    while (index < end) {
        const first = value[index];
        var width: usize = 0;
        var codepoint: u32 = 0;
        if (first <= 0x7f) {
            width = 1;
            codepoint = first;
        } else if (first >= 0xc2 and first <= 0xdf) {
            width = 2;
            codepoint = first & 0x1f;
        } else if (first >= 0xe0 and first <= 0xef) {
            width = 3;
            codepoint = first & 0x0f;
        } else if (first >= 0xf0 and first <= 0xf4) {
            width = 4;
            codepoint = first & 0x07;
        } else return false;
        if (index + width > end) return false;
        for (1..width) |offset| {
            const continuation = value[index + offset];
            if (continuation < 0x80 or continuation > 0xbf) return false;
            codepoint = (codepoint << 6) | (continuation & 0x3f);
        }
        if ((width == 2 and codepoint < 0x80) or
            (width == 3 and (codepoint < 0x800 or (codepoint >= 0xd800 and codepoint <= 0xdfff))) or
            (width == 4 and (codepoint < 0x10000 or codepoint > 0x10ffff))) return false;
        if (byte_string and codepoint > 0xff) return false;
        index += width;
    }
    return true;
}

fn isByteStringLiteral(value: []const u8) bool {
    return validStringScalarValues(value, true);
}

fn consumeDecimalExponent(value: []const u8, index: *usize) bool {
    if (index.* >= value.len or (value[index.*] != 'e' and value[index.*] != 'E')) return true;
    index.* += 1;
    if (index.* < value.len and (value[index.*] == '+' or value[index.*] == '-')) index.* += 1;
    const start = index.*;
    while (index.* < value.len and std.ascii.isDigit(value[index.*])) index.* += 1;
    return index.* > start;
}

fn isNumericLiteral(value: []const u8) bool {
    if (equal(value, "Infinity") or equal(value, "-Infinity") or equal(value, "NaN")) return true;
    if (value.len == 0) return false;
    var index: usize = if (value[0] == '-') 1 else 0;
    if (index == value.len) return false;

    // Match the scanner's numeric-token forms.  In particular, a plus sign
    // is legal only after an exponent marker; accepting it anywhere would
    // let an externally constructed AST smuggle `1+2` through constants.
    if (index + 2 <= value.len and value[index] == '0' and
        (value[index + 1] == 'x' or value[index + 1] == 'X'))
    {
        index += 2;
        const start = index;
        while (index < value.len and std.ascii.isHex(value[index])) index += 1;
        return index > start and index == value.len;
    }

    if (value[index] == '.') {
        index += 1;
        const start = index;
        while (index < value.len and std.ascii.isDigit(value[index])) index += 1;
        if (index == start or !consumeDecimalExponent(value, &index)) return false;
        return index == value.len;
    }

    if (!std.ascii.isDigit(value[index])) return false;
    if (value[index] == '0') {
        while (index < value.len and value[index] >= '0' and value[index] <= '7') index += 1;
    } else {
        while (index < value.len and std.ascii.isDigit(value[index])) index += 1;
    }
    if (index < value.len and value[index] == '.') {
        index += 1;
        while (index < value.len and std.ascii.isDigit(value[index])) index += 1;
    }
    if (!consumeDecimalExponent(value, &index)) return false;
    return index == value.len;
}

fn isBigIntLiteral(value: []const u8) bool {
    // WebIDL bigint constants/defaults use an integer literal.  Do not route
    // this through f64: accepting only the lexical integer shape preserves
    // values above the IEEE-754 exact range for the conversion layer.
    if (!isNumericLiteral(value)) return false;
    const unsigned = if (value.len != 0 and value[0] == '-') value[1..] else value;
    // Hexadecimal digits may themselves contain `e`/`E`; only decimal
    // exponent markers make a literal non-integral here.
    if (unsigned.len > 2 and unsigned[0] == '0' and (unsigned[1] == 'x' or unsigned[1] == 'X')) return true;
    for (unsigned) |character| if (character == '.' or character == 'e' or character == 'E') return false;
    return true;
}

fn integerLiteralInRange(name: []const u8, value: []const u8) bool {
    const min: i128 = if (equal(name, "byte")) -128 else if (equal(name, "short")) -32768 else if (equal(name, "long")) -2147483648 else if (equal(name, "long long")) -9223372036854775808 else 0;
    const max: i128 = if (equal(name, "byte")) 127 else if (equal(name, "octet")) 255 else if (equal(name, "short")) 32767 else if (equal(name, "unsigned short")) 65535 else if (equal(name, "long")) 2147483647 else if (equal(name, "unsigned long")) 4294967295 else if (equal(name, "long long")) 9223372036854775807 else if (equal(name, "unsigned long long")) 18446744073709551615 else 0;
    const negative = value.len != 0 and value[0] == '-';
    const digits = if (negative) value[1..] else value;
    const base: u8 = if (digits.len > 2 and (digits[0] == '0' and (digits[1] == 'x' or digits[1] == 'X'))) 16 else if (digits.len > 1 and digits[0] == '0') 8 else 10;
    const body = if (base == 16) digits[2..] else digits;
    const magnitude = std.fmt.parseInt(i128, body, base) catch return false;
    const parsed = if (negative) -magnitude else magnitude;
    return parsed >= min and parsed <= max;
}

fn floatingLiteralInRange(name: []const u8, value: []const u8) bool {
    const unrestricted = std.mem.startsWith(u8, name, "unrestricted ");
    if (equal(value, "Infinity") or equal(value, "-Infinity") or equal(value, "NaN")) return unrestricted;
    const parsed = std.fmt.parseFloat(f64, value) catch return false;
    if (!std.math.isFinite(parsed)) return false;
    // A literal is in range when rounding to float keeps it finite.
    if (equal(name, "float") and !std.math.isFinite(@as(f32, @floatCast(parsed)))) return false;
    return equal(name, "float") or equal(name, "unrestricted float") or equal(name, "double") or equal(name, "unrestricted double");
}

fn dictionaryNamed(doc: ast.Document, name: []const u8) bool {
    for (doc.dictionaries) |dictionary| if (equal(dictionary.name, name)) return true;
    return false;
}

fn defaultMatchesType(doc: ast.Document, ty: ast.Type, value: []const u8, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return false;
    var current = ty;
    var nullable = ty.nullable;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        const index = typedefIndex(doc, current.name) orelse break;
        nullable = nullable or current.nullable or doc.typedefs[index].ty.nullable;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return false;
    }
    current.nullable = current.nullable or nullable;
    return defaultMatchesTypeResolved(doc, current, value, depth);
}

fn defaultMatchesTypeResolved(doc: ast.Document, ty: ast.Type, value: []const u8, depth: usize) bool {
    if (equal(value, "null")) return ty.nullable or equal(ty.name, "any");
    if (ty.union_types.len != 0) {
        for (ty.union_types) |member| if (defaultMatchesType(doc, member, value, depth + 1)) return true;
        return false;
    }
    if (ty.generic_args.len != 0) {
        if (equal(ty.name, "sequence") or equal(ty.name, "FrozenArray") or equal(ty.name, "ObservableArray")) return equal(value, "[]");
        if (equal(ty.name, "record")) return equal(value, "{}");
        return false;
    }
    if (equal(ty.name, "boolean")) return equal(value, "true") or equal(value, "false");
    if (equal(ty.name, "any")) return equal(value, "null") or equal(value, "undefined") or
        equal(value, "[]") or equal(value, "{}") or equal(value, "true") or equal(value, "false") or
        isNumericLiteral(value) or isStringLiteral(value);
    if (equal(ty.name, "byte") or equal(ty.name, "octet") or equal(ty.name, "short") or
        equal(ty.name, "unsigned short") or equal(ty.name, "long") or equal(ty.name, "unsigned long") or
        equal(ty.name, "long long") or equal(ty.name, "unsigned long long") or equal(ty.name, "float") or
        equal(ty.name, "unrestricted float") or equal(ty.name, "double") or equal(ty.name, "unrestricted double"))
    {
        if (isIntegerType(ty.name)) return integerLiteralInRange(ty.name, value);
        return isNumericLiteral(value) and floatingLiteralInRange(ty.name, value);
    }
    if (equal(ty.name, "bigint")) return isBigIntLiteral(value);
    if (equal(ty.name, "DOMString") or equal(ty.name, "USVString")) return isStringLiteral(value);
    if (equal(ty.name, "ByteString")) return isByteStringLiteral(value);
    if (equal(ty.name, "undefined")) return equal(value, "undefined");
    if (equal(value, "{}")) return dictionaryNamed(doc, ty.name);
    for (doc.enumerations) |item| if (equal(item.name, ty.name)) return isStringLiteral(value) and enumContains(doc, ty.name, value);
    // Named interface/callback/namespace values have no non-null literal
    // default. The grammar accepts the token, but the semantic default-value
    // rules must reject it rather than silently accepting an arbitrary value.
    return false;
}

fn validateDictionaryDefault(doc: ast.Document, member: ast.DictionaryMember) Error!void {
    const default_value = member.default_value orelse return;
    // The grammar permits defaults only on optional dictionary members. This
    // is intentionally checked before conversion so an invalid declaration
    // cannot be silently treated as a required member at runtime.
    if (member.required) return error.InvalidDictionaryDefault;
    if (typeContainsUndefinedResolved(doc, member.ty, 0)) return error.InvalidUndefinedArgument;
    if (typeContainsNullableDictionary(doc, member.ty)) return error.InvalidNullableDictionary;

    // Enumeration defaults are the one named-type default whose value can be
    // checked without invoking a runtime conversion. Keep the literal source
    // spelling (including quotes), matching the parser's enum values.
    if (member.ty.union_types.len == 0 and member.ty.generic_args.len == 0 and
        !builtin(member.ty.name) and !typeExists(doc, member.ty.name)) return error.UnknownType;
    if (!defaultMatchesType(doc, member.ty, default_value, 0)) return error.InvalidDictionaryDefault;
}

fn dictionaryHasRequiredMembers(doc: ast.Document, index: usize, depth: usize) Error!bool {
    _ = depth;
    var current = index;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.dictionaries.len) return error.InvalidDictionaryInheritanceCycle;
        for (doc.dictionaries[current].members) |member| if (member.required) return true;
        const parent = doc.dictionaries[current].inheritance orelse return false;
        current = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
        steps += 1;
    }
}

fn includesDefaultableDictionary(doc: ast.Document, ty: ast.Type, depth: usize) Error!bool {
    if (depth > doc.dictionaries.len + doc.typedefs.len + ast.max_type_depth) return error.TypedefCycle;
    for (ty.union_types) |member| if (try includesDefaultableDictionary(doc, member, depth + 1)) return true;
    if (dictionaryIndex(doc, ty.name)) |index| return !(try dictionaryHasRequiredMembers(doc, index, 0));
    if (typedefIndex(doc, ty.name)) |index| return includesDefaultableDictionary(doc, doc.typedefs[index].ty, depth + 1);
    return false;
}

fn typeContainsObservableArray(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + ast.max_type_depth) return false;
    var current = ty;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        if (equal(current.name, "ObservableArray")) return true;
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return false;
    }
    if (equal(current.name, "ObservableArray")) return true;
    for (current.generic_args) |argument| if (typeContainsObservableArray(doc, argument, depth + 1)) return true;
    for (current.union_types) |member| if (typeContainsObservableArray(doc, member, depth + 1)) return true;
    return false;
}

fn observableArrayElement(doc: ast.Document, ty: ast.Type, depth: usize) ?ast.Type {
    if (depth > doc.typedefs.len + ast.max_type_depth) return null;
    var current = ty;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + ast.max_type_depth) return null;
    }
    if (equal(current.name, "ObservableArray")) return if (current.generic_args.len == 1) current.generic_args[0] else null;
    return null;
}

fn invalidObservableArrayElement(doc: ast.Document, ty: ast.Type, depth: usize) bool {
    if (depth > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    var current = ty;
    var hops: usize = 0;
    while (current.union_types.len == 0 and current.generic_args.len == 0) {
        if (equal(current.name, "sequence") or equal(current.name, "record") or equal(current.name, "ObservableArray") or
            dictionaryIndex(doc, current.name) != null) return true;
        const index = typedefIndex(doc, current.name) orelse break;
        current = doc.typedefs[index].ty;
        hops += 1;
        if (hops > doc.typedefs.len + doc.dictionaries.len + ast.max_type_depth) return false;
    }
    if (equal(current.name, "sequence") or equal(current.name, "record") or equal(current.name, "ObservableArray") or
        dictionaryIndex(doc, current.name) != null) return true;
    for (current.union_types) |member| if (invalidObservableArrayElement(doc, member, depth + 1)) return true;
    return false;
}

fn validateObservableArrayUse(doc: ast.Document, ty: ast.Type, allow_regular_attribute: bool) Error!void {
    if (!typeContainsObservableArray(doc, ty, 0)) return;
    const element = observableArrayElement(doc, ty, 0) orelse return error.InvalidObservableArrayUse;
    if (!allow_regular_attribute) return error.InvalidObservableArrayUse;
    if (invalidObservableArrayElement(doc, element, 0)) return error.InvalidObservableArrayType;
}

fn interfaceIndex(doc: ast.Document, name: []const u8) ?usize {
    if (doc.symbol_index) |index| return index.interfaces.get(name);
    for (doc.interfaces, 0..) |item, i| if (equal(item.name, name) and !item.partial) return i;
    for (doc.interfaces, 0..) |item, i| if (equal(item.name, name)) return i;
    return null;
}

fn interfaceInheritance(doc: ast.Document, name: []const u8) ?[]const u8 {
    if (doc.symbol_index) |index| {
        const item = doc.interfaces[index.interfaces.get(name) orelse return null];
        return item.inheritance;
    }
    for (doc.interfaces) |item| if (equal(item.name, name) and !item.partial) return item.inheritance;
    for (doc.interfaces) |item| if (equal(item.name, name)) if (item.inheritance) |parent| return parent;
    return null;
}

fn dictionaryIndex(doc: ast.Document, name: []const u8) ?usize {
    if (doc.symbol_index) |index| return index.dictionaries.get(name);
    for (doc.dictionaries, 0..) |item, i| if (equal(item.name, name) and !item.partial) return i;
    for (doc.dictionaries, 0..) |item, i| if (equal(item.name, name)) return i;
    return null;
}

fn typedefIndex(doc: ast.Document, name: []const u8) ?usize {
    if (doc.symbol_index) |index| return index.typedefs.get(name);
    // Most generated IDL aliases refer to an earlier alias. Searching from the
    // end makes that hot path O(1) while preserving source order and API shape.
    var i = doc.typedefs.len;
    while (i != 0) {
        i -= 1;
        if (equal(doc.typedefs[i].name, name)) return i;
    }
    return null;
}

fn validatePartialGroups(allocator: std.mem.Allocator, doc: ast.Document, subject: *?[]const u8) Error!void {
    var interface_primary = std.StringHashMap(bool).init(allocator);
    defer interface_primary.deinit();
    var interface_seen = std.StringHashMap(void).init(allocator);
    defer interface_seen.deinit();
    for (doc.interfaces) |iface| {
        if (!iface.partial) try interface_primary.put(iface.name, true);
    }
    for (doc.interfaces, 0..) |iface, i| {
        subject.* = iface.name;
        const primary = !iface.partial or interface_primary.get(iface.name) != null;
        const duplicate_name = interface_seen.get(iface.name) != null;
        if (!duplicate_name) try interface_seen.put(iface.name, {});
        if (duplicate_name) for (doc.interfaces) |other| {
            if (equal(other.name, iface.name) and other.mixin != iface.mixin) return error.InvalidMixinInheritance;
            if (equal(other.name, iface.name) and other.callback != iface.callback) return error.InvalidCallbackInterface;
        };
        if (iface.partial and !primary) return error.MissingPrimaryDefinition;
        if (iface.mixin and iface.inheritance != null) return error.InvalidMixinInheritance;
        if (duplicate_name) for (doc.interfaces[0..i]) |previous| {
            if (!equal(previous.name, iface.name)) continue;
            for (iface.members) |member| for (previous.members) |old| if (equal(member.name(), old.name())) {
                switch (member) {
                    .operation => |op| switch (old) {
                        .operation => |old_op| {
                            if (operationNameConflictAllowed(op, old_op)) continue;
                            if (op.special != null or old_op.special != null) continue;
                            // Partial declarations are merged into one
                            // interface before computing the effective
                            // overload set. Distinguishable overloads may
                            // therefore be split across fragments, while
                            // duplicate signatures and inconsistent exposure
                            // attributes remain invalid.
                            try validateOperationOverloadPair(doc, op, old_op);
                            continue;
                        },
                        else => {},
                    },
                    else => {},
                }
                return error.DuplicateMember;
            };
        };
    }
    var dictionary_primary = std.StringHashMap(bool).init(allocator);
    defer dictionary_primary.deinit();
    var dictionary_seen = std.StringHashMap(void).init(allocator);
    defer dictionary_seen.deinit();
    for (doc.dictionaries) |dictionary| if (!dictionary.partial) try dictionary_primary.put(dictionary.name, true);
    for (doc.dictionaries, 0..) |dictionary, i| {
        subject.* = dictionary.name;
        const primary = !dictionary.partial or dictionary_primary.get(dictionary.name) != null;
        const duplicate_name = dictionary_seen.get(dictionary.name) != null;
        if (!duplicate_name) try dictionary_seen.put(dictionary.name, {});
        if (dictionary.partial and !primary) return error.MissingPrimaryDefinition;
        if (duplicate_name) for (doc.dictionaries[0..i]) |previous| if (equal(previous.name, dictionary.name)) for (dictionary.members) |member| for (previous.members) |old| if (equal(member.name, old.name)) return error.DuplicateDictionaryMember;
    }
    var namespace_primary = std.StringHashMap(bool).init(allocator);
    defer namespace_primary.deinit();
    var namespace_seen = std.StringHashMap(void).init(allocator);
    defer namespace_seen.deinit();
    for (doc.namespaces) |namespace| if (!namespace.partial) try namespace_primary.put(namespace.name, true);
    for (doc.namespaces, 0..) |namespace, i| {
        subject.* = namespace.name;
        const primary = !namespace.partial or namespace_primary.get(namespace.name) != null;
        const duplicate_name = namespace_seen.get(namespace.name) != null;
        if (!duplicate_name) try namespace_seen.put(namespace.name, {});
        if (namespace.partial and !primary) return error.MissingPrimaryDefinition;
        if (duplicate_name) for (doc.namespaces[0..i]) |previous| if (equal(previous.name, namespace.name)) for (namespace.members) |member| for (previous.members) |old| if (equal(member.name(), old.name())) return error.DuplicateMember;
    }
}

fn hasAncestor(doc: ast.Document, start: usize, target: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = start;
    var steps: usize = 0;
    while (interfaceInheritance(doc, doc.interfaces[current].name)) |parent| {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (equal(parent, target)) return true;
        current = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        steps += 1;
    }
    return false;
}

fn validateInterfaceInheritanceGraph(allocator: std.mem.Allocator, doc: ast.Document) Error!void {
    const states = try allocator.alloc(u8, doc.interfaces.len);
    defer allocator.free(states);
    @memset(states, 0);
    var path: std.ArrayList(usize) = .empty;
    defer path.deinit(allocator);
    for (doc.interfaces, 0..) |_, start| {
        if (states[start] != 0) continue;
        path.clearRetainingCapacity();
        var current = start;
        var terminated = false;
        while (states[current] == 0) {
            states[current] = 1;
            try path.append(allocator, current);
            if (doc.interfaces[current].mixin and doc.interfaces[current].inheritance != null)
                return error.InvalidMixinInheritance;
            const parent_name = doc.interfaces[current].inheritance orelse {
                terminated = true;
                break;
            };
            const parent = interfaceIndex(doc, parent_name) orelse return error.UnknownInheritance;
            if (doc.interfaces[parent].mixin) return error.InvalidMixinInheritance;
            current = parent;
        }
        if (!terminated and states[current] == 1) return error.InheritanceCycle;
        for (path.items) |index| states[index] = 2;
    }
}

fn validateDictionaryInheritanceGraph(allocator: std.mem.Allocator, doc: ast.Document) Error!void {
    const states = try allocator.alloc(u8, doc.dictionaries.len);
    defer allocator.free(states);
    @memset(states, 0);
    var path: std.ArrayList(usize) = .empty;
    defer path.deinit(allocator);
    for (doc.dictionaries, 0..) |_, start| {
        if (states[start] != 0) continue;
        path.clearRetainingCapacity();
        var current = start;
        var terminated = false;
        while (states[current] == 0) {
            states[current] = 1;
            try path.append(allocator, current);
            const parent_name = doc.dictionaries[current].inheritance orelse {
                terminated = true;
                break;
            };
            current = dictionaryIndex(doc, parent_name) orelse return error.UnknownInheritance;
        }
        if (!terminated and states[current] == 1) return error.InvalidDictionaryInheritanceCycle;
        for (path.items) |index| states[index] = 2;
    }
}

fn validateGlobalInterface(doc: ast.Document, index: usize, iface: ast.Interface) Error!void {
    const global = extendedAttribute(iface.extended_attributes, "Global") orelse return;
    if (iface.mixin or iface.callback or global.value == null and global.arguments.len == 0 or
        extendedAttribute(iface.extended_attributes, "Exposed") == null or
        extendedAttribute(iface.extended_attributes, "LegacyFactoryFunction") != null or
        extendedAttribute(iface.extended_attributes, "LegacyOverrideBuiltIns") != null)
        return error.InvalidGlobalAttribute;
    if (iface.partial and !hasNamedPropertyGetter(doc, iface.members)) return error.InvalidGlobalAttribute;
    for (iface.members) |member| switch (member) {
        .constructor => return error.InvalidGlobalAttribute,
        .operation => |operation| if (operation.special) |special| {
            if (equal(special, "setter") or equal(special, "deleter") or
                (equal(special, "getter") and operation.arguments.len == 1 and
                    isResolvedTypeNamed(doc, operation.arguments[0].ty, "unsigned long"))) return error.InvalidGlobalAttribute;
        },
        else => {},
    };

    if (try hasInterfaceAncestorExtendedAttribute(doc, index, "LegacyOverrideBuiltIns", 0))
        return error.InvalidGlobalAttribute;
    for (doc.interfaces, 0..) |_, candidate_index| {
        if (candidate_index == index) continue;
        if (try hasAncestor(doc, candidate_index, iface.name, 0)) return error.InvalidGlobalAttribute;
    }
}

fn directCollectionInfo(members: []const ast.Member) CollectionInfo {
    for (members) |member| switch (member) {
        .iterable => |item| return .{
            .kind = if (item.async) .async_iterable else .iterable,
            .async_pair = item.async and item.key != null,
            .key = item.key,
            .value = item.value,
        },
        .maplike => |item| return .{ .kind = .maplike, .readonly = item.readonly, .key = item.key, .value = item.value },
        .setlike => |item| return .{ .kind = .setlike, .readonly = item.readonly, .value = item.value },
        else => {},
    };
    return .{ .kind = .none };
}

fn collectionDeclarations(doc: ast.Document, name: []const u8) CollectionDeclarations {
    var declarations = CollectionDeclarations{};
    for (doc.interfaces) |fragment| {
        if (!equal(fragment.name, name)) continue;
        for (fragment.members) |member| switch (member) {
            .iterable => |item| {
                declarations.count += 1;
                if (item.async) declarations.has_async_iterable = true else declarations.has_iterable = true;
            },
            .maplike => {
                declarations.count += 1;
                declarations.has_maplike = true;
            },
            .setlike => {
                declarations.count += 1;
                declarations.has_setlike = true;
            },
            else => {},
        };
    }
    return declarations;
}

fn collectionInfo(doc: ast.Document, start: usize, depth: usize) Error!CollectionInfo {
    _ = depth;
    var current = start;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        const name = doc.interfaces[current].name;
        for (doc.interfaces) |fragment| {
            if (!equal(fragment.name, name)) continue;
            var direct = directCollectionInfo(fragment.members);
            if (direct.kind != .none) {
                direct.owner_name = name;
                return direct;
            }
        }
        const parent = interfaceInheritance(doc, name) orelse return .{ .kind = .none };
        current = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        steps += 1;
    }
}

fn collectionKind(doc: ast.Document, start: usize, depth: usize) Error!CollectionKind {
    return (try collectionInfo(doc, start, depth)).kind;
}

fn collectionBaseName(info: CollectionInfo, name: []const u8) bool {
    return switch (info.kind) {
        .iterable => equal(name, "entries") or equal(name, "forEach") or equal(name, "keys") or equal(name, "values"),
        .async_iterable => if (info.async_pair)
            (equal(name, "entries") or equal(name, "keys") or equal(name, "values"))
        else
            equal(name, "values"),
        .maplike => equal(name, "entries") or equal(name, "forEach") or equal(name, "get") or
            equal(name, "has") or equal(name, "keys") or equal(name, "size") or equal(name, "values"),
        .setlike => equal(name, "entries") or equal(name, "forEach") or equal(name, "has") or
            equal(name, "keys") or equal(name, "size") or equal(name, "values"),
        .none => false,
    };
}

fn collectionMutatorName(info: CollectionInfo, name: []const u8) bool {
    if (info.readonly) return false;
    return switch (info.kind) {
        .maplike => equal(name, "clear") or equal(name, "delete") or equal(name, "set"),
        .setlike => equal(name, "add") or equal(name, "clear") or equal(name, "delete"),
        else => false,
    };
}

fn validateCollectionOperation(info: CollectionInfo, operation: ast.Operation) Error!void {
    if (operation.static or operation.special != null) return;
    if (!collectionMutatorName(info, operation.name)) return;

    // An interface may replace a default mutator with its own signature, as
    // CSSFontFeatureValuesMap does for `set`, so only the arity is checked.
    const arity: usize = if (equal(operation.name, "set")) 2 else if (equal(operation.name, "clear")) 0 else 1;
    if (operation.arguments.len != arity) return error.InvalidCollectionOperation;
}

fn validateIterableDeclaration(doc: ast.Document, owner: []const u8, item: ast.Iterable) Error!void {
    if (item.async) return;
    const indexed = try interfaceHasIndexedPropertyGetter(doc, owner, 0);
    if (item.key != null) {
        if (indexed != null) return error.InvalidIterableDeclaration;
        return;
    }
    // A value iterator is tied to indexed properties.  Keep accepting the
    // declaration when the source model does not expose an indexed getter yet
    // (some Gecko fragments add that contract in a separate generated layer),
    // but reject a mismatched getter type whenever the contract is present.
    // Getters return null past the end, which iteration never reaches.
    if (indexed) |result| {
        var returned = resolvedType(doc, result, 0);
        var declared = resolvedType(doc, item.value, 0);
        returned.nullable = false;
        declared.nullable = false;
        if (!typeEquivalentResolved(doc, returned, declared, 0)) return error.InvalidIterableDeclaration;
    }
}

fn collectionMemberConflicts(doc: ast.Document, info: CollectionInfo, member: ast.Member) bool {
    switch (member) {
        .attribute, .constant => return collectionBaseName(info, member.name()) or collectionMutatorName(info, member.name()),
        .operation => |operation| {
            if (operation.static) return false;
            if (info.kind == .maplike or info.kind == .setlike) {
                if (operation.special) |special| if (equal(special, "getter") and operation.arguments.len == 1 and
                    isResolvedTypeNamed(doc, operation.arguments[0].ty, "unsigned long")) return true;
            }
            if (collectionBaseName(info, member.name())) return true;
            // Read-write collection mutators may be overridden by regular operations.
            return false;
        },
        else => return false,
    }
}

fn validateCollectionMemberNames(doc: ast.Document, start: usize) Error!void {
    // A collection declaration affects all descendants. Starting only when
    // the current interface declares the collection misses a conflicting
    // member introduced by a derived interface.
    const info = try collectionInfo(doc, start, 0);
    if (info.kind == .none) return;

    var current = start;
    var depth: usize = 0;
    while (true) {
        if (depth > doc.interfaces.len) return error.InheritanceCycle;
        const current_name = doc.interfaces[current].name;
        for (doc.interfaces) |fragment| if (equal(fragment.name, current_name)) {
            for (fragment.members) |member| if (collectionMemberConflicts(doc, info, member)) return error.InvalidCollectionMember;
        };

        for (doc.includes) |include| {
            if (!equal(include.target, current_name)) continue;
            for (doc.interfaces) |mixin| {
                if (mixin.mixin and equal(mixin.name, include.mixin)) {
                    for (mixin.members) |member| if (collectionMemberConflicts(doc, info, member)) return error.InvalidCollectionMember;
                }
            }
        }

        const parent = interfaceInheritance(doc, current_name) orelse break;
        current = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        depth += 1;
    }
}

fn validateCollectionOperations(doc: ast.Document, start: usize) Error!void {
    const info = try collectionInfo(doc, start, 0);
    if (info.kind == .none) return;

    var current = start;
    var depth: usize = 0;
    while (true) {
        if (depth > doc.interfaces.len) return error.InheritanceCycle;
        const current_name = doc.interfaces[current].name;
        for (doc.interfaces) |fragment| if (equal(fragment.name, current_name)) {
            for (fragment.members) |member| switch (member) {
                .operation => |operation| try validateCollectionOperation(info, operation),
                else => {},
            };
        };
        for (doc.includes) |include| {
            if (!equal(include.target, current_name)) continue;
            for (doc.interfaces) |mixin| if (mixin.mixin and equal(mixin.name, include.mixin)) {
                for (mixin.members) |member| switch (member) {
                    .operation => |operation| try validateCollectionOperation(info, operation),
                    else => {},
                };
            };
        }
        const parent = interfaceInheritance(doc, current_name) orelse break;
        current = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        depth += 1;
    }
}

fn stringifierCount(doc: ast.Document, name: []const u8) usize {
    var count: usize = 0;
    for (doc.interfaces) |iface| {
        if (!equal(iface.name, name)) continue;
        for (iface.members) |member| switch (member) {
            .attribute => |item| {
                if (item.stringifier) count += 1;
            },
            .operation => |item| {
                if (item.special) |special| {
                    if (equal(special, "stringifier")) count += 1;
                }
            },
            else => {},
        };
    }
    return count;
}

fn inheritedStringifier(doc: ast.Document, start: usize, depth: usize) Error!bool {
    _ = depth;
    var current = start;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.interfaces.len) return error.InheritanceCycle;
        if (stringifierCount(doc, doc.interfaces[current].name) != 0) return true;
        const parent = interfaceInheritance(doc, doc.interfaces[current].name) orelse return false;
        current = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
        steps += 1;
    }
}

fn validateNamedDefinitionCollisions(allocator: std.mem.Allocator, doc: ast.Document, subject: *?[]const u8) Error!void {
    var names = std.StringHashMap(u8).init(allocator);
    defer names.deinit();
    const add = struct {
        fn run(map: *std.StringHashMap(u8), name: []const u8, kind: u8) Error!void {
            if (map.get(name)) |old| {
                if (old != kind) return error.DuplicateDefinition;
                return;
            }
            try map.put(name, kind);
        }
    }.run;
    for (doc.interfaces) |item| {
        subject.* = item.name;
        try add(&names, item.name, 1);
    }
    for (doc.dictionaries) |item| {
        subject.* = item.name;
        try add(&names, item.name, 2);
    }
    for (doc.enumerations) |item| {
        subject.* = item.name;
        try add(&names, item.name, 3);
    }
    for (doc.typedefs) |item| {
        subject.* = item.name;
        try add(&names, item.name, 4);
    }
    for (doc.callbacks) |item| {
        subject.* = item.name;
        try add(&names, item.name, 5);
    }
    for (doc.namespaces) |item| {
        subject.* = item.name;
        try add(&names, item.name, 6);
    }

    var strict = std.StringHashMap(void).init(allocator);
    defer strict.deinit();
    const rejectDuplicate = struct {
        fn run(map: *std.StringHashMap(void), name: []const u8) Error!void {
            if (map.get(name) != null) return error.DuplicateDefinition;
            try map.put(name, {});
        }
    }.run;
    for (doc.enumerations) |item| {
        subject.* = item.name;
        try rejectDuplicate(&strict, item.name);
    }
    for (doc.typedefs) |item| {
        subject.* = item.name;
        try rejectDuplicate(&strict, item.name);
    }
    for (doc.callbacks) |item| {
        subject.* = item.name;
        try rejectDuplicate(&strict, item.name);
    }

    // A name has at most one primary declaration and any number of partials.
    var interfaces = std.StringHashMap(void).init(allocator);
    defer interfaces.deinit();
    for (doc.interfaces) |item| {
        if (item.partial) continue;
        subject.* = item.name;
        if (interfaces.contains(item.name)) return error.DuplicateInterface;
        try interfaces.put(item.name, {});
    }
    for (doc.dictionaries) |item| {
        if (item.partial) continue;
        subject.* = item.name;
        try rejectDuplicate(&strict, item.name);
    }
    for (doc.namespaces) |item| {
        if (item.partial) continue;
        subject.* = item.name;
        try rejectDuplicate(&strict, item.name);
    }
}

fn inheritedDictionaryHasMember(doc: ast.Document, start: usize, name: []const u8, depth: usize) Error!bool {
    _ = depth;
    var current = start;
    var steps: usize = 0;
    while (true) {
        if (steps > doc.dictionaries.len) return error.InvalidDictionaryInheritanceCycle;
        for (doc.dictionaries[current].members) |member| if (equal(member.name, name)) return true;
        const parent = doc.dictionaries[current].inheritance orelse return false;
        current = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
        steps += 1;
    }
}

fn typeIncludesDictionary(doc: ast.Document, ty: ast.Type, target: []const u8, depth: usize) Error!bool {
    if (depth > doc.dictionaries.len + doc.typedefs.len + ast.max_type_depth) return error.InvalidDictionaryMemberCycle;
    if (equal(ty.name, target)) return true;
    // A sequence or record of the dictionary is a tree, not an infinite value.
    for (ty.union_types) |member| if (try typeIncludesDictionary(doc, member, target, depth + 1)) return true;
    if (dictionaryIndex(doc, ty.name)) |index| {
        for (doc.dictionaries[index].members) |member| if (try typeIncludesDictionary(doc, member.ty, target, depth + 1)) return true;
        if (doc.dictionaries[index].inheritance) |parent| {
            const parent_index = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
            if (try typeIncludesDictionary(doc, .{ .name = doc.dictionaries[parent_index].name }, target, depth + 1)) return true;
        }
    }
    if (typedefIndex(doc, ty.name)) |index| return typeIncludesDictionary(doc, doc.typedefs[index].ty, target, depth + 1);
    return false;
}

fn appendTypedefEdges(doc: ast.Document, ty: ast.Type, edges: *std.ArrayList(usize), allocator: std.mem.Allocator) Error!void {
    if (ty.union_types.len == 0 and ty.generic_args.len == 0) {
        if (typedefIndex(doc, ty.name)) |index| try edges.append(allocator, index);
        return;
    }
    for (ty.generic_args) |argument| try appendTypedefEdges(doc, argument, edges, allocator);
    for (ty.union_types) |member| try appendTypedefEdges(doc, member, edges, allocator);
}

/// Validate the typedef dependency graph with an explicit DFS stack. The old
/// implementation followed one chain recursively once per typedef, which made
/// long aliases quadratic and exhausted the machine stack on large inputs.
fn validateTypedefCycles(allocator: std.mem.Allocator, doc: ast.Document) Error!void {
    if (doc.typedefs.len == 0) return;
    const states = try allocator.alloc(u8, doc.typedefs.len);
    defer allocator.free(states);
    @memset(states, 0);

    var edges: std.ArrayList(usize) = .empty;
    defer edges.deinit(allocator);
    const offsets = try allocator.alloc(usize, doc.typedefs.len + 1);
    defer allocator.free(offsets);
    offsets[0] = 0;
    for (doc.typedefs, 0..) |item, index| {
        try appendTypedefEdges(doc, item.ty, &edges, allocator);
        offsets[index + 1] = edges.items.len;
    }

    const Frame = struct { node: usize, next_edge: usize };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(allocator);
    for (doc.typedefs, 0..) |_, start| {
        if (states[start] != 0) continue;
        states[start] = 1;
        try stack.append(allocator, .{ .node = start, .next_edge = offsets[start] });
        while (stack.items.len != 0) {
            const frame = &stack.items[stack.items.len - 1];
            if (frame.next_edge == offsets[frame.node + 1]) {
                states[frame.node] = 2;
                _ = stack.pop();
                continue;
            }
            const dependency = edges.items[frame.next_edge];
            frame.next_edge += 1;
            if (states[dependency] == 1) return error.TypedefCycle;
            if (states[dependency] == 0) {
                states[dependency] = 1;
                try stack.append(allocator, .{ .node = dependency, .next_edge = offsets[dependency] });
            }
        }
    }
}

/// Validate all definitions and references without mutating ownership.
pub fn analyzeWithAllocator(allocator: std.mem.Allocator, input_doc: ast.Document) Error!void {
    var subject: ?[]const u8 = null;
    return analyzeWithSubject(allocator, input_doc, &subject);
}

/// Like `analyzeWithAllocator`, and leaves the name of the definition that
/// failed in `subject`. It stays null for errors that belong to no single one.
pub fn analyzeWithSubject(allocator: std.mem.Allocator, input_doc: ast.Document, subject: *?[]const u8) Error!void {
    var symbol_index = try ast.SymbolIndex.init(allocator, input_doc);
    defer symbol_index.deinit();
    var doc = input_doc;
    doc.symbol_index = &symbol_index;
    try validateNamedDefinitionCollisions(allocator, doc, subject);
    subject.* = null;
    try validatePartialGroups(allocator, doc, subject);
    subject.* = null;
    try validateTypedefCycles(allocator, doc);
    try cacheTypedefResolutions(allocator, doc);
    try validateInterfaceInheritanceGraph(allocator, doc);
    try validateDictionaryInheritanceGraph(allocator, doc);
    var any_collection = false;
    var any_stringifier = false;
    var any_ancestor_exposure = false;
    var any_special_operation = false;
    for (doc.interfaces) |candidate| for (candidate.members) |member| switch (member) {
        .iterable, .maplike, .setlike => any_collection = true,
        .attribute => |item| {
            if (item.stringifier) any_stringifier = true;
        },
        .operation => |item| {
            if (item.special != null) any_special_operation = true;
            if (item.special) |special| {
                if (equal(special, "stringifier")) any_stringifier = true;
            }
        },
        else => {},
    };
    for (doc.interfaces) |candidate| for (candidate.extended_attributes) |attribute| {
        if (equal(attribute.name, "LegacyNoInterfaceObject") or equal(attribute.name, "CrossOriginIsolated") or
            equal(attribute.name, "SecureContext")) any_ancestor_exposure = true;
    };
    for (doc.interfaces, 0..) |iface, i| {
        subject.* = iface.name;
        try validateInterfaceDefinitionAttributes(iface);
        try validateDOMExceptionDerivedInterface(iface);
        try validateInterfaceLegacyExtendedAttributes(doc, iface);
        try validateLegacyInterfaceAttributes(doc, iface);
        try validateExposureAttributes(iface.extended_attributes, true, !iface.mixin);
        try validateConditionalAttributeTarget(iface.extended_attributes, true);
        if (extendedAttribute(iface.extended_attributes, "LegacyTreatNonObjectAsNull") != null) return error.InvalidExtendedAttribute;
        try validateIdentifier(iface.name, false);
        for (doc.interfaces[0..i]) |previous| {
            if (equal(iface.name, previous.name) and !iface.partial and !previous.partial) return error.DuplicateInterface;
        }
        try validateMembers(doc, iface.members, true);
        try validateLegacyUnforgeableRules(doc, iface);
        try validateConditionalMemberConflicts(iface.extended_attributes, iface.members);
        try validatePartialInterfaceExposure(doc, iface);
        const member_owner = if (iface.partial and extendedAttribute(iface.extended_attributes, "Exposed") == null)
            primaryInterfaceAttributes(doc, iface.name)
        else
            iface.extended_attributes;
        // A partial interface has a concrete primary owner and therefore uses
        // that owner's effective exposure set. A mixin does not: its members'
        // exposure is intersected with the interfaces that include it, so a
        // member may be exposed in a realm not listed on the mixin declaration
        // itself. Keep that target-interface intersection for the include
        // boundary instead of rejecting valid standalone mixin declarations.
        try validateMemberExposureSubset(doc, member_owner, iface.members, iface.mixin);
        try validateGlobalInterface(doc, i, iface);
        if (any_special_operation) try validateSpecialOperationSet(doc, iface.name);
        for (iface.members) |member| switch (member) {
            .iterable => if (iface.mixin) return error.InvalidMixinMember,
            .maplike => {
                if (iface.mixin) return error.InvalidMixinMember;
            },
            .setlike => {
                if (iface.mixin) return error.InvalidMixinMember;
            },
            .attribute => |item| if (iface.mixin and item.static) return error.InvalidMixinMember,
            .operation => |item| if (iface.mixin and (item.static or (item.special != null and !equal(item.special.?, "stringifier")))) return error.InvalidMixinMember,
            else => {},
        };
        if (iface.callback) {
            const regular_operations = callbackOperationGroupCount(iface.members);
            var constants: usize = 0;
            for (iface.members) |member| switch (member) {
                .operation => |item| {
                    if (item.static or item.special != null) return error.InvalidCallbackInterface;
                },
                .constant => constants += 1,
                else => return error.InvalidCallbackInterface,
            };
            if (regular_operations != 1) return error.InvalidCallbackInterface;
            if (constants != 0 and extendedAttribute(iface.extended_attributes, "Exposed") == null) return error.InvalidExposedAttribute;
        }
        if (any_collection) {
            const declarations = collectionDeclarations(doc, iface.name);
            const collections = declarations.count;
            const has_iterable = declarations.has_iterable;
            const has_async_iterable = declarations.has_async_iterable;
            const has_maplike = declarations.has_maplike;
            const has_setlike = declarations.has_setlike;
            if (collections > 1) return error.MultipleCollectionDeclarations;
            if ((has_iterable or has_async_iterable) and (has_maplike or has_setlike)) return error.ConflictingCollectionDeclarations;
            if (has_maplike and has_setlike) return error.ConflictingCollectionDeclarations;
            if (collections != 0) if (interfaceInheritance(doc, iface.name)) |parent| {
                const parent_index = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
                if (try collectionKind(doc, parent_index, 0) != .none) return error.ConflictingCollectionDeclarations;
            };
            try validateCollectionMemberNames(doc, i);
            try validateCollectionOperations(doc, i);
            for (iface.members) |member| switch (member) {
                .iterable => |item| try validateIterableDeclaration(doc, iface.name, item),
                else => {},
            };
        }
        if (any_stringifier and stringifierCount(doc, iface.name) > 1) return error.InvalidStringifier;
        if (iface.inheritance) |parent| {
            const parent_index = interfaceIndex(doc, parent) orelse return error.UnknownInheritance;
            if (doc.interfaces[parent_index].mixin) return error.InvalidMixinInheritance;
            if (iface.callback or doc.interfaces[parent_index].callback) return error.InvalidCallbackInterface;
            if (any_ancestor_exposure and extendedAttribute(iface.extended_attributes, "LegacyNoInterfaceObject") == null and
                try hasInterfaceAncestorExtendedAttribute(doc, i, "LegacyNoInterfaceObject", 0)) return error.InvalidExtendedAttribute;
            if (any_ancestor_exposure and extendedAttribute(iface.extended_attributes, "CrossOriginIsolated") == null and
                try hasInterfaceAncestorExtendedAttribute(doc, i, "CrossOriginIsolated", 0)) return error.InvalidExtendedAttribute;
            if (any_ancestor_exposure and extendedAttribute(iface.extended_attributes, "SecureContext") == null and
                try hasInterfaceAncestorExtendedAttribute(doc, i, "SecureContext", 0)) return error.InvalidExtendedAttribute;
            if (any_stringifier and stringifierCount(doc, iface.name) != 0 and try inheritedStringifier(doc, parent_index, 0)) return error.InvalidStringifier;
        }
    }
    subject.* = null;
    try validateLegacyInterfaceIdentifierCollisions(doc);
    for (doc.dictionaries, 0..) |dictionary, i| {
        subject.* = dictionary.name;
        try rejectNonInterfaceLegacyExtendedAttributes(dictionary.extended_attributes);
        try rejectCallbackOnlyExtendedAttributes(dictionary.extended_attributes);
        try validateExposureAttributes(dictionary.extended_attributes, false, false);
        try validateConditionalAttributeTarget(dictionary.extended_attributes, false);
        if (extendedAttribute(dictionary.extended_attributes, "LegacyTreatNonObjectAsNull") != null) return error.InvalidExtendedAttribute;
        try validateIdentifier(dictionary.name, false);
        for (doc.dictionaries[0..i]) |previous| if (equal(dictionary.name, previous.name) and !dictionary.partial and !previous.partial) return error.DuplicateDefinition;
        if (dictionary.inheritance) |parent| {
            const parent_index = dictionaryIndex(doc, parent) orelse return error.UnknownInheritance;
            for (dictionary.members) |member| if (try inheritedDictionaryHasMember(doc, parent_index, member.name, 0)) return error.DuplicateDictionaryMember;
        }
        for (dictionary.members, 0..) |member, j| {
            try validateConditionalAttributeTarget(member.extended_attributes, false);
            try validateIdentifier(member.name, false);
            try validateType(doc, member.ty);
            try validateTypeExtendedAttributesWithExtra(doc, member.ty, member.extended_attributes);
            try validateObservableArrayUse(doc, member.ty, false);
            if (typeContainsUndefinedResolved(doc, member.ty, 0)) return error.InvalidUndefinedArgument;
            if (typeContainsNullableDictionary(doc, member.ty)) return error.InvalidNullableDictionary;
            if (try typeIncludesDictionary(doc, member.ty, dictionary.name, 0)) return error.InvalidDictionaryMemberCycle;
            try validateDictionaryDefault(doc, member);
            for (dictionary.members[0..j]) |previous| if (equal(member.name, previous.name)) return error.DuplicateDictionaryMember;
        }
    }
    for (doc.enumerations) |enumeration| {
        subject.* = enumeration.name;
        try rejectNonInterfaceLegacyExtendedAttributes(enumeration.extended_attributes);
        try rejectCallbackOnlyExtendedAttributes(enumeration.extended_attributes);
        try validateExposureAttributes(enumeration.extended_attributes, false, false);
        try validateConditionalAttributeTarget(enumeration.extended_attributes, false);
        if (extendedAttribute(enumeration.extended_attributes, "LegacyTreatNonObjectAsNull") != null) return error.InvalidExtendedAttribute;
        if (enumeration.values.len == 0) return error.InvalidEnumeration;
        for (enumeration.values, 0..) |value, i| for (enumeration.values[0..i]) |previous| if (equal(value, previous)) return error.DuplicateEnumValue;
    }
    for (doc.typedefs) |item| {
        subject.* = item.name;
        try rejectNonInterfaceLegacyExtendedAttributes(item.extended_attributes);
        try rejectCallbackOnlyExtendedAttributes(item.extended_attributes);
        try validateExposureAttributes(item.extended_attributes, false, false);
        try validateConditionalAttributeTarget(item.extended_attributes, false);
        if (extendedAttribute(item.extended_attributes, "LegacyTreatNonObjectAsNull") != null) return error.InvalidExtendedAttribute;
        try validateIdentifier(item.name, false);
        try validateType(doc, item.ty);
    }
    for (doc.callbacks) |item| {
        subject.* = item.name;
        try rejectNonInterfaceLegacyExtendedAttributes(item.extended_attributes);
        try validateExposureAttributes(item.extended_attributes, false, false);
        try validateConditionalAttributeTarget(item.extended_attributes, false);
        if (item.constructor and (extendedAttribute(item.extended_attributes, "LegacyTreatNonObjectAsNull") != null or
            extendedAttribute(item.extended_attributes, "TreatNonCallableAsNull") != null))
            return error.InvalidExtendedAttribute;
        if (extendedAttribute(item.extended_attributes, "LegacyTreatNonObjectAsNull")) |treat_non_object_as_null| {
            if (treat_non_object_as_null.value != null or treat_non_object_as_null.arguments.len != 0)
                return error.InvalidExtendedAttribute;
        }
        if (extendedAttribute(item.extended_attributes, "TreatNonCallableAsNull")) |treat_non_callable_as_null| {
            if (treat_non_callable_as_null.value != null or treat_non_callable_as_null.arguments.len != 0 or
                extendedAttribute(item.extended_attributes, "LegacyTreatNonObjectAsNull") != null)
                return error.InvalidExtendedAttribute;
        }
        try validateIdentifier(item.name, false);
        try validateType(doc, item.result);
        try validateObservableArrayUse(doc, item.result, false);
        const resolved_result = resolvedType(doc, item.result, 0);
        if (item.constructor and equal(resolved_result.name, "Promise") and resolved_result.generic_args.len == 1)
            return error.InvalidExtendedAttribute;
        try validateArguments(doc, item.arguments, .platform);
    }
    for (doc.enumerations) |item| try validateIdentifier(item.name, false);
    for (doc.namespaces) |item| {
        subject.* = item.name;
        try rejectNonInterfaceLegacyExtendedAttributes(item.extended_attributes);
        try rejectCallbackOnlyExtendedAttributes(item.extended_attributes);
        try validateExposureAttributes(item.extended_attributes, true, false);
        try validateConditionalAttributeTarget(item.extended_attributes, true);
        if (extendedAttribute(item.extended_attributes, "LegacyTreatNonObjectAsNull") != null) return error.InvalidExtendedAttribute;
        try validateIdentifier(item.name, false);
        try validateNamespaceMembers(doc, item.members);
        try validateConditionalMemberConflicts(item.extended_attributes, item.members);
        try validateMemberExposureSubset(doc, item.extended_attributes, item.members, false);
    }
    for (doc.includes) |item| {
        subject.* = item.target;
        const target_index = interfaceIndex(doc, item.target) orelse return error.UnknownMixin;
        if (doc.interfaces[target_index].mixin) return error.InvalidIncludesTarget;
        var found = false;
        for (doc.interfaces) |candidate| {
            if (candidate.mixin and equal(candidate.name, item.mixin)) {
                found = true;
                break;
            }
        }
        if (!found) return error.UnknownMixin;
    }
}

pub fn analyze(doc: ast.Document) Error!void {
    return analyzeWithAllocator(std.heap.page_allocator, doc);
}

test "accept any number of partial declarations for one definition" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parser = @import("parser.zig");
    try analyze(try parser.parseDocument(arena.allocator(), "interface X {}; partial interface X { attribute long a; }; partial interface X { attribute long b; };" ++
        "dictionary D {}; partial dictionary D { long a; }; partial dictionary D { long b; };" ++
        "namespace N {}; partial namespace N { undefined a(); }; partial namespace N { undefined b(); };"));
    try std.testing.expectError(error.DuplicateMember, analyze(try parser.parseDocument(arena.allocator(), "interface X {}; partial interface X { attribute long a; }; partial interface X { attribute long a; };")));
    try std.testing.expectError(error.DuplicateDictionaryMember, analyze(try parser.parseDocument(arena.allocator(), "dictionary D {}; partial dictionary D { long a; }; partial dictionary D { long a; };")));
}

test "accept specification extended attributes only on their own targets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parser = @import("parser.zig");
    try analyze(try parser.parseDocument(arena.allocator(), "[Exposed=Window, Transferable] interface X { [HTMLConstructor] constructor(); [ReflectURL] attribute USVString src; [WebGLHandlesContextLoss] boolean isLost(); };"));
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(try parser.parseDocument(arena.allocator(), "interface X { [ReflectURL] undefined f(); };")));
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(try parser.parseDocument(arena.allocator(), "interface X { [NotAnAttribute] attribute long a; };")));
}

test "exposure to a shared global name covers its narrower globals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parser = @import("parser.zig");
    const globals = "[Global=(Worker,ServiceWorker), Exposed=ServiceWorker] interface SW {}; [Global=Window, Exposed=Window] interface Window {};";
    try analyze(try parser.parseDocument(arena.allocator(), globals ++ "[Exposed=(Window,Worker)] interface X {}; [Exposed=ServiceWorker] partial interface X {};"));
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(try parser.parseDocument(arena.allocator(), globals ++ "[Exposed=Window] interface X {}; [Exposed=ServiceWorker] partial interface X {};")));
}

test "detect duplicate interfaces and duplicate members" {
    const no_members: []const ast.Member = &.{};
    try std.testing.expectError(error.DuplicateInterface, analyze(.{ .interfaces = &.{
        .{ .name = "A", .members = no_members },
        .{ .name = "A", .members = no_members },
    } }));
    const members: []const ast.Member = &.{
        .{ .attribute = .{ .name = "count", .ty = .{ .name = "long" }, .readonly = false } },
        .{ .attribute = .{ .name = "count", .ty = .{ .name = "long" }, .readonly = true } },
    };
    try std.testing.expectError(error.DuplicateMember, analyze(.{ .interfaces = &.{.{ .name = "A", .members = members }} }));
}

test "reject invalid references and nullable undefined" {
    const members: []const ast.Member = &.{
        .{ .operation = .{ .name = "f", .result = .{ .name = "undefined", .nullable = true }, .arguments = &.{} } },
    };
    try std.testing.expectError(error.InvalidNullableVoid, analyze(.{ .interfaces = &.{.{ .name = "A", .members = members }} }));
    const unknown: []const ast.Member = &.{
        .{ .attribute = .{ .name = "value", .ty = .{ .name = "Missing" }, .readonly = false } },
    };
    try std.testing.expectError(error.UnknownType, analyze(.{ .interfaces = &.{.{ .name = "A", .members = unknown }} }));
}

test "validate generic and union types" {
    const source = "interface X { (DOMString or long) value(sequence<long> values); };";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parser = @import("parser.zig");
    const doc = try parser.parseDocument(arena.allocator(), source);
    try analyze(doc);
}

test "reject indistinguishable and any union members" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const numeric_overlap = try parser.parseDocument(arena.allocator(), "interface X { attribute (long or double) value; }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(numeric_overlap));
    const any_union = try parser.parseDocument(arena.allocator(), "interface X { attribute (any or DOMString) value; }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(any_union));
    const callback_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { DOMString value; }; callback Handler = undefined(); typedef (Handler or Options) ValidUnion; ");
    try analyze(callback_dictionary);
    const legacy_callback_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { DOMString value; }; [LegacyTreatNonObjectAsNull] callback Handler = undefined(); typedef (Handler or Options) InvalidUnion; ");
    try std.testing.expectError(error.InvalidUnion, analyze(legacy_callback_dictionary));
}

test "validate generic arity" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const invalid = try parser.parseDocument(arena.allocator(), "interface X { sequence<long, long> bad(); }; ");
    try std.testing.expectError(error.InvalidGenericArity, analyze(invalid));
    const valid = try parser.parseDocument(arena.allocator(), "interface Y { Promise<long> ok(); record<DOMString, long> pair(); }; ");
    try analyze(valid);
}

test "reject ambiguous optional overloads and invalid records" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ambiguous = try parser.parseDocument(arena.allocator(), "interface X { undefined f(optional long value); undefined f(long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(ambiguous));
    const invalid_record = try parser.parseDocument(arena.allocator(), "interface X { undefined f(record<long, DOMString> value); }; ");
    try std.testing.expectError(error.InvalidRecordKey, analyze(invalid_record));
}

test "apply WHATWG distinguishability categories to overloads" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const numeric = try parser.parseDocument(arena.allocator(), "interface X { undefined f(long value); undefined f(double value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(numeric));
    const numeric_string = try parser.parseDocument(arena.allocator(), "interface X { undefined f(long value); undefined f(DOMString value); }; ");
    try analyze(numeric_string);
    const union_overlap = try parser.parseDocument(arena.allocator(), "interface X { undefined f((long or DOMString) value); undefined f(long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(union_overlap));
    const nullable_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface Obj {}; interface X { undefined f(Obj? value); undefined f(optional Options value = {}); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(nullable_dictionary));
    const callback_nullable_union = try parser.parseDocument(arena.allocator(), "callback Handler = undefined(); callback interface Listener { undefined handleEvent(); }; interface X { attribute (Handler or Listener)? value; }; ");
    try analyze(callback_nullable_union);
    const nullable_callback_overloads = try parser.parseDocument(arena.allocator(), "callback Handler = undefined(); callback interface Listener { undefined handleEvent(); }; interface X { undefined f(DOMString? value); undefined f(Listener listener); undefined g(DOMString? value); undefined g(Handler handler); }; ");
    try analyze(nullable_callback_overloads);
    const callback_interface_dictionary = try parser.parseDocument(arena.allocator(), "callback interface Listener { undefined handleEvent(); }; dictionary Options {}; interface X { undefined f(Listener value); undefined f(optional Options options = {}); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(callback_interface_dictionary));
}

test "reject typedef and dictionary inheritance cycles" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const typedef_cycle = try parser.parseDocument(arena.allocator(), "typedef B A; typedef A B;");
    try std.testing.expectError(error.TypedefCycle, analyze(typedef_cycle));
    const dictionary_cycle = try parser.parseDocument(arena.allocator(), "dictionary A : B {}; dictionary B : A {};");
    try std.testing.expectError(error.InvalidDictionaryInheritanceCycle, analyze(dictionary_cycle));
}

test "reject required dictionary defaults and invalid enum defaults" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const required_default = try parser.parseDocument(arena.allocator(), "dictionary Options { required long count = 1; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(required_default));
    const enum_default = try parser.parseDocument(arena.allocator(), "enum Color { \"red\", \"blue\" }; dictionary Options { Color color = \"green\"; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(enum_default));
    const type_default = try parser.parseDocument(arena.allocator(), "dictionary Options { DOMString name = 1; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(type_default));
    const nullable_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface X { undefined f(Options? value); }; ");
    try std.testing.expectError(error.InvalidNullableDictionary, analyze(nullable_dictionary));
}

test "validate special literals and constants" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface Numbers { const double a = .5; const unrestricted double b = -Infinity; const unrestricted double c = NaN; }; ");
    try analyze(valid);
    const invalid = try parser.parseDocument(arena.allocator(), "interface Numbers { const boolean a = 1; }; ");
    try std.testing.expectError(error.InvalidConstantValue, analyze(invalid));
    const restricted_special = try parser.parseDocument(arena.allocator(), "interface Numbers { const double a = -Infinity; }; ");
    try std.testing.expectError(error.InvalidConstantValue, analyze(restricted_special));
    const non_nullable_object = try parser.parseDocument(arena.allocator(), "dictionary Options { object value = null; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(non_nullable_object));
}

test "reject out of range integer defaults and constants" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { byte count = 128; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(dictionary));
    const constant = try parser.parseDocument(arena.allocator(), "interface Values { const octet count = -1; }; ");
    try std.testing.expectError(error.InvalidConstantValue, analyze(constant));
    const valid_hex = try parser.parseDocument(arena.allocator(), "interface Values { const unsigned short count = 0xFFFF; }; ");
    try analyze(valid_hex);
}

test "validate async iterable, namespace and collection restrictions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const async_invalid = try parser.parseDocument(arena.allocator(), "interface X { async_iterable<long>(long value); }; ");
    try std.testing.expectError(error.InvalidAsyncIterableArguments, analyze(async_invalid));
    const async_multiple_optional = try parser.parseDocument(arena.allocator(), "interface X { async_iterable<long>(optional long offset, optional DOMString mode, optional boolean reverse); }; ");
    try analyze(async_multiple_optional);
    const namespace_invalid = try parser.parseDocument(arena.allocator(), "namespace N { attribute long value; }; ");
    try std.testing.expectError(error.InvalidNamespaceMember, analyze(namespace_invalid));
    const collections_invalid = try parser.parseDocument(arena.allocator(), "interface X { iterable<long>; setlike<long>; }; ");
    try std.testing.expectError(error.MultipleCollectionDeclarations, analyze(collections_invalid));
}

test "validate generated collection member surfaces" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface IterableSurface { iterable<long>; static undefined values(); }; " ++
        "interface AsyncSurface { async_iterable<long>(optional long limit); static undefined values(); }; " ++
        "interface MapSurface { maplike<DOMString, long>; undefined clear(); MapSurface set(DOMString key, long value); }; " ++
        "interface SetSurface { readonly setlike<long>; undefined clear(); }; ");
    try analyze(valid);

    const iterable_collision = try parser.parseDocument(arena.allocator(), "interface X { iterable<long>; undefined values(); }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(iterable_collision));

    const async_variadic = try parser.parseDocument(arena.allocator(), "interface X { async_iterable<long>(long... values); }; ");
    try std.testing.expectError(error.InvalidAsyncIterableArguments, analyze(async_variadic));

    const map_attribute = try parser.parseDocument(arena.allocator(), "interface X { maplike<DOMString, long>; attribute long entries; }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(map_attribute));

    const set_operation = try parser.parseDocument(arena.allocator(), "interface X { setlike<long>; undefined has(long value); }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(set_operation));

    const inherited_collision = try parser.parseDocument(arena.allocator(), "interface Parent { undefined keys(); }; interface Child : Parent { readonly maplike<DOMString, long>; }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(inherited_collision));

    const indexed_collision = try parser.parseDocument(arena.allocator(), "interface X { maplike<DOMString, long>; getter long (unsigned long index); }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(indexed_collision));

    const inherited_member = try parser.parseDocument(arena.allocator(), "interface Parent { maplike<DOMString, long>; }; interface Child : Parent { undefined entries(); }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(inherited_member));

    const inherited_mixin_member = try parser.parseDocument(arena.allocator(), "interface Parent { maplike<DOMString, long>; }; interface mixin M { undefined entries(); }; interface Child : Parent {}; Child includes M; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(inherited_mixin_member));

    const partial_collision = try parser.parseDocument(arena.allocator(), "interface Split { maplike<DOMString, long>; }; partial interface Split { attribute long entries; }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(partial_collision));

    const partial_operation = try parser.parseDocument(arena.allocator(), "interface Split { maplike<DOMString, long>; }; partial interface Split { Split set(DOMString key, long value); }; ");
    try analyze(partial_operation);

    const own_signature = try parser.parseDocument(arena.allocator(), "interface Split { maplike<DOMString, long>; }; partial interface Split { undefined set(DOMString key, (long or sequence<long>) value); }; ");
    try analyze(own_signature);

    const wrong_arity = try parser.parseDocument(arena.allocator(), "interface Split { maplike<DOMString, long>; }; partial interface Split { undefined set(DOMString key); }; ");
    try std.testing.expectError(error.InvalidCollectionOperation, analyze(wrong_arity));

    const partial_collections = try parser.parseDocument(arena.allocator(), "interface Split { maplike<DOMString, long>; }; partial interface Split { setlike<long>; }; ");
    try std.testing.expectError(error.MultipleCollectionDeclarations, analyze(partial_collections));
}

test "validate global interface structural restrictions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "[Global=Window, Exposed=Window] interface Window { getter any(DOMString name); }; ");
    try analyze(valid);

    const named_setter = try parser.parseDocument(arena.allocator(), "[Global=Window, Exposed=Window] interface Window { getter any(DOMString name); setter undefined(DOMString name, any value); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(named_setter));
    const indexed_getter = try parser.parseDocument(arena.allocator(), "[Global=Window, Exposed=Window] interface Window { getter any(unsigned long index); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(indexed_getter));
    const constructor = try parser.parseDocument(arena.allocator(), "[Global=Window, Exposed=Window] interface Window { constructor(); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(constructor));
    const descendant = try parser.parseDocument(arena.allocator(), "[Global=Window, Exposed=Window] interface Window {}; interface Child : Window {}; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(descendant));
    const missing_exposure = try parser.parseDocument(arena.allocator(), "[Global=Window] interface Window { getter any(DOMString name); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(missing_exposure));
    const inherited_global = try parser.parseDocument(arena.allocator(), "interface Parent {}; [Global=Window, Exposed=Window] interface Window : Parent { getter any(DOMString name); }; ");
    // As with DedicatedWorkerGlobalScope, a global interface may inherit.
    try analyze(inherited_global);
    const inherited_override = try parser.parseDocument(arena.allocator(), "[LegacyOverrideBuiltIns, Exposed=Window] interface Parent { getter any(DOMString name); }; [Global=Window, Exposed=Window] interface Window : Parent {}; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(inherited_override));
    const partial_without_getter = try parser.parseDocument(arena.allocator(), "interface Window {}; [Global=Window, Exposed=Window] partial interface Window { undefined f(); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(partial_without_getter));
}

test "validate exposure subsets and overload attribute consistency" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "[Exposed=(Window,Worker)] interface X { [Exposed=(Window,Worker)] undefined f(long value); [Exposed=(Window,Worker)] undefined f(DOMString value); }; ");
    try analyze(valid);
    const missing_owner = try parser.parseDocument(arena.allocator(), "interface X { [Exposed=Window] undefined f(); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(missing_owner));
    const outside_owner = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface X { [Exposed=Worker] undefined f(); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(outside_owner));
    const mismatched_overload = try parser.parseDocument(arena.allocator(), "[Exposed=(Window,Worker)] interface X { [Exposed=Window] undefined f(long value); [Exposed=Worker] undefined f(DOMString value); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(mismatched_overload));
    const mismatched_secure = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface X { [SecureContext] undefined f(long value); undefined f(DOMString value); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(mismatched_secure));
}

test "validate partial and mixin exposure sets at the declaration boundary" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid_partial = try parser.parseDocument(arena.allocator(), "[Exposed=(Window,Worker)] interface Surface {}; " ++
        "partial interface Surface { [Exposed=Window] undefined paint(); }; ");
    try analyze(valid_partial);

    const valid_partial_owner = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface Surface {}; " ++
        "partial interface Surface { [Exposed=Window] undefined paint(); }; ");
    try analyze(valid_partial_owner);

    const invalid_partial_owner = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface Surface {}; " ++
        "[Exposed=Worker] partial interface Surface { undefined paint(); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(invalid_partial_owner));

    const invalid_partial_member = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface Surface {}; " ++
        "partial interface Surface { [Exposed=Worker] undefined paint(); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(invalid_partial_member));

    const valid_mixin = try parser.parseDocument(arena.allocator(), "[Exposed=(Window,Worker)] interface mixin SurfaceMixin { [Exposed=Window] undefined paint(); }; ");
    try analyze(valid_mixin);

    const mixin_member_exposure = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface mixin SurfaceMixin { [Exposed=Worker] undefined paint(); }; ");
    try analyze(mixin_member_exposure);
}

test "validate namespace overloads and constant values" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "namespace N { const unsigned short version = 0xFFFF; undefined f(long value); undefined f(DOMString value); }; ");
    try analyze(valid);
    const duplicate = try parser.parseDocument(arena.allocator(), "namespace N { undefined f(long value); undefined f(long other); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate));
    const invalid_constant = try parser.parseDocument(arena.allocator(), "namespace N { const octet version = -1; }; ");
    try std.testing.expectError(error.InvalidConstantValue, analyze(invalid_constant));
}

test "reject collection declarations inherited across interfaces" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inherited_iterable = try parser.parseDocument(arena.allocator(), "interface Parent { iterable<long>; }; interface Child : Parent { readonly maplike<DOMString, long>; }; ");
    try std.testing.expectError(error.ConflictingCollectionDeclarations, analyze(inherited_iterable));
    const inherited_async = try parser.parseDocument(arena.allocator(), "interface Parent { async_iterable<long>; }; interface Child : Parent { setlike<long>; }; ");
    try std.testing.expectError(error.ConflictingCollectionDeclarations, analyze(inherited_async));
}

test "reject semantic name and enum collisions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cross_kind = try parser.parseDocument(arena.allocator(), "interface Shared {}; dictionary Shared {}; ");
    try std.testing.expectError(error.DuplicateDefinition, analyze(cross_kind));
    const duplicate_enum = try parser.parseDocument(arena.allocator(), "enum Color { \"red\", \"red\" }; ");
    try std.testing.expectError(error.DuplicateEnumValue, analyze(duplicate_enum));
    const invalid_target = try parser.parseDocument(arena.allocator(), "interface mixin M {}; interface mixin N {}; M includes N; ");
    try std.testing.expectError(error.InvalidIncludesTarget, analyze(invalid_target));
}

test "reject inherited and recursive dictionary members" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inherited_duplicate = try parser.parseDocument(arena.allocator(), "dictionary Parent { DOMString value; }; dictionary Child : Parent { long value; }; ");
    try std.testing.expectError(error.DuplicateDictionaryMember, analyze(inherited_duplicate));
    const direct_cycle = try parser.parseDocument(arena.allocator(), "dictionary Node { Node child; }; ");
    try std.testing.expectError(error.InvalidDictionaryMemberCycle, analyze(direct_cycle));
    const typedef_cycle = try parser.parseDocument(arena.allocator(), "dictionary Node { Alias child; }; typedef Node Alias; ");
    try std.testing.expectError(error.InvalidDictionaryMemberCycle, analyze(typedef_cycle));
}

test "reject invalid optional argument defaults and record keys" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const required_default = try parser.parseDocument(arena.allocator(), "interface X { undefined f(long value = 1); }; ");
    try std.testing.expectError(error.InvalidArgumentDefault, analyze(required_default));
    const variadic_optional = try parser.parseDocument(arena.allocator(), "interface X { undefined f(optional long... values); }; ");
    try std.testing.expectError(error.InvalidArgumentOrder, analyze(variadic_optional));
    const nullable_key = try parser.parseDocument(arena.allocator(), "interface X { attribute record<DOMString?, long> values; }; ");
    try std.testing.expectError(error.InvalidRecordKey, analyze(nullable_key));
}

test "enforce dictionary argument optional defaults" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const missing_optional = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface X { undefined f(Options options); }; ");
    try std.testing.expectError(error.InvalidArgumentDefault, analyze(missing_optional));
    const optional_without_default = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface X { undefined f(optional Options options); }; ");
    try std.testing.expectError(error.InvalidArgumentDefault, analyze(optional_without_default));
    const valid = try parser.parseDocument(arena.allocator(), "dictionary Options {}; dictionary Required { required long count; }; interface X { undefined f(optional Options options = {}, Required required); undefined g(optional (Options or DOMString) options = {}); }; ");
    try analyze(valid);
    const required_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Required { required long count; }; interface X { undefined f(Required options); }; ");
    try analyze(required_dictionary);
}

test "resolve typedefs for nullable dictionaries and defaults" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "dictionary Options {}; typedef Options OptionsAlias; dictionary Config { OptionsAlias value = {}; }; ");
    try analyze(valid);
    const invalid_nullable = try parser.parseDocument(arena.allocator(), "dictionary Options {}; typedef Options OptionsAlias; dictionary Config { OptionsAlias? value = null; }; ");
    try std.testing.expectError(error.InvalidNullableDictionary, analyze(invalid_nullable));
}

test "reject namespace and mixin names as value types" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const mixin_type = try parser.parseDocument(arena.allocator(), "interface mixin M {}; interface X { attribute M value; }; ");
    try std.testing.expectError(error.UnknownType, analyze(mixin_type));
    const namespace_type = try parser.parseDocument(arena.allocator(), "namespace N {}; interface X { attribute N value; }; ");
    try std.testing.expectError(error.UnknownType, analyze(namespace_type));
}

test "enforce nullable type restrictions from WHATWG" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const nullable_any = try parser.parseDocument(arena.allocator(), "interface X { attribute any? value; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_any));
    const nullable_promise = try parser.parseDocument(arena.allocator(), "interface X { attribute Promise<long>? value; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_promise));
    const nullable_observable = try parser.parseDocument(arena.allocator(), "interface X { attribute ObservableArray<long>? value; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_observable));
    const nullable_union_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface X { attribute (Options or long)? value; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_union_dictionary));
}

test "enforce ObservableArray element and applicability restrictions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface Valid { attribute ObservableArray<long> writable; readonly attribute ObservableArray<long?> nullable; " ++
        "attribute ObservableArray<(boolean or long)> unionValue; attribute ObservableArray<[Clamp] octet> clamped; }; ");
    try analyze(valid);

    const dictionary_element = try parser.parseDocument(arena.allocator(), "dictionary Options {}; interface X { attribute ObservableArray<Options> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayType, analyze(dictionary_element));
    const sequence_element = try parser.parseDocument(arena.allocator(), "interface X { attribute ObservableArray<sequence<boolean>> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayType, analyze(sequence_element));
    const record_element = try parser.parseDocument(arena.allocator(), "interface X { attribute ObservableArray<record<DOMString, boolean>> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayType, analyze(record_element));
    const nested_element = try parser.parseDocument(arena.allocator(), "interface X { attribute ObservableArray<ObservableArray<boolean>> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayType, analyze(nested_element));

    const operation_result = try parser.parseDocument(arena.allocator(), "interface X { Promise<ObservableArray<boolean>> value(); }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(operation_result));
    const operation_argument = try parser.parseDocument(arena.allocator(), "interface X { undefined value(ObservableArray<boolean> value); }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(operation_argument));
    const union_use = try parser.parseDocument(arena.allocator(), "interface X { attribute (DOMString or ObservableArray<boolean>) value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(union_use));
    const static_attribute = try parser.parseDocument(arena.allocator(), "interface X { static attribute ObservableArray<boolean> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(static_attribute));
    const dictionary_member = try parser.parseDocument(arena.allocator(), "dictionary Options { ObservableArray<boolean> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(dictionary_member));
    const namespace_attribute = try parser.parseDocument(arena.allocator(), "namespace X { readonly attribute ObservableArray<boolean> value; }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(namespace_attribute));
    const iterable_value = try parser.parseDocument(arena.allocator(), "interface X { iterable<ObservableArray<boolean>>; }; ");
    try std.testing.expectError(error.InvalidObservableArrayUse, analyze(iterable_value));
}

test "validate special operation signatures and uniqueness" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface Indexed { attribute unsigned long length; getter DOMString (unsigned long index); setter undefined (unsigned long index, DOMString value); }; ");
    try analyze(valid);
    const optional_getter = try parser.parseDocument(arena.allocator(), "interface X { getter DOMString (optional DOMString name); }; ");
    try std.testing.expectError(error.InvalidSpecialOperation, analyze(optional_getter));
    const duplicate_getter = try parser.parseDocument(arena.allocator(), "interface X { getter DOMString (DOMString first); getter DOMString (DOMString second); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate_getter));
    const setter_without_getter = try parser.parseDocument(arena.allocator(), "interface X { setter undefined (DOMString name, DOMString value); }; ");
    try std.testing.expectError(error.MissingSpecialGetter, analyze(setter_without_getter));
}

test "merge partial interface overload and special-operation sets" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid_overloads = try parser.parseDocument(arena.allocator(), "interface Split { undefined select(long value); }; " ++
        "partial interface Split { undefined select(DOMString value); }; ");
    try analyze(valid_overloads);

    const duplicate_overload = try parser.parseDocument(arena.allocator(), "interface Split { undefined select(long value); }; " ++
        "partial interface Split { undefined select(long other); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate_overload));

    const cross_fragment_pair = try parser.parseDocument(arena.allocator(), "interface Indexed { getter DOMString (unsigned long index); }; " ++
        "partial interface Indexed { setter undefined (unsigned long index, DOMString value); }; ");
    try analyze(cross_fragment_pair);

    const duplicate_getter = try parser.parseDocument(arena.allocator(), "interface Indexed { getter DOMString (unsigned long index); }; " ++
        "partial interface Indexed { getter DOMString (unsigned long other); }; ");
    try std.testing.expectError(error.DuplicateSpecialOperation, analyze(duplicate_getter));

    const duplicate_to_json = try parser.parseDocument(arena.allocator(), "interface Json { object toJSON(); }; " ++
        "partial interface Json { object toJSON(); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate_to_json));
}

test "validate numeric annotated type attributes" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface X { undefined f([Clamp] long value, [EnforceRange] octet other); }; ");
    try analyze(valid);
    const non_numeric = try parser.parseDocument(arena.allocator(), "interface X { undefined f([Clamp] DOMString value); }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(non_numeric));
    const conflicting = try parser.parseDocument(arena.allocator(), "interface X { undefined f([Clamp, EnforceRange] long value); }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(conflicting));
    const readonly = try parser.parseDocument(arena.allocator(), "interface X { readonly attribute [Clamp] long value; }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(readonly));
}

test "accept optional arguments before required arguments" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface OptionalConstraints { undefined foo(optional byte arg1, byte arg2); }; ");
    try analyze(valid);
}

test "check variadic overload tails without out of bounds access" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const duplicate = try parser.parseDocument(arena.allocator(), "interface Variadic { undefined foo(long first, DOMString... rest); undefined foo(long first, DOMString... other); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate));
}

test "validate buffer source type qualifiers" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface Buffers { undefined resizable([AllowResizable] ArrayBufferView value); undefined shared([AllowShared] ArrayBufferView value); undefined both([AllowResizable, AllowShared] Uint8Array value); }; ");
    try analyze(valid);
    const invalid_resizable = try parser.parseDocument(arena.allocator(), "interface Buffers { undefined bad([AllowResizable] DOMString value); }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(invalid_resizable));
    const invalid_shared = try parser.parseDocument(arena.allocator(), "interface Buffers { undefined bad([AllowShared] ArrayBuffer value); }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(invalid_shared));
}

test "enforce callback interface operation and exposure rules" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "callback interface EventListener { undefined handleEvent(object event); }; [Exposed=Window] callback interface WithConstant { const long version = 1; undefined invoke(); }; ");
    try analyze(valid);
    const no_operation = try parser.parseDocument(arena.allocator(), "callback interface Empty {}; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(no_operation));
    const two_operations = try parser.parseDocument(arena.allocator(), "callback interface Many { undefined first(); undefined second(); }; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(two_operations));
    const hidden_constant = try parser.parseDocument(arena.allocator(), "callback interface Hidden { const long version = 1; undefined invoke(); }; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(hidden_constant));
    const callback_inheritance = try parser.parseDocument(arena.allocator(), "callback interface Parent { undefined invoke(); }; callback interface Child : Parent { undefined invoke(); }; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(callback_inheritance));
    const ordinary_inheritance = try parser.parseDocument(arena.allocator(), "callback interface Parent { undefined invoke(); }; interface Child : Parent {}; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(ordinary_inheritance));
}

test "validate exposure attribute forms" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(
        arena.allocator(),
        "[Exposed=Window] interface X {}; [Exposed=(Window,Worker)] interface Y {}; [Exposed=*] interface Z {}; [Exposed=Window, Global=(Window,Worker)] interface GlobalInterface {}; ",
    );
    try analyze(valid);
    const mixin_member_exposure = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface mixin M { [Exposed=Worker] undefined f(); }; ");
    try analyze(mixin_member_exposure);
    const duplicate = try parser.parseDocument(arena.allocator(), "[Exposed=(Window,Window)] interface X {}; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(duplicate));
    const invalid_wildcard = try parser.parseDocument(arena.allocator(), "[Global=*] interface X {}; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(invalid_wildcard));
    const invalid_target = try parser.parseDocument(arena.allocator(), "[Exposed=Window] dictionary Options {}; ");
    try std.testing.expectError(error.InvalidExposedAttribute, analyze(invalid_target));
}

test "validate operation and attribute extended attribute applicability" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(
        arena.allocator(),
        "interface Target { attribute DOMString value; }; interface X { [PutForwards=value] readonly attribute Target target; [NewObject] Target make(); [NewObject] Promise<Target> makeAsync(); [Default] object toJSON(); }; ",
    );
    try analyze(valid);
    const invalid_new_object = try parser.parseDocument(arena.allocator(), "interface X { [NewObject] DOMString make(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_new_object));
    const invalid_put_forwards = try parser.parseDocument(arena.allocator(), "interface Target {}; interface X { [PutForwards=value] attribute Target target; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_put_forwards));
    const invalid_default = try parser.parseDocument(arena.allocator(), "interface X { [Default=foo] object toJSON(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_default));
    const invalid_secure_context = try parser.parseDocument(arena.allocator(), "[SecureContext=Window] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_secure_context));
}

test "validate SameObject and Replaceable attribute applicability" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(
        arena.allocator(),
        "interface Target {}; interface X { [SameObject] readonly attribute Target target; [SameObject] readonly attribute object objectValue; [Replaceable] readonly attribute DOMString value; }; ",
    );
    try analyze(valid);
    const invalid_same_object = try parser.parseDocument(arena.allocator(), "interface X { [SameObject] readonly attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_same_object));
    const invalid_replaceable = try parser.parseDocument(arena.allocator(), "interface X { [Replaceable] attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_replaceable));
    const invalid_combination = try parser.parseDocument(arena.allocator(), "interface Target {}; interface X { [PutForwards=value, Replaceable] readonly attribute Target target; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_combination));
}

test "validate legacy extended attribute applicability" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(
        arena.allocator(),
        "callback Handler = undefined(DOMString value); [LegacyTreatNonObjectAsNull] callback NullableHandler = undefined(DOMString value); interface X { [LegacyLenientSetter] readonly attribute DOMString lenient; [LegacyLenientThis] attribute DOMString thisValue; [Unscopable] attribute DOMString hidden; [Unscopable] undefined call(); [LegacyUnforgeable] readonly attribute DOMString own; [LegacyUnforgeable] undefined unforgeableCall(); }; ",
    );
    try analyze(valid);
    const invalid_lenient_setter = try parser.parseDocument(arena.allocator(), "interface X { [LegacyLenientSetter] attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_lenient_setter));
    const invalid_lenient_this = try parser.parseDocument(arena.allocator(), "interface X { [LegacyLenientThis] static attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_lenient_this));
    const invalid_unscopable = try parser.parseDocument(arena.allocator(), "namespace X { [Unscopable] readonly attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unscopable));
    const invalid_unforgeable = try parser.parseDocument(arena.allocator(), "interface X { [LegacyUnforgeable] static undefined call(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unforgeable));
    const invalid_callback_only = try parser.parseDocument(arena.allocator(), "[LegacyTreatNonObjectAsNull] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_callback_only));
}

test "validate legacy type and named property applicability" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(
        arena.allocator(),
        "interface Strings { attribute [LegacyNullToEmptyString] DOMString owner; attribute [LegacyNullToEmptyString] USVString label; undefined setName([LegacyNullToEmptyString] DOMString value); }; [LegacyOverrideBuiltIns] interface Named { getter DOMString lookup(DOMString name); }; interface Split {}; [LegacyOverrideBuiltIns] partial interface Split { getter DOMString lookup(DOMString name); }; [LegacyUnenumerableNamedProperties] interface Hidden { getter DOMString lookup(DOMString name); };",
    );
    try analyze(valid);

    const invalid_type = try parser.parseDocument(arena.allocator(), "interface X { attribute [LegacyNullToEmptyString] long value; }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(invalid_type));
    const invalid_nullable = try parser.parseDocument(arena.allocator(), "interface X { attribute [LegacyNullToEmptyString] DOMString? value; }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(invalid_nullable));
    const invalid_type_shape = try parser.parseDocument(arena.allocator(), "interface X { attribute [LegacyNullToEmptyString=legacy] DOMString value; }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(invalid_type_shape));
    const invalid_member_target = try parser.parseDocument(arena.allocator(), "interface X { [LegacyNullToEmptyString] attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_member_target));

    const invalid_override_no_getter = try parser.parseDocument(arena.allocator(), "[LegacyOverrideBuiltIns] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_override_no_getter));
    const invalid_override_global = try parser.parseDocument(arena.allocator(), "[LegacyOverrideBuiltIns, Global=(Window)] interface X { getter DOMString lookup(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_override_global));
    const invalid_override_partial = try parser.parseDocument(arena.allocator(), "interface X {}; [LegacyOverrideBuiltIns] partial interface X { attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_override_partial));
    const invalid_override_member = try parser.parseDocument(arena.allocator(), "interface X { [LegacyOverrideBuiltIns] getter DOMString lookup(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_override_member));

    const invalid_unenumerable_no_getter = try parser.parseDocument(arena.allocator(), "[LegacyUnenumerableNamedProperties] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unenumerable_no_getter));
    const invalid_unenumerable_partial = try parser.parseDocument(arena.allocator(), "interface X {}; [LegacyUnenumerableNamedProperties] partial interface X { getter DOMString lookup(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unenumerable_partial));
    const invalid_unenumerable_derived = try parser.parseDocument(arena.allocator(), "[LegacyUnenumerableNamedProperties] interface Base { getter DOMString lookup(DOMString name); }; [LegacyUnenumerableNamedProperties] interface Child : Base { getter DOMString lookup(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unenumerable_derived));
    const invalid_unenumerable_member = try parser.parseDocument(arena.allocator(), "interface X { [LegacyUnenumerableNamedProperties] getter DOMString lookup(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_unenumerable_member));
}

test "validate stringifier rules across mixins and inheritance" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface mixin Printable { stringifier DOMString to_text(); }; interface X {}; X includes Printable;");
    try analyze(valid);
    const invalid_type = try parser.parseDocument(arena.allocator(), "interface X { stringifier attribute long value; }; ");
    try std.testing.expectError(error.InvalidStringifier, analyze(invalid_type));
    const invalid_duplicate = try parser.parseDocument(arena.allocator(), "interface X { stringifier; }; partial interface X { stringifier attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidStringifier, analyze(invalid_duplicate));
    const invalid_inherited = try parser.parseDocument(arena.allocator(), "interface Parent { stringifier; }; interface Child : Parent { stringifier; }; ");
    try std.testing.expectError(error.InvalidStringifier, analyze(invalid_inherited));
}

test "validate inherited attribute restrictions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const valid = try parser.parseDocument(arena.allocator(), "interface Legacy { inherit attribute DOMString value; }; ");
    try analyze(valid);
    const invalid = try parser.parseDocument(arena.allocator(), "interface Legacy { inherit readonly attribute DOMString value; }; ");
    try std.testing.expectError(error.InvalidInheritedAttribute, analyze(invalid));
}

test "reject reserved definition and member identifiers" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const reserved_definition = try parser.parseDocument(arena.allocator(), "interface constructor {}; ");
    try std.testing.expectError(error.InvalidIdentifier, analyze(reserved_definition));
    const reserved_operation = try parser.parseDocument(arena.allocator(), "interface X { stringifier DOMString toString(); }; ");
    try std.testing.expectError(error.InvalidIdentifier, analyze(reserved_operation));
}

test "validate callback functions constructors and grouped callback overloads" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const accepted = try parser.parseDocument(arena.allocator(), "interface Target {}; callback constructor MakeTarget = Target (unsigned long value); callback Handler = undefined(); [Exposed=Window] callback interface Listener { undefined handle(DOMString value); undefined handle(Listener value); const long kind = 1; }; interface Uses { attribute MakeTarget? factory; undefined call(Handler handler); }; ");
    try std.testing.expect(accepted.callbacks[0].constructor);
    try std.testing.expect(!accepted.callbacks[1].constructor);
    try analyze(accepted);

    const constructor_legacy = try parser.parseDocument(arena.allocator(), "[LegacyTreatNonObjectAsNull] callback constructor MakeTarget = object (); ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(constructor_legacy));
    const distinct_operations = try parser.parseDocument(arena.allocator(), "callback interface Listener { undefined first(); undefined second(); }; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(distinct_operations));
    const callback_attribute = try parser.parseDocument(arena.allocator(), "callback interface Listener { attribute boolean enabled; }; ");
    try std.testing.expectError(error.InvalidCallbackInterface, analyze(callback_attribute));
}

test "apply callback and dictionary distinguishability categories" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const accepted = try parser.parseDocument(arena.allocator(), "dictionary Options { required long value; }; callback Handler = undefined(); interface X { undefined use(Handler value); undefined use(Options value); }; ");
    try analyze(accepted);

    const treated_as_null = try parser.parseDocument(arena.allocator(), "dictionary Options { required long value; }; [LegacyTreatNonObjectAsNull] callback Handler = undefined(); interface X { undefined use(Handler value); undefined use(Options value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(treated_as_null));
    const callback_interface_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { required long value; }; callback interface Listener { undefined handle(); }; typedef (Listener or Options) InvalidUnion; ");
    try std.testing.expectError(error.InvalidUnion, analyze(callback_interface_dictionary));
}

test "validate residual callback and legacy interface attribute matrices" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const accepted = try parser.parseDocument(arena.allocator(), "namespace LegacyAPI {}; [Exposed=Window, LegacyFactoryFunction=MakeTarget(unsigned long value)] interface FactoryTarget {}; [LegacyNamespace=LegacyAPI] interface Namespaced {}; [Exposed=Window, LegacyWindowAlias=(AliasOne,AliasTwo)] interface Aliased {}; [Exposed=Window, LegacyNoInterfaceObject] interface Hidden {}; [Exposed=Window] interface Conditional { [CrossOriginIsolated] undefined secret(); }; [Exposed=Window, CrossOriginIsolated] callback interface IsolatedListener { undefined handle(); }; ");
    try analyze(accepted);

    const invalid_factory_shape = try parser.parseDocument(arena.allocator(), "[LegacyFactoryFunction=MakeTarget] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_factory_shape));
    const invalid_factory_global = try parser.parseDocument(arena.allocator(), "[Global=Window, LegacyFactoryFunction=MakeTarget(unsigned long value)] interface X { getter any(DOMString name); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_factory_global));
    const invalid_namespace = try parser.parseDocument(arena.allocator(), "[LegacyNamespace=Missing] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_namespace));
    const invalid_no_object_constructor = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyNoInterfaceObject] interface X { constructor(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_no_object_constructor));
    const invalid_no_object_static = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyNoInterfaceObject] interface X { static undefined make(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_no_object_static));
    const invalid_no_object_inheritance = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyNoInterfaceObject] interface Parent {}; interface Child : Parent {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_no_object_inheritance));
    const invalid_alias_exposure = try parser.parseDocument(arena.allocator(), "[Exposed=Worker, LegacyWindowAlias=Alias] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_alias_exposure));
    const invalid_alias_count = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyWindowAlias=A, LegacyWindowAlias=B] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_alias_count));
    const invalid_alias_conflict = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyWindowAlias=A, LegacyNoInterfaceObject] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_alias_conflict));
    const invalid_cross_target = try parser.parseDocument(arena.allocator(), "[CrossOriginIsolated] dictionary Options {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_cross_target));
    const invalid_cross_overlap = try parser.parseDocument(arena.allocator(), "[Exposed=Window, CrossOriginIsolated] interface X { [CrossOriginIsolated] undefined f(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_cross_overlap));
    const invalid_cross_inheritance = try parser.parseDocument(arena.allocator(), "[Exposed=Window, CrossOriginIsolated] interface Parent {}; [Exposed=Window] interface Child : Parent {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_cross_inheritance));
    const invalid_namespace_no_object = try parser.parseDocument(arena.allocator(), "namespace LegacyAPI {}; [LegacyNamespace=LegacyAPI, LegacyNoInterfaceObject] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_namespace_no_object));
}

test "resolve typedefs for overload distinguishability and nullable restrictions" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const distinct = try parser.parseDocument(arena.allocator(), "typedef long Count; typedef DOMString Name; interface X { undefined f(Count value); undefined f(Name value); }; ");
    try analyze(distinct);

    const duplicate = try parser.parseDocument(arena.allocator(), "typedef long Count; interface X { undefined f(Count value); undefined f(long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(duplicate));

    const nullable_promise = try parser.parseDocument(arena.allocator(), "typedef Promise<long> Pending; interface X { attribute Pending? value; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_promise));

    const undefined_alias = try parser.parseDocument(arena.allocator(), "typedef undefined MaybeNothing; interface X { undefined f(MaybeNothing value); }; ");
    try std.testing.expectError(error.InvalidUndefinedArgument, analyze(undefined_alias));

    const duplicate_union = try parser.parseDocument(arena.allocator(), "typedef long Count; interface X { attribute (Count or long) value; }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(duplicate_union));
}

test "validate operation defaults and PutForwards target surfaces" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface Target { attribute DOMString value; }; interface X { [PutForwards=value] readonly attribute Target target; [Default] object toJSON(); [NewObject] Promise<Target> make(); }; ");
    try analyze(valid);

    const partial_target = try parser.parseDocument(arena.allocator(), "interface Target {}; partial interface Target { attribute DOMString value; }; interface X { [PutForwards=value] readonly attribute Target target; }; ");
    try analyze(partial_target);

    const partial_json = try parser.parseDocument(arena.allocator(), "interface Json {}; partial interface Json { object toJSON(); }; interface X { Json toJSON(); }; ");
    try analyze(partial_json);

    const missing_target = try parser.parseDocument(arena.allocator(), "interface Target { attribute DOMString value; }; interface X { [PutForwards=missing] readonly attribute Target target; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(missing_target));

    const readonly_target = try parser.parseDocument(arena.allocator(), "interface Target { readonly attribute DOMString value; }; interface X { [PutForwards=value] readonly attribute Target target; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(readonly_target));

    const invalid_default_name = try parser.parseDocument(arena.allocator(), "interface X { [Default] object other(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_default_name));

    const new_promise = try parser.parseDocument(arena.allocator(), "interface X { [NewObject] Promise<DOMString> make(); }; ");
    try analyze(new_promise);

    const invalid_argument_default = try parser.parseDocument(arena.allocator(), "interface X { undefined f(optional long value = \"wrong\"); }; ");
    try std.testing.expectError(error.InvalidArgumentDefault, analyze(invalid_argument_default));
}

test "validate enum and callback constructor semantic shapes" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const empty_enum = try parser.parseDocument(arena.allocator(), "enum Empty {}; ");
    try std.testing.expectError(error.InvalidEnumeration, analyze(empty_enum));

    const invalid_constructor = try parser.parseDocument(arena.allocator(), "callback constructor Factory = Promise<DOMString> (); ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_constructor));
}

test "run independent Gecko and WHATWG semantic matrix" {
    const parser = @import("parser.zig");
    const Case = struct { source: []const u8, accepted: bool };
    const cases = [_]Case{
        .{ .source = "dictionary AnyDefaults { any number = 1; any text = \"ok\"; any flag = true; };", .accepted = true },
        .{ .source = "interface StaticAndInstance { static long thing1(); undefined thing1(); };", .accepted = true },
        .{ .source = "interface OptionalRequired { undefined f(optional long first, long second); undefined f(DOMString first, DOMString second); };", .accepted = true },
        .{ .source = "interface LegacyCaller { legacycaller any (long value); };", .accepted = true },
        .{ .source = "interface AttributeConflict { const byte thing1 = 1; readonly attribute long thing1; };", .accepted = false },
        .{ .source = "interface OperationAttributeConflict { void thing1(); static readonly attribute long thing1; };", .accepted = false },
        .{ .source = "namespace Duplicate {}; namespace Duplicate {};", .accepted = false },
        .{ .source = "typedef long Count; typedef DOMString Count;", .accepted = false },
        .{ .source = "typedef DOMString? Maybe; interface X { attribute (Maybe or long) value; };", .accepted = false },
        .{ .source = "interface LegacyCaller { legacycaller any (long value); legacycaller any (DOMString value); };", .accepted = false },
        .{ .source = "interface MixinParent {}; interface mixin MixinChild {}; interface X : MixinChild {};", .accepted = false },
        .{ .source = "interface X { static getter DOMString (DOMString name); };", .accepted = false },
    };

    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            if (case.accepted) return err;
            continue;
        };
        if (case.accepted) {
            try analyze(document);
        } else {
            analyze(document) catch continue;
            try std.testing.expect(false);
        }
    }
}

test "run pinned overload and target applicability matrix" {
    // Matrix derived from WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d
    // distinguishability/overloading rules and Gecko bootstrap
    // e2c6354c87ff8366ceaea959a7726221ca630341 parser families:
    // test_overload.py, test_extended_attributes.py, test_union.py,
    // test_dictionary.py and test_constructor.py.
    const parser = @import("parser.zig");
    const Case = struct { source: []const u8, accepted: bool };
    const cases = [_]Case{
        .{ .source = "interface X { undefined f(long first, object second); undefined f(DOMString first, object second); };", .accepted = true },
        .{ .source = "interface X { undefined f(long first, DOMString second); undefined f(DOMString first, object second); };", .accepted = true },
        .{ .source = "interface Circle { constructor(); constructor(long radius); };", .accepted = true },
        .{ .source = "interface X { DOMString toJSON(); };", .accepted = true },
        .{ .source = "interface X { readonly attribute Promise<DOMString> pending; };", .accepted = true },
        .{ .source = "interface Leaf { attribute DOMString value; }; interface Middle { [PutForwards=value] readonly attribute Leaf leaf; }; interface Root { [PutForwards=leaf] readonly attribute Middle middle; };", .accepted = true },
        .{ .source = "callback Handler = undefined(); interface X { undefined f(object value); undefined f(Handler value); };", .accepted = false },
        .{ .source = "interface X { undefined f(object value); undefined f(sequence<long> value); };", .accepted = false },
        .{ .source = "interface X { undefined f(long value); undefined f(bigint value); };", .accepted = false },
        .{ .source = "interface X { Promise<long> f(long value); undefined f(DOMString value); };", .accepted = false },
        .{ .source = "interface X { constructor(optional long value); constructor(long value); };", .accepted = false },
        .{ .source = "interface X { undefined f(long value); }; partial interface X { undefined f(DOMString value); };", .accepted = true },
        .{ .source = "interface X {}; partial interface X { constructor(); };", .accepted = true },
        .{ .source = "interface A { [PutForwards=b] readonly attribute B b; }; interface B { [PutForwards=a] readonly attribute A a; };", .accepted = false },
        .{ .source = "interface X { attribute (long or DOMString) value; };", .accepted = true },
        .{ .source = "interface X { attribute Promise<DOMString> pending; };", .accepted = false },
        .{ .source = "interface X { [SameObject] undefined call(); };", .accepted = false },
        .{ .source = "interface X { [NewObject] const long value = 1; };", .accepted = false },
        .{ .source = "interface X { static attribute long prototype; };", .accepted = false },
        .{ .source = "interface X { Promise<long> toJSON(); };", .accepted = false },
    };

    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            if (case.accepted) return err;
            continue;
        };
        if (case.accepted) {
            try analyze(document);
        } else {
            analyze(document) catch continue;
            try std.testing.expect(false);
        }
    }
}

test "run pinned legacy exposure collection and bigint matrix" {
    // Independent matrix derived from WHATWG Web IDL extended-attribute,
    // iterable and bigint rules pinned at 99ebca57cfef5f0e751c4171e46bff011b52278d,
    // plus Gecko parser families at e2c6354c87ff8366ceaea959a7726221ca630341:
    // test_extended_attributes.py, test_interface_maplikesetlikeiterable.py,
    // test_argument_identifier_conflicts.py and test_overload.py.
    const parser = @import("parser.zig");
    const Case = struct { source: []const u8, accepted: bool, expected: ?Error = null };
    const cases = [_]Case{
        .{ .source = "[Exposed=Window] interface X { getter any(DOMString name); };", .accepted = true },
        .{ .source = "[LegacyOverrideBuiltIns] interface X { getter any(DOMString name); };", .accepted = true },
        .{ .source = "[LegacyOverrideBuiltIns] interface X { getter any(long name); };", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[Exposed=Window, Exposed=Worker] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "interface X { iterable<long>(optional long limit); };", .accepted = false, .expected = error.InvalidIterableArguments },
        .{ .source = "interface X { async_iterable<long>(optional long limit); };", .accepted = true },
        .{ .source = "interface X { async_iterable<long>(optional long first, optional long second); };", .accepted = true },
        .{ .source = "interface X { const bigint value = 0x12345678901234567890; }; dictionary D { bigint value = -0x12345678901234567890; };", .accepted = true },
        .{ .source = "interface X { const bigint value = 1.5; };", .accepted = false, .expected = error.InvalidConstantValue },
        .{ .source = "callback Handler = undefined(); dictionary Options { required long value; }; interface X { undefined f(Handler value); undefined f(Options value); };", .accepted = true },
        .{ .source = "[LegacyTreatNonObjectAsNull] callback Handler = undefined(); dictionary Options { required long value; }; interface X { undefined f(Handler value); undefined f(Options value); };", .accepted = false, .expected = error.InvalidOverload },
    };

    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            if (case.accepted) return err;
            continue;
        };
        if (case.accepted) {
            try analyze(document);
        } else if (case.expected) |expected| {
            try std.testing.expectError(expected, analyze(document));
        } else {
            analyze(document) catch continue;
            try std.testing.expect(false);
        }
    }
}

test "whatwg.extended_attributes.CrossOriginIsolated and SecureContext" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "[Exposed=Window, CrossOriginIsolated] interface Isolated {}; " ++
        "[Exposed=Window, SecureContext] interface Secure {}; " ++
        "[Exposed=Window] interface Members { [CrossOriginIsolated] undefined isolated(); [SecureContext] undefined secure(); }; ");
    try analyze(valid);

    const redundant_interface = try parser.parseDocument(arena.allocator(), "[Exposed=Window, CrossOriginIsolated, SecureContext] interface X {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(redundant_interface));
    const redundant_member = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface X { [CrossOriginIsolated, SecureContext] undefined f(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(redundant_member));
    const secure_parent = try parser.parseDocument(arena.allocator(), "[Exposed=Window, SecureContext] interface Parent {}; [Exposed=Window] interface Child : Parent {}; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(secure_parent));
    const cross_owner_member = try parser.parseDocument(arena.allocator(), "[Exposed=Window, CrossOriginIsolated] interface X { [SecureContext] undefined f(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(cross_owner_member));
}

test "whatwg.js-promise-examples and CrossOriginIsolated/Default examples preserve binding constraints" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const cross_origin_example = try parser.parseDocument(arena.allocator(), "typedef any Result; typedef double DOMHighResTimeStamp; " ++
        "[Exposed=Window] interface ExampleFeature { " ++
        "Promise<Result> calculateNotSoSecretResult(); " ++
        "[CrossOriginIsolated] Promise<Result> calculateSecretResult(); " ++
        "[CrossOriginIsolated] readonly attribute boolean secretBoolean; " ++
        "}; " ++
        "[Exposed=Window, CrossOriginIsolated] interface HighResolutionTimer { DOMHighResTimeStamp getHighResolutionTime(); }; " ++
        "[CrossOriginIsolated] interface mixin Snapshotable { Promise<boolean> snap(); }; " ++
        "ExampleFeature includes Snapshotable; " ++
        "interface mixin Loggable { Promise<boolean> log(); }; " ++
        "ExampleFeature includes Loggable; ");
    try analyze(cross_origin_example);

    const default_example = try parser.parseDocument(arena.allocator(), "[Exposed=Window] interface Animal { attribute DOMString name; attribute unsigned short age; [Default] object toJSON(); }; " ++
        "[Exposed=Window] interface Human : Animal { attribute Dog? pet; [Default] object toJSON(); }; " ++
        "[Exposed=Window] interface Dog : Animal { attribute DOMString? breed; }; ");
    try analyze(default_example);
}

test "whatwg.types.idl-undefined boolean numeric strings object symbol and async-iterable-type matrix" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const primitive_surface = try parser.parseDocument(arena.allocator(), "interface PrimitiveTypes { " ++
        "undefined acceptUndefined(); " ++
        "boolean acceptBoolean(boolean value); " ++
        "byte acceptByte(byte value); " ++
        "octet acceptOctet(octet value); " ++
        "short acceptShort(short value); " ++
        "unsigned short acceptUnsignedShort(unsigned short value); " ++
        "long acceptLong(long value); " ++
        "unsigned long acceptUnsignedLong(unsigned long value); " ++
        "long long acceptLongLong(long long value); " ++
        "unsigned long long acceptUnsignedLongLong(unsigned long long value); " ++
        "float acceptFloat(float value); " ++
        "unrestricted float acceptUnrestrictedFloat(unrestricted float value); " ++
        "double acceptDouble(double value); " ++
        "unrestricted double acceptUnrestrictedDouble(unrestricted double value); " ++
        "DOMString acceptDOMString(DOMString value); " ++
        "ByteString acceptByteString(ByteString value); " ++
        "USVString acceptUSVString(USVString value); " ++
        "object acceptObject(object value); " ++
        "symbol acceptSymbol(symbol value); " ++
        "}; " ++
        "interface AsyncTypes { async_iterable<long>; }; ");
    try analyze(primitive_surface);

    const invalid_async_shape = try parser.parseDocument(arena.allocator(), "interface InvalidAsyncTypes { async_iterable<long>(long... values); }; ");
    try std.testing.expectError(error.InvalidAsyncIterableArguments, analyze(invalid_async_shape));
}

test "whatwg.extended_attributes.Global partial interface and gecko.parser.test_constructor_global.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface Window {}; [Global=Window, Exposed=Window] partial interface Window { getter any(DOMString name); }; ");
    try analyze(valid);

    const missing_getter = try parser.parseDocument(arena.allocator(), "interface Window {}; [Global=Window, Exposed=Window] partial interface Window { undefined f(); }; ");
    try std.testing.expectError(error.InvalidGlobalAttribute, analyze(missing_getter));
}

test "gecko.parser.test_prototype_ident.py and gecko.parser.test_attr_sequence_type.py resolve special operation typedefs" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "typedef unsigned long Index; typedef DOMString Key; typedef undefined Void; " ++
        "interface Indexed { getter DOMString (Index index); setter Void (Index index, DOMString value); }; " ++
        "interface Named { getter DOMString (Key key); setter Void (Key key, DOMString value); deleter Void (Key key); }; ");
    try analyze(valid);

    const nullable_index = try parser.parseDocument(arena.allocator(), "typedef unsigned long Index; interface X { getter DOMString (Index? index); }; ");
    try std.testing.expectError(error.InvalidSpecialOperation, analyze(nullable_index));
    const wrong_result = try parser.parseDocument(arena.allocator(), "typedef DOMString Text; interface X { setter Text (DOMString key, DOMString value); }; ");
    try std.testing.expectError(error.InvalidSpecialOperation, analyze(wrong_result));
}

test "gecko.parser.test_argument_identifier_conflicts.py and gecko.parser.test_union_as_length_attr.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const duplicate_argument = try parser.parseDocument(arena.allocator(), "interface X { undefined f(DOMString attribute, long attribute); }; ");
    try std.testing.expectError(error.DuplicateArgument, analyze(duplicate_argument));
    const union_length = try parser.parseDocument(arena.allocator(), "interface X { attribute (unsigned long or DOMString) length; }; ");
    try analyze(union_length);
    const ambiguous_length = try parser.parseDocument(arena.allocator(), "interface X { undefined f((unsigned long or DOMString) value); undefined f(unsigned long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(ambiguous_length));
}

test "whatwg.types.idl-frozen-array, whatwg.types.idl-promise and gecko.parser.test_empty_sequence_default_value.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "dictionary Options { FrozenArray<long> values = []; sequence<DOMString> names = []; Promise<long> pending; }; " ++
        "interface X { undefined f(optional FrozenArray<long> values = []); }; ");
    try analyze(valid);

    const invalid_default = try parser.parseDocument(arena.allocator(), "dictionary Options { FrozenArray<long> values = {}; }; ");
    try std.testing.expectError(error.InvalidDictionaryDefault, analyze(invalid_default));
    const nullable_promise = try parser.parseDocument(arena.allocator(), "interface X { attribute Promise<long>? pending; }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_promise));
}

test "whatwg.extended_attributes.LegacyFactoryFunction allows multiple declarations" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const document = try parser.parseDocument(arena.allocator(), "[Exposed=Window, LegacyFactoryFunction=Audio(DOMString src), LegacyFactoryFunction=AudioWithFlags(DOMString src, long flags)] interface X {}; ");
    try analyze(document);
}

test "whatwg.js_type_mapping_sections.js-nullable-type resolves typedef defaults" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const document = try parser.parseDocument(arena.allocator(), "typedef DOMString? MaybeString; dictionary Options { MaybeString value = null; }; ");
    try analyze(document);
}

test "whatwg.sections.js-maplike rejects inherited generated-name conflicts" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const attribute_conflict = try parser.parseDocument(arena.allocator(), "interface Parent { maplike<DOMString, long>; }; interface Child : Parent { attribute long get; }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(attribute_conflict));

    const typedef_index_conflict = try parser.parseDocument(arena.allocator(), "typedef unsigned long Index; interface Parent { setlike<DOMString>; }; interface Child : Parent { getter DOMString (Index index); }; ");
    try std.testing.expectError(error.InvalidCollectionMember, analyze(typedef_index_conflict));
}

test "whatwg.sections.js-attributes rejects mutable Promise attributes" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const mutable_promise = try parser.parseDocument(arena.allocator(), "interface X { attribute Promise<long> value; }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(mutable_promise));
}

test "whatwg.sections.idl-constants, whatwg.sections.js-constants and gecko.parser.test_const.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface Constants { const long answer = 42; const double fraction = .5; const bigint large = 0x12345678901234567890; }; ");
    try analyze(valid);

    const reserved_length = try parser.parseDocument(arena.allocator(), "interface Constants { const long length = 1; }; ");
    try std.testing.expectError(error.InvalidIdentifier, analyze(reserved_length));
    const reserved_name = try parser.parseDocument(arena.allocator(), "interface Constants { const long name = 1; }; ");
    try std.testing.expectError(error.InvalidIdentifier, analyze(reserved_name));
    const reserved_prototype = try parser.parseDocument(arena.allocator(), "interface Constants { const long prototype = 1; }; ");
    try std.testing.expectError(error.InvalidIdentifier, analyze(reserved_prototype));

    try std.testing.expectError(error.UnexpectedToken, parser.parseDocument(arena.allocator(), "interface Constants { const double value = 1e+; }; "));
}

test "whatwg semantic token and algorithm matrix" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    // WHATWG value-of-integer-token, decimal-token-value and
    // value-of-string-literal cases.  These are kept as source-backed
    // constants so the scanner and semantic boundary are exercised together.
    const literals = try parser.parseDocument(arena.allocator(), "enum Choice { \"ok\", \"other\" }; " ++
        "interface Literals { const unsigned long decimal = 077; const unsigned long hexadecimal = 0x2a; " ++
        "const long negative = -128; const double fraction = 1.25e+2; const double leading = .5; " ++
        "undefined choose(optional Choice value = \"ok\"); undefined bytes(optional ByteString value = \"caf\xC3\xA9\"); }; ");
    try analyze(literals);
    try std.testing.expect(isNumericLiteral("077"));
    try std.testing.expect(isNumericLiteral("0x2a"));
    try std.testing.expect(isNumericLiteral("-1.25e+2"));
    try std.testing.expect(!isNumericLiteral("1+2"));
    try std.testing.expect(!isNumericLiteral("09"));
    try std.testing.expect(isStringLiteral("\"escaped\\quote\""));
    try std.testing.expect(!isStringLiteral("\"unterminated"));
    try std.testing.expect(!isStringLiteral("\"embedded\"quote\""));
    try std.testing.expect(isByteStringLiteral("\"caf\xC3\xA9\""));
    try std.testing.expect(!isByteStringLiteral("\"wide:\xC4\x80\""));
    const float_overflow = try parser.parseDocument(arena.allocator(), "interface Literals { const float value = 3.5e38; }; ");
    try std.testing.expectError(error.InvalidConstantValue, analyze(float_overflow));

    // WHATWG toJSON and effective-overload-set rules share the same semantic
    // pass.  The accepted and rejected pairs are intentionally independent of
    // the broader corpus so the algorithm anchors have direct evidence.
    const json_and_overloads = try parser.parseDocument(arena.allocator(), "interface Json { object toJSON(); }; interface Overloads { undefined f(long value); undefined f(DOMString value); }; ");
    try analyze(json_and_overloads);
    const mixin_json = try parser.parseDocument(arena.allocator(), "interface JsonHost {}; interface mixin JsonSurface { object toJSON(); }; JsonHost includes JsonSurface; interface Uses { JsonHost toJSON(); }; ");
    try analyze(mixin_json);
    const bad_json = try parser.parseDocument(arena.allocator(), "interface Json { Promise<long> toJSON(); }; ");
    try std.testing.expectError(error.InvalidOperation, analyze(bad_json));
    const bad_overloads = try parser.parseDocument(arena.allocator(), "interface Overloads { undefined f(optional long value); undefined f(long value); }; ");
    try std.testing.expectError(error.InvalidOverload, analyze(bad_overloads));
    const overload_shapes = try parser.parseDocument(arena.allocator(), "interface Overloads { constructor(); constructor(long value); undefined variadic(long first, DOMString... rest); undefined separate(long first, boolean second); }; ");
    try analyze(overload_shapes);

    // Union distinguishability and [Clamp]/[EnforceRange] are the semantic
    // portions of the unnamed union and annotated-type algorithm blocks.
    const union_and_annotations = try parser.parseDocument(arena.allocator(), "interface Types { undefined use((long or DOMString) value); undefined numeric([Clamp] long value, [EnforceRange] octet other); }; ");
    try analyze(union_and_annotations);
    const nullable_member_union = try parser.parseDocument(arena.allocator(), "interface Types { undefined use((long? or DOMString) value); }; ");
    try analyze(nullable_member_union);
    const multiple_nullable_members = try parser.parseDocument(arena.allocator(), "interface Types { undefined use((long? or DOMString?) value); }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(multiple_nullable_members));
    const bad_union = try parser.parseDocument(arena.allocator(), "interface Types { undefined use((any or DOMString) value); }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(bad_union));
    const bad_annotation = try parser.parseDocument(arena.allocator(), "interface Types { undefined numeric([Clamp] DOMString value); }; ");
    try std.testing.expectError(error.InvalidTypeExtendedAttribute, analyze(bad_annotation));
    const bad_byte_string = try parser.parseDocument(arena.allocator(), "interface Types { undefined text(optional ByteString value = \"wide:\xC4\x80\"); }; ");
    try std.testing.expectError(error.InvalidArgumentDefault, analyze(bad_byte_string));
}

test "whatwg semantic section behavior matrix" {
    const parser = @import("parser.zig");
    const Case = struct {
        section: []const u8,
        source: []const u8,
        accepted: bool = true,
        expected: ?Error = null,
    };
    const cases = [_]Case{
        .{ .section = "idl-names", .source = "interface constructor {};", .accepted = false, .expected = error.InvalidIdentifier },
        .{ .section = "idl-interfaces", .source = "interface Parent {}; interface Child : Parent {};" },
        .{ .section = "idl-interface-mixins", .source = "interface Host {}; interface mixin Features { attribute DOMString label; }; Host includes Features;" },
        .{ .section = "using-mixins-and-partials", .source = "interface Host {}; partial interface Host { attribute long value; };" },
        .{ .section = "idl-callback-interfaces", .source = "callback interface Listener { undefined handleEvent(object event); };" },
        .{ .section = "idl-members", .source = "interface Duplicate { attribute long value; attribute DOMString value; };", .accepted = false, .expected = error.DuplicateMember },
        .{ .section = "idl-attributes", .source = "interface Target {}; interface Attributes { [SameObject] readonly attribute Target target; };" },
        .{ .section = "idl-operations", .source = "interface Operations { undefined call(long value); undefined call(DOMString value); };" },
        .{ .section = "idl-tojson-operation", .source = "interface Json { object toJSON(); };" },
        .{ .section = "idl-stringifiers", .source = "interface Strings { stringifier readonly attribute DOMString value; };" },
        .{ .section = "idl-special-operations", .source = "interface Indexed { getter DOMString (unsigned long index); setter undefined (unsigned long index, DOMString value); };" },
        .{ .section = "idl-indexed-properties", .source = "interface Indexed { getter DOMString (unsigned long index); };" },
        .{ .section = "idl-named-properties", .source = "interface Named { getter DOMString (DOMString name); };" },
        .{ .section = "idl-static-attributes-and-operations", .source = "interface Static { static attribute long value; static undefined run(); };" },
        .{ .section = "idl-async-iterable-declaration", .source = "interface Async { async_iterable<DOMString>; };" },
        .{ .section = "idl-namespaces", .source = "namespace MathLike { const long version = 1; undefined run(); };" },
        .{ .section = "idl-dictionaries", .source = "dictionary Options { long count = 1; };" },
        .{ .section = "idl-enums", .source = "enum Color { \"red\", \"blue\" }; interface Palette { undefined use(optional Color color = \"red\"); };" },
        .{ .section = "idl-callback-functions", .source = "callback Handler = undefined(DOMString value); interface Uses { undefined use(Handler handler); };" },
        .{ .section = "idl-typedefs", .source = "typedef long Count; interface Counts { undefined use(Count value); };" },
        .{ .section = "idl-types", .source = "interface Types { attribute (long or DOMString) value; attribute sequence<long> values; };" },
        .{ .section = "idl-extended-attributes", .source = "[Exposed=Window] interface Exposed { undefined run([Clamp] long value); };" },
        .{ .section = "extensibility", .source = "interface Extensible {}; partial interface Extensible { attribute long value; }; interface mixin Extra { attribute DOMString label; }; Extensible includes Extra;" },
        .{ .section = "priv-sec", .source = "[Exposed=Window, SecureContext] interface SecureSurface {}; [Exposed=Window, CrossOriginIsolated] interface IsolatedSurface {};" },
        .{ .section = "ArrayBufferView", .source = "interface Buffers { undefined use(ArrayBufferView value); };" },
        .{ .section = "BufferSource", .source = "interface Buffers { undefined use(BufferSource value); };" },
        .{ .section = "AllowSharedBufferSource", .source = "interface Buffers { undefined use([AllowShared] Uint8Array value); };" },
        .{ .section = "Function and VoidFunction", .source = "interface Callbacks { undefined call(Function callback); undefined notify(VoidFunction callback); };" },
        .{ .section = "referencing", .source = "typedef DOMString Label; interface Referencing { Label label(); };" },
    };

    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            if (!case.accepted and case.expected == null) continue;
            std.debug.print("{s}: parser error {s}\n", .{ case.section, @errorName(err) });
            try std.testing.expect(false);
            continue;
        };
        if (case.accepted) {
            analyze(document) catch |err| {
                std.debug.print("{s}: semantic error {s}\n", .{ case.section, @errorName(err) });
                try std.testing.expect(false);
            };
        } else {
            try std.testing.expectError(case.expected orelse error.InvalidExtendedAttribute, analyze(document));
        }
    }
}

test "whatwg.extended_attributes.LegacyUnforgeable, whatwg.extended_attributes.Unscopable and gecko.parser.test_unenumerable_own_properties.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const inherited_getter = try parser.parseDocument(arena.allocator(), "[LegacyOverrideBuiltIns] interface Child { getter any(DOMString name); }; ");
    try analyze(inherited_getter);

    const inconsistent_overload = try parser.parseDocument(arena.allocator(), "interface X { [LegacyUnforgeable] undefined call(); undefined call(long value); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(inconsistent_overload));
    const static_unforgeable = try parser.parseDocument(arena.allocator(), "interface X { [LegacyUnforgeable] static undefined call(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(static_unforgeable));
    const static_unscopable = try parser.parseDocument(arena.allocator(), "interface X { [Unscopable] static undefined call(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(static_unscopable));
    const shadowed_unforgeable = try parser.parseDocument(arena.allocator(), "interface Base { [LegacyUnforgeable] readonly attribute DOMString value; }; interface Child : Base { undefined value(); }; ");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(shadowed_unforgeable));
}

test "whatwg.types.idl-callback-function, whatwg.types.idl-union and whatwg.types.idl-nullable-type matrices" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const distinguishable_union = try parser.parseDocument(arena.allocator(), "callback Handler = undefined(); interface X { undefined use((Handler or DOMString) value); }; ");
    try analyze(distinguishable_union);

    const treated_as_null = try parser.parseDocument(arena.allocator(), "[LegacyTreatNonObjectAsNull] callback Handler = undefined(); dictionary Options { required long value; }; interface X { undefined use((Handler or Options) value); }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(treated_as_null));

    const nullable_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { long value; }; interface X { undefined use(Options? value); }; ");
    try std.testing.expectError(error.InvalidNullableDictionary, analyze(nullable_dictionary));

    const nullable_union_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options { required long value; }; interface X { undefined use((Options or DOMString)? value); }; ");
    try std.testing.expectError(error.InvalidNullableType, analyze(nullable_union_dictionary));
}

test "whatwg.sections.idl-maplike, whatwg.sections.idl-setlike and gecko.parser.test_interface_maplikesetlikeiterable.py" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "interface Map { maplike<DOMString, long>; Map set(DOMString key, long value); boolean delete(DOMString key); undefined clear(); }; interface Set { setlike<DOMString>; Set add(DOMString value); boolean delete(DOMString value); undefined clear(); }; ");
    try analyze(valid);

    const conflicting_collection = try parser.parseDocument(arena.allocator(), "interface X { maplike<DOMString, long>; iterable<DOMString>; }; ");
    try std.testing.expectError(error.MultipleCollectionDeclarations, analyze(conflicting_collection));
}

test "enforce aggregate attribute contexts and collection override signatures" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "typedef FrozenArray<sequence<long>> Nested; interface X { attribute Nested values; }; " ++
        "interface Map { maplike<DOMString, long>; Map set(DOMString key, long value); boolean delete(DOMString key); undefined clear(); }; " ++
        "interface Set { setlike<DOMString>; Set add(DOMString value); boolean delete(DOMString value); undefined clear(); }; ");
    try analyze(valid);

    const sequence_attribute = try parser.parseDocument(arena.allocator(), "interface X { attribute sequence<long> values; }; ");
    try analyze(sequence_attribute);
    const record_attribute = try parser.parseDocument(arena.allocator(), "typedef record<DOMString, long> Entries; interface X { attribute Entries values; }; ");
    try analyze(record_attribute);
    const async_sequence_attribute = try parser.parseDocument(arena.allocator(), "interface X { attribute async_sequence<long> values; }; ");
    try std.testing.expectError(error.InvalidAttributeType, analyze(async_sequence_attribute));

    const wrong_clear_shape = try parser.parseDocument(arena.allocator(), "interface Set { setlike<DOMString>; undefined clear(long extra); }; ");
    try std.testing.expectError(error.InvalidCollectionOperation, analyze(wrong_clear_shape));
}

test "enforce value and pair iterable indexed-property contracts" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid_value = try parser.parseDocument(arena.allocator(), "interface Indexed { getter DOMString (unsigned long index); iterable<DOMString>; }; ");
    try analyze(valid_value);
    const wrong_value = try parser.parseDocument(arena.allocator(), "interface Indexed { getter DOMString (unsigned long index); iterable<long>; }; ");
    try std.testing.expectError(error.InvalidIterableDeclaration, analyze(wrong_value));
    const pair_with_index = try parser.parseDocument(arena.allocator(), "interface Indexed { getter DOMString (unsigned long index); iterable<DOMString, long>; }; ");
    try std.testing.expectError(error.InvalidIterableDeclaration, analyze(pair_with_index));
    const valid_pair = try parser.parseDocument(arena.allocator(), "interface Pairs { iterable<DOMString, long>; }; ");
    try analyze(valid_pair);
}

test "large residual Gecko and WHATWG semantic matrix" {
    const parser = @import("parser.zig");
    const Case = struct { source: []const u8, accepted: bool, expected: ?Error = null };
    const cases = [_]Case{
        .{ .source = "[Exposed=Window] interface X {};", .accepted = true },
        .{ .source = "[Constructor] interface X {};", .accepted = true },
        .{ .source = "typedef long Count; interface X { undefined f([Clamp] Count value); };", .accepted = true },
        .{ .source = "typedef unsigned long Count; interface X { undefined f([EnforceRange] Count value); };", .accepted = true },
        .{ .source = "interface X { [Reflect] attribute DOMString title; };", .accepted = true },
        .{ .source = "interface X { [TreatNullAs=EmptyString] attribute DOMString title; };", .accepted = true },
        .{ .source = "[Exposed=Window, Global=Window] interface Window { getter any(DOMString name); };", .accepted = true },
        .{ .source = "[Exposed=(Window,Worker), Global=(Window,Worker)] interface Window { getter any(DOMString name); };", .accepted = true },
        .{ .source = "interface X { stringifier readonly attribute DOMString value; };", .accepted = true },
        .{ .source = "[LegacyTreatNonObjectAsNull] callback Handler = undefined();", .accepted = true },
        .{ .source = "interface X { [LegacyLenientThis] undefined call(); };", .accepted = true },
        .{ .source = "[Bogus] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[Default] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[Reflect] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[TreatNullAs=EmptyString] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[Constructor] dictionary X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[LegacyNamespace=NS] dictionary X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "interface X { undefined f([Clamp] DOMString value); };", .accepted = false, .expected = error.InvalidTypeExtendedAttribute },
        .{ .source = "interface X { undefined f([Clamp, EnforceRange] long value); };", .accepted = false, .expected = error.InvalidTypeExtendedAttribute },
        .{ .source = "interface X { undefined f([Clamp=foo] long value); };", .accepted = false, .expected = error.InvalidTypeExtendedAttribute },
        .{ .source = "interface X { undefined f([AllowShared] long value); };", .accepted = false, .expected = error.InvalidTypeExtendedAttribute },
        .{ .source = "interface X { [Reflect=foo] attribute DOMString title; };", .accepted = true },
        .{ .source = "interface X { [TreatNullAs=EmptyString] attribute DOMString? title; };", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "interface X { stringifier attribute DOMString value; };", .accepted = true },
        .{ .source = "[Global=Window] interface Window { getter any(DOMString name); };", .accepted = false, .expected = error.InvalidGlobalAttribute },
        .{ .source = "[LegacyFactoryFunction] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[LegacyWindowAlias=A] interface X {};", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[LegacyNoInterfaceObject] interface X { constructor(); };", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "interface X { getter undefined(DOMString name); };", .accepted = false, .expected = error.InvalidSpecialOperation },
        .{ .source = "interface X { stringifier DOMString stringify(long value); };", .accepted = false, .expected = error.InvalidStringifier },
        .{ .source = "interface X { static object toJSON(); };", .accepted = false, .expected = error.InvalidOperation },
        .{ .source = "interface X { [Reflect] undefined call(); };", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "interface X { [TreatNullAs=EmptyString] attribute long value; };", .accepted = false, .expected = error.InvalidExtendedAttribute },
        .{ .source = "[LegacyTreatNonObjectAsNull=bad] callback Handler = undefined();", .accepted = false, .expected = error.InvalidExtendedAttribute },
    };

    for (cases) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), case.source) catch |err| {
            if (case.accepted) return err;
            continue;
        };
        if (case.accepted) {
            try analyze(document);
        } else {
            try std.testing.expectError(case.expected orelse error.InvalidExtendedAttribute, analyze(document));
        }
    }
}

test "gecko.parser.test_arraybuffer.py classifies all platform buffer interfaces" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const document = try parser.parseDocument(arena.allocator(), "interface Buffers { " ++
        "attribute ArrayBuffer buffer; attribute SharedArrayBuffer shared; attribute DataView view; " ++
        "attribute ArrayBufferView viewUnion; attribute Int8Array i8; attribute Uint8Array u8; " ++
        "attribute Uint8ClampedArray u8c; attribute Int16Array i16; attribute Uint16Array u16; " ++
        "attribute Int32Array i32; attribute Uint32Array u32; attribute Float16Array f16; " ++
        "attribute Float32Array f32; attribute Float64Array f64; attribute BigInt64Array bi64; " ++
        "attribute BigUint64Array bu64; " ++
        "undefined use(ArrayBuffer value, ArrayBuffer? nullableValue, sequence<ArrayBufferView> values); " ++
        "undefined useTyped(Float16Array value, SharedArrayBuffer? shared); " ++
        "};");
    try analyze(document);
}

test "gecko.parser.test_treatNonCallableAsNull.py validates callback-only applicability" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "[TreatNonCallableAsNull] callback Function = any(any... arguments); " ++
        "interface Events { attribute Function? onfoo; attribute Function onbar; };");
    try analyze(valid);

    const member_attribute = try parser.parseDocument(arena.allocator(), "callback Function = any(any... arguments); interface Events { [TreatNonCallableAsNull] attribute Function onfoo; };");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(member_attribute));

    const interface_attribute = try parser.parseDocument(arena.allocator(), "[TreatNonCallableAsNull] interface Events {};");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(interface_attribute));

    const conflicting = try parser.parseDocument(arena.allocator(), "[TreatNonCallableAsNull, LegacyTreatNonObjectAsNull] callback Function = any(any... arguments);");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(conflicting));
}

test "gecko.parser.test_float_types.py validates the generalized LenientFloat rule" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "typedef unrestricted float Unrestricted; " ++
        "interface Floats { [LenientFloat] attribute float value; " ++
        "[LenientFloat] attribute double other; " ++
        "[LenientFloat] undefined update(Unrestricted value, unrestricted double other); }; ");
    try analyze(valid);

    const wrong_result = try parser.parseDocument(arena.allocator(), "interface Floats { [LenientFloat] long update(unrestricted float value); };");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(wrong_result));

    const no_unrestricted_argument = try parser.parseDocument(arena.allocator(), "interface Floats { [LenientFloat] undefined update(float value); };");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(no_unrestricted_argument));

    const aggregate_argument = try parser.parseDocument(arena.allocator(), "interface Floats { [LenientFloat] undefined update(sequence<unrestricted float> value); };");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(aggregate_argument));

    const readonly_attribute = try parser.parseDocument(arena.allocator(), "interface Floats { [LenientFloat] readonly attribute float value; };");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(readonly_attribute));
}

test "whatwg default and overload matrices cover any aggregates and platform objects" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const valid = try parser.parseDocument(arena.allocator(), "dictionary Options { any objectValue = {}; any sequenceValue = []; }; " ++
        "interface Platform { undefined f(ArrayBuffer value); undefined f(DOMString value); " ++
        "undefined g((SharedArrayBuffer or DOMString) value); }; ");
    try analyze(valid);

    const constructor_overloads = try parser.parseDocument(arena.allocator(), "[Exposed=Window, Constructor(DOMString value), Constructor(long value)] interface Constructible {};");
    try analyze(constructor_overloads);

    const invalid_constructor_value = try parser.parseDocument(arena.allocator(), "[Constructor=Bad] interface Constructible {};");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_constructor_value));

    const invalid_mixin_constructor = try parser.parseDocument(arena.allocator(), "[Constructor] interface mixin ConstructibleMixin {};");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(invalid_mixin_constructor));
}

test "gecko parser fixture matrix keeps independent diagnostics" {
    // These are fixture-level slices from the pinned Gecko parser tests, not
    // aliases for the broad semantic corpus.  Each row retains the upstream
    // fixture id and an exact semantic diagnostic where rejection is expected.
    const parser = @import("parser.zig");
    const Fixture = struct {
        id: []const u8,
        case_name: []const u8,
        source: []const u8,
        expected: ?Error = null,
    };
    const fixtures = [_]Fixture{
        .{
            .id = "gecko.parser.test_argument_keywords.py",
            .case_name = "constructor is a legal argument identifier",
            .source = "interface Foo { undefined foo(object constructor); };",
        },
        .{
            .id = "gecko.parser.test_empty_enum.py",
            .case_name = "empty enum is rejected",
            .source = "enum TestEmptyEnum {};",
            .expected = error.InvalidEnumeration,
        },
        .{
            .id = "gecko.parser.test_enum.py",
            .case_name = "enum values and enum-typed members",
            .source = "enum TestEnum { \"\", \"foo\", \"bar\" }; interface TestEnumInterface { TestEnum doFoo(boolean arg); readonly attribute TestEnum foo; };",
        },
        .{
            .id = "gecko.parser.test_enum.py",
            .case_name = "enum default must be one of its values",
            .source = "enum Enum { \"a\", \"b\", \"c\" }; interface TestInterface { undefined foo(optional Enum e = \"d\"); };",
            .expected = error.InvalidArgumentDefault,
        },
        .{
            .id = "gecko.parser.test_interface_const_identifier_conflicts.py",
            .case_name = "duplicate constant identifier",
            .source = "interface IdentifierConflict { const byte thing1 = 1; const unsigned long thing1 = 1; };",
            .expected = error.DuplicateMember,
        },
        .{
            .id = "gecko.parser.test_interfacemixin.py",
            .case_name = "empty interface mixin",
            .source = "interface mixin Foo {};",
        },
        .{
            .id = "gecko.parser.test_interfacemixin.py",
            .case_name = "mixin members can be included by an interface",
            .source = "interface Interface {}; interface mixin Mixin { attribute short x; }; Interface includes Mixin;",
        },
        .{
            .id = "gecko.parser.test_interfacemixin.py",
            .case_name = "mixin getter is rejected",
            .source = "interface mixin Mixin { getter double (DOMString propertyName); };",
            .expected = error.InvalidMixinMember,
        },
        .{
            .id = "gecko.parser.test_interfacemixin.py",
            .case_name = "mixin cannot be an includes target",
            .source = "interface mixin NotInterface {}; interface mixin Mixin { attribute short x; }; NotInterface includes Mixin;",
            .expected = error.InvalidIncludesTarget,
        },
        .{
            .id = "gecko.parser.test_method.py",
            .case_name = "ordinary optional and variadic methods",
            .source = "interface TestMethods { undefined basic(); static undefined basicStatic(); undefined optionalArg(optional byte? arg1, optional sequence<byte> arg2); undefined variadicArg(byte?... arg1); object getObject(); undefined setAny(any arg1); };",
        },
        .{
            .id = "gecko.parser.test_nullable_equivalency.py",
            .case_name = "nullable primitive, string, object, enum and interface attributes",
            .source = "enum TestEnum { \"Foo\", \"Bar\" }; interface TestInterface { attribute long a; attribute long? b; }; interface TestEnumInterface { attribute TestEnum a; attribute TestEnum? b; }; interface TestObjectInterface { attribute object a; attribute object? b; };",
        },
        .{
            .id = "gecko.parser.test_nullable_equivalency.py",
            .case_name = "nullable Promise is not an equivalent object type",
            .source = "interface TestPromise { readonly attribute Promise<DOMString> a; readonly attribute Promise<DOMString> b; };",
        },
        .{
            .id = "gecko.parser.test_typedef.py",
            .case_name = "typedef aliases resolve in constants and arguments",
            .source = "typedef long mylong; typedef long? mynullablelong; interface Foo { const mylong X = 5; undefined foo(optional mynullablelong arg = 7); undefined bar(optional mynullablelong arg = null); undefined baz(mylong arg); };",
        },
        .{
            .id = "gecko.parser.test_typedef_identifier_conflict.py",
            .case_name = "duplicate typedef identifier",
            .source = "typedef long foo; typedef long foo;",
            .expected = error.DuplicateDefinition,
        },
        .{
            .id = "gecko.parser.test_union_any.py",
            .case_name = "any cannot be a union member",
            .source = "interface AnyNotInUnion { undefined foo((any or DOMString) arg); };",
            .expected = error.InvalidUnion,
        },
        .{
            .id = "gecko.parser.test_variadic_callback.py",
            .case_name = "variadic callback argument",
            .source = "callback TestVariadicCallback = any(any... arguments);",
        },
        .{
            .id = "gecko.parser.test_variadic_constraints.py",
            .case_name = "variadic argument must be last",
            .source = "interface VariadicConstraints1 { undefined foo(byte... arg1, byte arg2); };",
            .expected = error.InvalidArgumentOrder,
        },
        .{
            .id = "gecko.parser.test_variadic_constraints.py",
            .case_name = "variadic argument cannot precede optional argument",
            .source = "interface VariadicConstraints2 { undefined foo(byte... arg1, optional byte arg2); };",
            .expected = error.InvalidArgumentOrder,
        },
        .{
            .id = "gecko.parser.test_variadic_constraints.py",
            .case_name = "variadic argument cannot be optional",
            .source = "interface VariadicConstraints3 { undefined foo(optional byte... arg1); };",
            .expected = error.InvalidArgumentOrder,
        },
        .{
            .id = "gecko.parser.test_variadic_constraints.py",
            .case_name = "variadic argument cannot have a default",
            .source = "interface VariadicConstraints4 { undefined foo(byte... arg1 = 0); };",
            .expected = error.InvalidArgumentDefault,
        },
        .{
            .id = "gecko.parser.test_interface.py",
            .case_name = "interface inheritance",
            .source = "interface Foo {}; interface Bar : Foo {};",
        },
        .{
            .id = "gecko.parser.test_interface.py",
            .case_name = "interface inheritance cycle",
            .source = "interface A : B {}; interface B : A {};",
            .expected = error.InheritanceCycle,
        },
        .{
            .id = "gecko.parser.test_attr.py",
            .case_name = "ordinary and readonly attributes",
            .source = "interface TestAttr { attribute byte b; readonly attribute byte rb; attribute DOMString str; readonly attribute DOMString rstr; attribute object obj; readonly attribute object robj; attribute float f; readonly attribute float rf; };",
        },
        .{
            .id = "gecko.parser.test_attr.py",
            .case_name = "SameObject requires an object-valued attribute",
            .source = "interface A { [SameObject] readonly attribute boolean foo; };",
            .expected = error.InvalidExtendedAttribute,
        },
        .{
            .id = "gecko.parser.test_reflected_attribute.py",
            .case_name = "Reflect applies to a writable attribute",
            .source = "interface Reflected { [Reflect] attribute DOMString title; };",
        },
        .{
            .id = "gecko.parser.test_reflected_attribute.py",
            .case_name = "Reflect cannot apply to an operation",
            .source = "interface Reflected { [Reflect] undefined title(); };",
            .expected = error.InvalidExtendedAttribute,
        },
        .{
            .id = "gecko.parser.test_observableArray.py",
            .case_name = "ObservableArray element types",
            .source = "interface Observable { attribute ObservableArray<long> values; attribute ObservableArray<(boolean or long)> mixed; };",
        },
        .{
            .id = "gecko.parser.test_observableArray.py",
            .case_name = "nullable ObservableArray is rejected",
            .source = "interface Observable { attribute ObservableArray<long>? values; };",
            .expected = error.InvalidNullableType,
        },
    };

    for (fixtures) |fixture| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), fixture.source) catch |err| {
            std.debug.print("{s} ({s}) parser diagnostic: {s}\n", .{ fixture.id, fixture.case_name, @errorName(err) });
            try std.testing.expect(fixture.expected != null);
            continue;
        };
        if (fixture.expected) |expected| {
            analyze(document) catch |actual| {
                if (actual != expected) {
                    std.debug.print("{s} ({s}) expected {s}, got {s}\n", .{ fixture.id, fixture.case_name, @errorName(expected), @errorName(actual) });
                    try std.testing.expect(false);
                }
                continue;
            };
            std.debug.print("{s} ({s}) expected diagnostic {s}, but analysis succeeded\n", .{ fixture.id, fixture.case_name, @errorName(expected) });
            try std.testing.expect(false);
        } else {
            try analyze(document);
        }
    }
}
test "gecko remaining supported fixtures keep exact diagnostics" {
    const parser = @import("parser.zig");
    const Fixture = struct {
        id: []const u8,
        case_name: []const u8,
        source: []const u8,
        expected: ?Error = null,
    };
    const fixtures = [_]Fixture{
        .{ .id = "gecko.parser.test_builtin_filename.py", .case_name = "builtin primitive metadata parses", .source = "interface Test { attribute long b; };" },
        .{ .id = "gecko.parser.test_builtins.py", .case_name = "all primitive builtins parse", .source = "interface TestBuiltins { attribute boolean b; attribute byte s8; attribute octet u8; attribute short s16; attribute unsigned short u16; attribute long s32; attribute unsigned long u32; attribute long long s64; attribute unsigned long long u64; };" },
        .{ .id = "gecko.parser.test_bytestring.py", .case_name = "ByteString and DOMString attributes and defaults", .source = "interface TestByteString { attribute ByteString bs; attribute DOMString ds; undefined passByteString(optional ByteString arg = \"hello\"); }; dictionary OptionalByteStringDict { ByteString item = \"some string\"; };" },
        .{ .id = "gecko.parser.test_bytestring.py", .case_name = "ByteString constants are rejected", .source = "interface ConstByteString { const ByteString foo = \"hello\"; };", .expected = error.InvalidConstantValue },
        .{ .id = "gecko.parser.test_cereactions.py", .case_name = "CEReactions applies to writable attributes and ordinary operations", .source = "interface Foo { [CEReactions] attribute boolean bar; [CEReactions] undefined foo(boolean arg2); };" },
        .{ .id = "gecko.parser.test_cereactions.py", .case_name = "CEReactions rejects readonly attributes", .source = "interface Foo { [CEReactions] readonly attribute boolean bar; };", .expected = error.InvalidExtendedAttribute },
        .{ .id = "gecko.parser.test_cereactions.py", .case_name = "CEReactions rejects named getters", .source = "interface Foo { [CEReactions] getter any(DOMString name); };", .expected = error.InvalidExtendedAttribute },
        .{ .id = "gecko.parser.test_cereactions.py", .case_name = "CEReactions rejects legacy callers", .source = "interface Foo { [CEReactions] legacycaller double compute(double x); };", .expected = error.InvalidExtendedAttribute },
        .{ .id = "gecko.parser.test_conditional_dictionary_member.py", .case_name = "unsupported ChromeOnly is diagnosed explicitly", .source = "dictionary Dict { [ChromeOnly] any bar; };", .expected = error.InvalidExtendedAttribute },
        .{ .id = "gecko.parser.test_constructor_no_interface_object.py", .case_name = "LegacyNoInterfaceObject forbids constructors", .source = "[LegacyNoInterfaceObject] interface Test { constructor(); };", .expected = error.InvalidExtendedAttribute },
        .{ .id = "gecko.parser.test_incomplete_parent.py", .case_name = "parent declarations may follow the child", .source = "interface TestIncompleteParent : NotYetDefined { undefined foo(); }; interface NotYetDefined : EvenHigherOnTheChain {}; interface EvenHigherOnTheChain {};" },
        .{ .id = "gecko.parser.test_incomplete_types.py", .case_name = "types may be resolved after their use", .source = "interface TestIncompleteTypes { attribute FooInterface attr1; FooInterface method1(FooInterface arg); }; interface FooInterface {};" },
        .{ .id = "gecko.parser.test_legacyTreatNonObjectAsNull.py", .case_name = "callback carries the legacy null conversion rule", .source = "[LegacyTreatNonObjectAsNull] callback Function = any(any... arguments);" },
        .{ .id = "gecko.parser.test_promise.py", .case_name = "Promise-only overload sets are accepted", .source = "interface A { Promise<any> foo(); Promise<any> foo(long arg); };" },
        .{ .id = "gecko.parser.test_promise.py", .case_name = "Promise and non-Promise overloads are rejected", .source = "interface A { Promise<any> foo(); long foo(long arg); };", .expected = error.InvalidOverload },
        .{ .id = "gecko.parser.test_promise.py", .case_name = "nullable Promise return is rejected", .source = "interface A { Promise<any>? foo(); };", .expected = error.InvalidNullableType },
        .{ .id = "gecko.parser.test_sanity.py", .case_name = "empty and trivial documents are accepted", .source = "interface Foo {};" },
        .{ .id = "gecko.parser.test_stringifier.py", .case_name = "stringifier method and attribute forms are accepted", .source = "interface TestStringifier { stringifier; stringifier attribute DOMString foo; };", .expected = error.InvalidStringifier },
        .{ .id = "gecko.parser.test_stringifier.py", .case_name = "writable stringifier attribute is accepted", .source = "interface TestStringifier { stringifier attribute DOMString foo; };" },
        .{ .id = "gecko.parser.test_stringifier.py", .case_name = "ByteString stringifier is rejected", .source = "interface TestStringifier { stringifier attribute ByteString foo; };", .expected = error.InvalidStringifier },
        .{ .id = "gecko.parser.test_undefined.py", .case_name = "undefined dictionary members are rejected", .source = "dictionary Dict { undefined undefinedMember; };", .expected = error.InvalidUndefinedArgument },
        .{ .id = "gecko.parser.test_undefined.py", .case_name = "undefined operation arguments are rejected", .source = "interface Foo { double bar(undefined foo); };", .expected = error.InvalidUndefinedArgument },
        .{ .id = "gecko.parser.test_undefined.py", .case_name = "undefined constants are rejected", .source = "interface Foo { const undefined FOO = undefined; };", .expected = error.InvalidConstantValue },
        .{ .id = "gecko.parser.test_usvstring.py", .case_name = "USVString attributes retain their type", .source = "interface TestUSVString { attribute USVString svs; };" },
    };

    for (fixtures) |fixture| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const document = parser.parseDocument(arena.allocator(), fixture.source) catch |err| {
            std.debug.print("{s} ({s}) parser diagnostic: {s}\n", .{ fixture.id, fixture.case_name, @errorName(err) });
            try std.testing.expect(fixture.expected != null);
            continue;
        };
        if (fixture.expected) |expected| {
            try std.testing.expectError(expected, analyze(document));
        } else {
            try analyze(document);
        }
    }
}

test "gecko error_colno and error_lineno retain exact parser locations" {
    const parser = @import("parser.zig");
    const diagnostic = @import("diagnostic.zig");

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report = diagnostic.Report.init(arena.allocator());
    const column_source = "interface ?";
    try std.testing.expectError(error.UnexpectedToken, parser.parseDocumentWithDiagnostics(arena.allocator(), column_source, &report, "test_error_colno.py"));
    try std.testing.expectEqual(@as(usize, 1), report.items.items.len);
    try std.testing.expectEqual(@as(usize, 1), report.items.items[0].line);
    try std.testing.expectEqual(@as(usize, 11), report.items.items[0].column);
    try std.testing.expectEqualStrings("unexpected_token", @tagName(report.items.items[0].code));

    var line_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer line_arena.deinit();
    var line_report = diagnostic.Report.init(line_arena.allocator());
    const line_source = "// This is a comment.\ninterface Foo {\n};\n\n/* This is also a comment. */\ninterface ?";
    try std.testing.expectError(error.UnexpectedToken, parser.parseDocumentWithDiagnostics(line_arena.allocator(), line_source, &line_report, "test_error_lineno.py"));
    try std.testing.expectEqual(@as(usize, 1), line_report.items.items.len);
    try std.testing.expectEqual(@as(usize, 6), line_report.items.items[0].line);
    try std.testing.expectEqual(@as(usize, 11), line_report.items.items[0].column);
}

test "gecko parser-only double-null and forward-declaration fixtures stay explicit" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectError(error.UnexpectedToken, parser.parseDocument(arena.allocator(), "interface DoubleNull { attribute byte?? foo; };"));
    try std.testing.expectError(error.UnexpectedToken, parser.parseDocument(arena.allocator(), "interface ForwardDeclared;"));
}

test "whatwg.sections.idl-DOMException-derived-interfaces and idl-DOMException-derived-predefineds" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    // Pinned WHATWG Web IDL @99ebca57cfef5f0e751c4171e46bff011b52278d
    // #L4842-L4860 and #L4875-L4889.  The constructor's prose body and
    // serialization steps are intentionally outside AST semantic evidence.
    const valid = try parser.parseDocument(arena.allocator(), "[Exposed=*, Serializable] interface DOMException { " ++
        "constructor(optional DOMString message = \"\", optional DOMString name = \"Error\"); " ++
        "}; " ++
        "dictionary QuotaExceededErrorOptions { double quota; double requested; }; " ++
        "[Exposed=*, Serializable] interface QuotaExceededError : DOMException { " ++
        "constructor(optional DOMString message = \"\", optional QuotaExceededErrorOptions options = {}); " ++
        "readonly attribute double? quota; readonly attribute double? requested; " ++
        "};");
    try analyze(valid);

    const bad_name = try parser.parseDocument(arena.allocator(), "interface DOMException {}; interface QuotaExceeded : DOMException { constructor(optional DOMString message = \"\"); };");
    try std.testing.expectError(error.InvalidDOMExceptionDerivedInterface, analyze(bad_name));

    const reserved_name = try parser.parseDocument(arena.allocator(), "interface DOMException {}; interface SyntaxError : DOMException { constructor(optional DOMString message = \"\"); };");
    try std.testing.expectError(error.InvalidDOMExceptionDerivedInterface, analyze(reserved_name));

    const missing_constructor = try parser.parseDocument(arena.allocator(), "interface DOMException {}; interface CustomError : DOMException {};");
    try std.testing.expectError(error.InvalidDOMExceptionDerivedInterface, analyze(missing_constructor));

    const bad_message = try parser.parseDocument(arena.allocator(), "interface DOMException {}; interface CustomError : DOMException { constructor(optional DOMString reason = \"\"); };");
    try std.testing.expectError(error.InvalidDOMExceptionDerivedInterface, analyze(bad_message));

    const serializable_shape = try parser.parseDocument(arena.allocator(), "[Serializable=bad] interface Invalid {};");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(serializable_shape));

    const serializable_dictionary = try parser.parseDocument(arena.allocator(), "[Serializable] dictionary Invalid {};");
    try std.testing.expectError(error.InvalidExtendedAttribute, analyze(serializable_dictionary));
}

test "nested generic and union types are accepted without typedefs" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sources = [_][]const u8{
        "dictionary D { sequence<sequence<long>> matrix; };",
        "dictionary D { sequence<sequence<sequence<sequence<long>>>> deep; };",
        "dictionary D { record<DOMString, sequence<sequence<long>>> groups; };",
        "dictionary D { sequence<(long or sequence<DOMString>)> mixed; };",
        "interface X { Promise<sequence<sequence<long>>> load(optional sequence<sequence<long>> rows); };",
        "typedef sequence<sequence<long>> Matrix; dictionary D { sequence<sequence<Matrix>> all; };",
    };
    for (sources) |source| try analyze(try parser.parseDocument(arena.allocator(), source));

    const hidden = "dictionary D { sequence<sequence<undefined>> values; };";
    try std.testing.expectError(error.InvalidUndefinedArgument, analyze(try parser.parseDocument(arena.allocator(), hidden)));
}

/// `open`, then `inner`, then `close`: a dictionary member with a type
/// nested `levels` deep.
fn nestedMemberSource(allocator: std.mem.Allocator, open: []const u8, close: []const u8, levels: usize) ![]u8 {
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(allocator, "dictionary D { ");
    for (0..levels) |_| try source.appendSlice(allocator, open);
    try source.appendSlice(allocator, "long");
    for (0..levels) |_| try source.appendSlice(allocator, close);
    try source.appendSlice(allocator, " v; };");
    return source.toOwnedSlice(allocator);
}

test "type nesting beyond the limit is a diagnostic, not a stack overflow" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const accepted = try nestedMemberSource(allocator, "sequence<", ">", ast.max_type_depth - 1);
    try analyze(try parser.parseDocument(allocator, accepted));
    const rejected = [_][]u8{
        try nestedMemberSource(allocator, "sequence<", ">", ast.max_type_depth),
        try nestedMemberSource(allocator, "sequence<", ">", 5000),
        try nestedMemberSource(allocator, "(long or ", ")", 5000),
    };
    for (rejected) |source| try std.testing.expectError(error.NestingTooDeep, parser.parseDocument(allocator, source));
}

test "large typedef and inheritance chains stay iterative" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var typedef_source: std.ArrayList(u8) = .empty;
    try typedef_source.appendSlice(allocator, "typedef long T0; ");
    for (1..20_000) |index| {
        const line = try std.fmt.allocPrint(allocator, "typedef T{d} T{d}; ", .{ index - 1, index });
        try typedef_source.appendSlice(allocator, line);
    }
    try typedef_source.appendSlice(allocator, "interface Result { T19999 value(); };");
    try analyze(try parser.parseDocument(allocator, typedef_source.items));

    var inheritance_source: std.ArrayList(u8) = .empty;
    try inheritance_source.appendSlice(allocator, "interface I0 {}; ");
    for (1..5_000) |index| {
        const line = try std.fmt.allocPrint(allocator, "interface I{d} : I{d} {{}}; ", .{ index, index - 1 });
        try inheritance_source.appendSlice(allocator, line);
    }
    try analyze(try parser.parseDocument(allocator, inheritance_source.items));
}

test "resolved typedef chains preserve nullable state across every hop" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parser.parseDocument(arena.allocator(), "typedef long Base; typedef Base? Nullable; typedef Nullable Alias; dictionary Example { Alias value; }; ");
    const resolved = resolvedType(doc, .{ .name = "Alias" }, 0);
    try std.testing.expectEqualStrings("long", resolved.name);
    try std.testing.expect(resolved.nullable);
    try analyze(doc);

    const generic = try parser.parseDocument(arena.allocator(), "typedef long? Maybe; interface Generic { attribute sequence<Maybe> values; }; ");
    try analyze(generic);

    const invalid_union = try parser.parseDocument(arena.allocator(), "typedef long? Maybe; interface Union { undefined take((Maybe or DOMString) value); }; ");
    try std.testing.expectError(error.InvalidUnion, analyze(invalid_union));

    const invalid_dictionary = try parser.parseDocument(arena.allocator(), "dictionary Options {}; typedef Options Maybe; interface DictionaryUse { undefined take(Maybe? value); }; ");
    try std.testing.expectError(error.InvalidNullableDictionary, analyze(invalid_dictionary));

    const invalid_undefined = try parser.parseDocument(arena.allocator(), "typedef undefined Maybe; typedef Maybe Alias; interface UndefinedUse { undefined take(Alias? value); }; ");
    try std.testing.expectError(error.InvalidNullableVoid, analyze(invalid_undefined));
}

test "typedef cache keeps nullable state local to each reverse dependency result" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parser.parseDocument(arena.allocator(), "typedef Nullable Alias; typedef Base? Nullable; typedef long Base;");
    var symbol_index = try ast.SymbolIndex.init(std.testing.allocator, parsed);
    defer symbol_index.deinit();
    var indexed = parsed;
    indexed.symbol_index = &symbol_index;
    try validateTypedefCycles(std.testing.allocator, indexed);
    try cacheTypedefResolutions(std.testing.allocator, indexed);

    const base = resolvedType(indexed, .{ .name = "Base" }, 0);
    const alias = resolvedType(indexed, .{ .name = "Alias" }, 0);
    try std.testing.expect(!base.nullable);
    try std.testing.expect(alias.nullable);
}

test "symbol index resolves the primary interface independent of fragment order" {
    const parser = @import("parser.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sources = [_][]const u8{
        "partial interface Child {}; interface Child : Parent {}; interface Parent {};",
        "interface Child : Parent {}; partial interface Child {}; interface Parent {};",
    };
    for (sources) |source| {
        const parsed = try parser.parseDocument(arena.allocator(), source);
        var symbol_index = try ast.SymbolIndex.init(std.testing.allocator, parsed);
        defer symbol_index.deinit();
        var indexed = parsed;
        indexed.symbol_index = &symbol_index;
        const child_index = interfaceIndex(indexed, "Child") orelse unreachable;
        try std.testing.expect(!indexed.interfaces[child_index].partial);
        try std.testing.expectEqualStrings("Parent", interfaceInheritance(indexed, "Child") orelse unreachable);
        try analyze(parsed);
    }
}
