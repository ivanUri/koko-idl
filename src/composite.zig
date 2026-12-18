//! Engine-neutral collection and union conversion primitives.
//!
//! The adapter owns JavaScript observability (Get, iterator calls, exceptions,
//! and engine handles). This module owns native allocation, conversion order,
//! iterator closing on abrupt completion, and resource limits.
const std = @import("std");
const runtime = @import("runtime.zig");

pub const Error = runtime.Error || error{
    ResourceLimit,
    NoUnionBranch,
    InvalidDictionaryOrder,
    InvalidDictionaryDefinition,
    InvalidDictionaryCleanup,
    DuplicateRecordKey,
};

pub const DefaultValueFactory = *const fn (*const runtime.Adapter, *anyopaque) Error!runtime.Value;
pub const DictionaryDestructor = *const fn (*anyopaque) void;
pub const DictionaryInitialized = *const fn (*anyopaque) bool;

/// A constant that has already passed exposure filtering.  Exposure and
/// interface-member validation belong to semantic/code-generation layers;
/// this materializer performs the JavaScript property definition algorithm
/// for the entries it is given.
pub const ConstantDefinition = struct {
    identifier: runtime.PropertyKey,
    value: runtime.Value,
};

/// An IDL attribute that has already passed exposure filtering.  Accessor
/// functions are requested from the host in the supplied realm, so this
/// module never invents callable engine values or their implementation
/// checks.  `unforgeable` controls the descriptor's configurability.
pub const AttributeDefinition = struct {
    identifier: runtime.PropertyKey,
    readonly: bool = false,
    unforgeable: bool = false,
};

/// A runtime-owned snapshot of the own enumerable string property keys of an
/// object. The key bytes remain valid until `release` is called. A host may
/// return borrowed keys (with a no-op release) or allocator-backed keys, but it
/// must make that lifetime explicit instead of relying on a temporary engine
/// value surviving a later `get` call.
pub const RecordKeySnapshot = struct {
    keys: []const runtime.PropertyKey,
    release_context: *anyopaque,
    release: *const fn (context: *anyopaque, allocator: std.mem.Allocator) Error!void,
    released: bool = false,
};

/// The record-specific part of the adapter contract. `runtime.Adapter` already
/// supplies property `get`; this primitive supplies the missing operation: a
/// bounded, ordered snapshot of own enumerable string keys. The callback must
/// return `error.ResourceLimit` when the object has more than `max_entries`,
/// and must return keys in the host's specified observable property order.
///
/// Keeping this contract separate from `runtime.Adapter` lets the runtime
/// layer remain unchanged until all hosts can implement the key snapshot and
/// its lifetime semantics consistently.
pub const RecordAdapter = struct {
    adapter: *const runtime.Adapter,
    enumerateOwnEnumerableStringKeys: *const fn (
        userdata: *anyopaque,
        object: runtime.Value,
        allocator: std.mem.Allocator,
        max_entries: usize,
    ) Error!RecordKeySnapshot,
};

/// A native record entry. Record conversion preserves the first position of a
/// converted key when a key conversion makes two distinct JavaScript strings
/// equal; the later value replaces the earlier one.
pub fn RecordEntry(comptime Key: type, comptime Value: type) type {
    return struct {
        key: Key,
        value: Value,
    };
}

fn destroyRecordEntry(
    comptime Key: type,
    comptime Value: type,
    adapter: *const runtime.Adapter,
    entry: *RecordEntry(Key, Value),
    allocator: std.mem.Allocator,
    destroy_key: ?*const fn (*const runtime.Adapter, *Key, std.mem.Allocator) void,
    destroy_value: ?*const fn (*const runtime.Adapter, *Value, std.mem.Allocator) void,
) void {
    // Value conversion happens after key conversion, so unwind in reverse
    // acquisition order when an entry is discarded.
    if (destroy_value) |destroy| destroy(adapter, &entry.value, allocator);
    if (destroy_key) |destroy| destroy(adapter, &entry.key, allocator);
}

fn cleanupRecordEntries(
    comptime Key: type,
    comptime Value: type,
    adapter: *const runtime.Adapter,
    entries: []RecordEntry(Key, Value),
    allocator: std.mem.Allocator,
    destroy_key: ?*const fn (*const runtime.Adapter, *Key, std.mem.Allocator) void,
    destroy_value: ?*const fn (*const runtime.Adapter, *Value, std.mem.Allocator) void,
) void {
    var i = entries.len;
    while (i != 0) {
        i -= 1;
        destroyRecordEntry(Key, Value, adapter, &entries[i], allocator, destroy_key, destroy_value);
    }
}

/// Convert an object to an IDL record using the host's bounded enumerable-key
/// snapshot. The host supplies JavaScript observability through `RecordAdapter`;
/// this function only performs the specified key -> Get -> value conversion
/// order and native ownership management.
///
/// The snapshot order is preserved. Duplicate raw property keys are rejected
/// as a malformed host result. Distinct raw keys that become equal after key
/// conversion use last-value-wins semantics while retaining the first entry's
/// position, matching record assignment semantics. `key_equal` is an explicit
/// IDL-key equality contract because generic native keys cannot be compared
/// soundly by this layer.
pub fn recordValueWithDestroy(
    comptime Key: type,
    comptime Value: type,
    allocator: std.mem.Allocator,
    record_adapter: *const RecordAdapter,
    input: runtime.Value,
    key_convert: *const fn (*const runtime.Adapter, runtime.PropertyKey, std.mem.Allocator) Error!Key,
    key_equal: *const fn (*const Key, *const Key) bool,
    value_convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!Value,
    max_entries: usize,
    destroy_key: ?*const fn (*const runtime.Adapter, *Key, std.mem.Allocator) void,
    destroy_value: ?*const fn (*const runtime.Adapter, *Value, std.mem.Allocator) void,
) Error![]RecordEntry(Key, Value) {
    const adapter = record_adapter.adapter;
    const input_kind = try adapter.typeOf(adapter.userdata, input);
    if (input_kind != .object and input_kind != .function) return error.TypeError;

    var snapshot = try enumerateRecordKeys(record_adapter, input, allocator, max_entries);
    var entries: std.ArrayList(RecordEntry(Key, Value)) = .empty;
    var ownership_transferred = false;
    errdefer {
        if (!ownership_transferred) {
            cleanupRecordEntries(Key, Value, adapter, entries.items, allocator, destroy_key, destroy_value);
            entries.deinit(allocator);
        }
        if (!snapshot.released) {
            // An existing conversion error has priority over key cleanup.
            _ = releaseRecordKeys(&snapshot, allocator) catch {};
        }
    }

    for (snapshot.keys, 0..) |property_key, index| {
        // [[OwnPropertyKeys]] cannot return duplicates. Rejecting a malformed
        // snapshot before conversion avoids observable duplicate Gets.
        for (snapshot.keys[0..index]) |previous| {
            if (std.mem.eql(u8, previous, property_key)) return error.DuplicateRecordKey;
        }

        var key = try key_convert(adapter, property_key, allocator);
        const value = blk: {
            if (adapter.getProperty) |get_property| {
                var result = get_property(adapter.userdata, input, .{ .string = property_key }) catch |err| {
                    if (destroy_key) |destroy| destroy(adapter, &key, allocator);
                    return err;
                };
                defer runtime.releasePropertyResult(adapter, &result);
                break :blk value_convert(adapter, result.value, allocator) catch |err| {
                    if (destroy_key) |destroy| destroy(adapter, &key, allocator);
                    return err;
                };
            }
            const raw_value = adapter.get(adapter.userdata, input, property_key) catch |err| {
                if (destroy_key) |destroy| destroy(adapter, &key, allocator);
                return err;
            };
            break :blk value_convert(adapter, raw_value, allocator) catch |err| {
                if (destroy_key) |destroy| destroy(adapter, &key, allocator);
                return err;
            };
        };
        var entry = RecordEntry(Key, Value){ .key = key, .value = value };

        var existing: ?usize = null;
        for (entries.items, 0..) |*previous, previous_index| {
            if (key_equal(&previous.key, &entry.key)) {
                existing = previous_index;
                break;
            }
        }
        if (existing) |previous_index| {
            destroyRecordEntry(Key, Value, adapter, &entries.items[previous_index], allocator, destroy_key, destroy_value);
            entries.items[previous_index] = entry;
            continue;
        }

        entries.append(allocator, entry) catch |err| {
            destroyRecordEntry(Key, Value, adapter, &entry, allocator, destroy_key, destroy_value);
            return err;
        };
    }

    // Release exactly once. If release fails, errdefer cleans the native
    // entries and returns the release error because conversion was otherwise
    // successful. If conversion already failed, errdefer preserves that error.
    try releaseRecordKeys(&snapshot, allocator);

    const result = try entries.toOwnedSlice(allocator);
    ownership_transferred = true;
    return result;
}

/// Record conversion for values whose key and value lifetimes are adapter- or
/// caller-owned. Use `recordValueWithDestroy` when either converted component
/// owns native storage.
pub fn recordValue(
    comptime Key: type,
    comptime Value: type,
    allocator: std.mem.Allocator,
    record_adapter: *const RecordAdapter,
    input: runtime.Value,
    key_convert: *const fn (*const runtime.Adapter, runtime.PropertyKey, std.mem.Allocator) Error!Key,
    key_equal: *const fn (*const Key, *const Key) bool,
    value_convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!Value,
    max_entries: usize,
) Error![]RecordEntry(Key, Value) {
    return recordValueWithDestroy(
        Key,
        Value,
        allocator,
        record_adapter,
        input,
        key_convert,
        key_equal,
        value_convert,
        max_entries,
        null,
        null,
    );
}

fn defineOrThrow(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    identifier: runtime.PropertyKey,
    descriptor: runtime.PropertyDescriptor,
) Error!void {
    if (!(try runtime.defineOwnProperty(adapter, target, .{ .string = identifier }, descriptor))) {
        return error.TypeError;
    }
}

/// Define the constants of an already selected interface, callback
/// interface, namespace, or prototype target.  This is the engine-neutral
/// part of WHATWG's `Define the constants`; the host still owns the target and
/// applies its ordinary DefinePropertyOrThrow invariants.
pub fn defineConstants(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    constants: []const ConstantDefinition,
) Error!void {
    for (constants) |constant| {
        try defineOrThrow(adapter, target, constant.identifier, .{
            .value = constant.value,
            .writable = false,
            .enumerable = true,
            .configurable = false,
        });
    }
}

fn defineAttribute(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    realm: runtime.Value,
    attribute: AttributeDefinition,
) Error!void {
    const getter = try runtime.initialObject(adapter, realm, .{
        .kind = .attribute_getter,
        .identifier = attribute.identifier,
    });
    const setter = if (attribute.readonly) null else try runtime.initialObject(adapter, realm, .{
        .kind = .attribute_setter,
        .identifier = attribute.identifier,
    });
    try defineOrThrow(adapter, target, attribute.identifier, .{
        .getter = getter,
        .setter = setter,
        .enumerable = true,
        .configurable = !attribute.unforgeable,
    });
}

/// Define a supplied list of regular or static attributes.  The list is
/// expected to have been filtered by the caller when the specification calls
/// for regular-only or static-only members.
pub fn defineAttributes(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    realm: runtime.Value,
    attributes: []const AttributeDefinition,
) Error!void {
    for (attributes) |attribute| try defineAttribute(adapter, target, realm, attribute);
}

/// WHATWG's regular-attribute helper excludes unforgeable attributes before
/// delegating to the shared accessor-definition algorithm.
pub fn defineRegularAttributes(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    realm: runtime.Value,
    attributes: []const AttributeDefinition,
) Error!void {
    for (attributes) |attribute| {
        if (!attribute.unforgeable) try defineAttribute(adapter, target, realm, attribute);
    }
}

/// Static attributes use the same accessor descriptor algorithm on the
/// interface object or namespace target.  The caller supplies only the static
/// member list, so no runtime guess about declaration kind is needed.
pub fn defineStaticAttributes(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    realm: runtime.Value,
    attributes: []const AttributeDefinition,
) Error!void {
    return defineAttributes(adapter, target, realm, attributes);
}

/// Unforgeable regular attributes are defined on the implementing object and
/// therefore retain a non-configurable accessor descriptor.
pub fn defineUnforgeableRegularAttributes(
    adapter: *const runtime.Adapter,
    target: runtime.Value,
    realm: runtime.Value,
    attributes: []const AttributeDefinition,
) Error!void {
    for (attributes) |attribute| {
        if (attribute.unforgeable) try defineAttribute(adapter, target, realm, attribute);
    }
}

/// Create an interface prototype in a realm and materialize the members that
/// this standalone layer can define directly.  Prototype selection, global
/// immutable-prototype semantics, operations, iteration methods, and the
/// constructor property remain host-owned by `initialObject` and later host
/// definitions.
pub fn createInterfacePrototype(
    adapter: *const runtime.Adapter,
    realm: runtime.Value,
    regular_attributes: []const AttributeDefinition,
    constants: []const ConstantDefinition,
) Error!runtime.Value {
    const prototype = try runtime.initialObject(adapter, realm, .{ .kind = .interface_prototype_object });
    try defineRegularAttributes(adapter, prototype, realm, regular_attributes);
    try defineConstants(adapter, prototype, constants);
    return prototype;
}

/// Request a named-properties object from the host.  The internal methods in
/// the named-properties algorithm are host exotic behavior and are exposed
/// through `runtime.namedPropertyDispatch`; this helper only establishes the
/// realm-local object boundary.
pub fn createNamedPropertiesObject(
    adapter: *const runtime.Adapter,
    realm: runtime.Value,
) Error!runtime.Value {
    return runtime.initialObject(adapter, realm, .{ .kind = .named_properties_object });
}

/// Request a record key snapshot and defensively enforce the caller's bound.
/// A malformed host result is released before the bound error is returned.
pub fn enumerateRecordKeys(
    adapter: *const RecordAdapter,
    object: runtime.Value,
    allocator: std.mem.Allocator,
    max_entries: usize,
) Error!RecordKeySnapshot {
    var snapshot = try adapter.enumerateOwnEnumerableStringKeys(
        adapter.adapter.userdata,
        object,
        allocator,
        max_entries,
    );
    if (snapshot.keys.len > max_entries) {
        _ = releaseRecordKeys(&snapshot, allocator) catch {};
        return error.ResourceLimit;
    }
    return snapshot;
}

/// Release a record key snapshot exactly once. Marking the snapshot before
/// entering host code makes allocator failure, re-entrant cleanup, and a
/// repeated defer path safe without attempting to call a host release hook a
/// second time.
pub fn releaseRecordKeys(snapshot: *RecordKeySnapshot, allocator: std.mem.Allocator) Error!void {
    if (snapshot.released) return;
    snapshot.released = true;
    return snapshot.release(snapshot.release_context, allocator);
}

/// Release a key snapshot while preserving an already-abrupt conversion
/// result. On normal completion, a release failure remains observable.
pub fn releaseRecordKeysPreserving(
    comptime T: type,
    snapshot: RecordKeySnapshot,
    allocator: std.mem.Allocator,
    completion: Error!T,
) Error!T {
    const value = completion catch |original| {
        var owned_snapshot = snapshot;
        _ = releaseRecordKeys(&owned_snapshot, allocator) catch {};
        return original;
    };
    var owned_snapshot = snapshot;
    try releaseRecordKeys(&owned_snapshot, allocator);
    return value;
}

/// Allocation-free ownership ledger for one dictionary conversion. It is
/// separate from the destination object so failure cleanup cannot destroy
/// state that existed before conversion began.
pub const DictionaryTransaction = struct {
    initialized: []bool,
    current_field: ?usize = null,

    /// Call this after acquiring owned state before an assignment reports an
    /// error. Successful assignments are marked by the conversion engine.
    pub fn markCurrent(self: *DictionaryTransaction) void {
        if (self.current_field) |index| self.initialized[index] = true;
    }
};

pub const DictionaryField = struct {
    name: runtime.PropertyKey,
    /// Zero is the base dictionary. Larger values are derived dictionaries;
    /// fields within one group are ordered lexicographically by name.
    order_group: usize = 0,
    required: bool = false,
    default_value: ?runtime.Value = null,
    default_factory: ?DefaultValueFactory = null,
    assign: *const fn (context: *anyopaque, value: runtime.Value) Error!void,
    /// Deprecated compatibility hook. Ownership cleanup is driven by
    /// DictionaryTransaction; assignment callbacks that partially initialize a
    /// field should call transaction.markCurrent().
    is_initialized: ?DictionaryInitialized = null,
    destroy: ?DictionaryDestructor = null,
};

/// Optional host boundary for the dictionary conversion's ECMAScript
/// ToObject step. Null and undefined still use empty-dictionary semantics;
/// primitive values are boxed by this callback before member lookup. Keeping
/// the capability local to the composite algorithm avoids silently routing
/// dictionary conversion through the legacy string-only adapter contract.
pub const DictionaryObjectAdapter = struct {
    adapter: *const runtime.Adapter,
    toObject: *const fn (userdata: *anyopaque, value: runtime.Value) Error!runtime.Value,
};

fn dictionaryFieldLess(_: void, left: DictionaryField, right: DictionaryField) bool {
    if (left.order_group != right.order_group) return left.order_group < right.order_group;
    return std.mem.lessThan(u8, left.name, right.name);
}

fn dictionaryDefinitionValid(fields: []const DictionaryField) bool {
    for (fields) |field| {
        if (field.name.len == 0) return false;
        // A generated dictionary plan must represent one Web IDL default
        // source only. Required members cannot have defaults, and allowing
        // both factory and literal defaults would silently choose one policy.
        if (field.required and (field.default_value != null or field.default_factory != null)) return false;
        if (field.default_value != null and field.default_factory != null) return false;
    }
    return true;
}

fn dictionaryFieldsOrdered(fields: []const DictionaryField) bool {
    if (!dictionaryDefinitionValid(fields)) return false;
    if (fields.len < 2) return true;
    for (fields[1..], 1..) |field, i| {
        if (!dictionaryFieldLess({}, fields[i - 1], field)) return false;
    }
    // Inherited members must not shadow a base dictionary member.
    for (fields, 0..) |field, i| {
        for (fields[0..i]) |previous| {
            if (std.mem.eql(u8, previous.name, field.name)) return false;
        }
    }
    return true;
}

fn cleanupDictionary(fields: []const DictionaryField, context: *anyopaque, transaction: *const DictionaryTransaction) void {
    var i = fields.len;
    while (i != 0) {
        i -= 1;
        const field = fields[i];
        if (transaction.initialized[i]) if (field.destroy) |destroy| destroy(context);
    }
}

fn assignDictionaryField(
    context: *anyopaque,
    field: DictionaryField,
    value: runtime.Value,
    index: usize,
    transaction: ?*DictionaryTransaction,
) Error!void {
    if (transaction) |ledger| {
        ledger.current_field = index;
        field.assign(context, value) catch |err| {
            // A converter may acquire native state before reporting an error.
            // Prefer the explicit transaction mark, but retain the legacy
            // initialization probe as a safe fallback for generated bindings
            // that cannot access the ledger from their assignment callback.
            if (!ledger.initialized[index]) {
                if (field.is_initialized) |is_initialized| {
                    if (is_initialized(context)) ledger.initialized[index] = true;
                }
            }
            return err;
        };
        ledger.initialized[index] = true;
        return;
    }
    try field.assign(context, value);
}

fn assignDictionaryProperty(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    field: DictionaryField,
    index: usize,
    transaction: ?*DictionaryTransaction,
) Error!void {
    if (adapter.getProperty) |get_property| {
        var result = try get_property(adapter.userdata, input, .{ .string = field.name });
        defer runtime.releasePropertyResult(adapter, &result);
        const raw_kind = try adapter.typeOf(adapter.userdata, result.value);
        if (raw_kind == .undefined) {
            if (field.default_factory) |factory| {
                const value = try factory(adapter, context);
                return assignDictionaryField(context, field, value, index, transaction);
            }
            if (field.default_value) |default_value| {
                return assignDictionaryField(context, field, default_value, index, transaction);
            }
            if (field.required) return error.RequiredMemberMissing;
            return;
        }
        return assignDictionaryField(context, field, result.value, index, transaction);
    }

    const raw = try adapter.get(adapter.userdata, input, field.name);
    const raw_kind = try adapter.typeOf(adapter.userdata, raw);
    if (raw_kind == .undefined) {
        if (field.default_factory) |factory| {
            const value = try factory(adapter, context);
            return assignDictionaryField(context, field, value, index, transaction);
        }
        if (field.default_value) |default_value| {
            return assignDictionaryField(context, field, default_value, index, transaction);
        }
        if (field.required) return error.RequiredMemberMissing;
        return;
    }
    return assignDictionaryField(context, field, raw, index, transaction);
}

/// Convert an IDL dictionary while preserving WebIDL's observable rules:
/// null/undefined are empty dictionaries, primitive values are rejected, and
/// each declared member is read exactly once in WebIDL dictionary order. The
/// field callback performs the member-specific conversion and assignment,
/// keeping engine handles out of this module. The input field slice must be
/// ordered; use dictionaryOrdered when building a plan dynamically. A field
/// with a destructor must use dictionaryWithTransaction.
pub fn dictionary(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
) Error!void {
    if (!dictionaryDefinitionValid(fields)) return error.InvalidDictionaryDefinition;
    if (!dictionaryFieldsOrdered(fields)) return error.InvalidDictionaryOrder;
    for (fields) |field| if (field.destroy != null) return error.InvalidDictionaryCleanup;
    return dictionaryImpl(adapter, input, context, fields, null, null);
}

/// Convert a dictionary with an explicit ECMAScript ToObject capability.
/// The boxed result must be an object or function and is only borrowed for
/// the duration of member conversion; the host controls its lifetime.
pub fn dictionaryWithObjectConversion(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    object_adapter: *const DictionaryObjectAdapter,
) Error!void {
    if (!dictionaryDefinitionValid(fields)) return error.InvalidDictionaryDefinition;
    if (!dictionaryFieldsOrdered(fields)) return error.InvalidDictionaryOrder;
    for (fields) |field| if (field.destroy != null) return error.InvalidDictionaryCleanup;
    return dictionaryImpl(adapter, input, context, fields, null, object_adapter);
}

/// Convert a dictionary with explicit, conversion-local ownership tracking.
/// `transaction.initialized` is caller-owned scratch storage and must contain
/// at least one entry per field.
pub fn dictionaryWithTransaction(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    transaction: *DictionaryTransaction,
) Error!void {
    if (!dictionaryDefinitionValid(fields)) return error.InvalidDictionaryDefinition;
    if (!dictionaryFieldsOrdered(fields)) return error.InvalidDictionaryOrder;
    if (transaction.current_field != null) return error.InvalidDictionaryCleanup;
    if (transaction.initialized.len < fields.len) return error.ResourceLimit;
    @memset(transaction.initialized[0..fields.len], false);
    return dictionaryImpl(adapter, input, context, fields, transaction, null);
}

/// Transactional form of `dictionaryWithObjectConversion`. Any native state
/// acquired by a field is rolled back through the same conversion-local
/// transaction when boxing, lookup, conversion, or assignment fails.
pub fn dictionaryWithTransactionAndObjectConversion(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    transaction: *DictionaryTransaction,
    object_adapter: *const DictionaryObjectAdapter,
) Error!void {
    if (!dictionaryDefinitionValid(fields)) return error.InvalidDictionaryDefinition;
    if (!dictionaryFieldsOrdered(fields)) return error.InvalidDictionaryOrder;
    if (transaction.current_field != null) return error.InvalidDictionaryCleanup;
    if (transaction.initialized.len < fields.len) return error.ResourceLimit;
    @memset(transaction.initialized[0..fields.len], false);
    return dictionaryImpl(adapter, input, context, fields, transaction, object_adapter);
}

fn dictionaryImpl(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    transaction: ?*DictionaryTransaction,
    object_adapter: ?*const DictionaryObjectAdapter,
) Error!void {
    var source = input;
    const input_kind = try adapter.typeOf(adapter.userdata, source);
    const empty = input_kind == .undefined or input_kind == .null;
    if (!empty and input_kind != .object and input_kind != .function) {
        const boxing = object_adapter orelse return error.TypeError;
        if (boxing.adapter != adapter) return error.Unsupported;
        source = try boxing.toObject(boxing.adapter.userdata, source);
        if (!(try runtime.isObject(adapter, source))) return error.TypeError;
    }

    defer if (transaction) |ledger| {
        ledger.current_field = null;
    };
    errdefer if (transaction) |ledger| {
        cleanupDictionary(fields, context, ledger);
        @memset(ledger.initialized[0..fields.len], false);
    };
    for (fields, 0..) |field, index| {
        // Null and undefined are converted to an empty dictionary. They do
        // not become the value of every member; defaults and required-member
        // checks are applied exactly as for a missing property.
        if (empty) {
            if (field.default_factory) |factory| {
                const value = try factory(adapter, context);
                try assignDictionaryField(context, field, value, index, transaction);
            } else if (field.default_value) |default_value| {
                try assignDictionaryField(context, field, default_value, index, transaction);
            } else if (field.required) {
                return error.RequiredMemberMissing;
            }
            continue;
        }
        try assignDictionaryProperty(adapter, source, context, field, index, transaction);
    }
}

/// Sort a generated or dynamically assembled dictionary plan into the
/// specification order without allocating. `scratch` is caller-owned and must
/// remain valid for the duration of conversion.
pub fn dictionaryOrdered(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    scratch: []DictionaryField,
) Error!void {
    if (scratch.len < fields.len) return error.ResourceLimit;
    @memcpy(scratch[0..fields.len], fields);
    std.mem.sort(DictionaryField, scratch[0..fields.len], {}, dictionaryFieldLess);
    return dictionary(adapter, input, context, scratch[0..fields.len]);
}

pub fn dictionaryOrderedWithTransaction(
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    context: *anyopaque,
    fields: []const DictionaryField,
    scratch: []DictionaryField,
    transaction: *DictionaryTransaction,
) Error!void {
    if (scratch.len < fields.len) return error.ResourceLimit;
    @memcpy(scratch[0..fields.len], fields);
    std.mem.sort(DictionaryField, scratch[0..fields.len], {}, dictionaryFieldLess);
    return dictionaryWithTransaction(adapter, input, context, scratch[0..fields.len], transaction);
}

fn SequenceCleanup(comptime T: type) type {
    return struct {
        adapter: *const runtime.Adapter,
        allocator: std.mem.Allocator,
        iterator: runtime.Value,
        items: *std.ArrayList(T),
        destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
        iterator_close_needed: *bool,
        ownership_transferred: *bool,

        fn release(userdata: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(userdata));
            if (self.iterator_close_needed.*) {
                // This callback only runs while unwinding a failed native
                // conversion or resource-bound check. Preserve the abrupt
                // completion kind so a host can apply IteratorClose's error
                // replacement policy correctly.
                _ = runtime.iteratorCloseResult(self.adapter, self.iterator, .abrupt) catch {};
            }
            if (!self.ownership_transferred.*) {
                if (self.destroy) |drop| {
                    var index = self.items.items.len;
                    while (index != 0) {
                        index -= 1;
                        drop(self.adapter, &self.items.items[index], self.allocator);
                    }
                }
                self.items.deinit(self.allocator);
            }
        }
    };
}

fn AsyncSequenceCleanup(comptime T: type) type {
    return struct {
        adapter: *const runtime.Adapter,
        async_adapter: *const AsyncIterableAdapter,
        allocator: std.mem.Allocator,
        iterator: runtime.Value,
        items: *std.ArrayList(T),
        destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
        iterator_close_needed: *bool,
        ownership_transferred: *bool,

        fn release(userdata: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(userdata));
            if (self.iterator_close_needed.*) {
                if (self.async_adapter.iteratorCloseWithResolution) |close| {
                    var result = close(self.async_adapter.userdata, self.iterator, .abrupt) catch null;
                    if (result) |*owned| runtime.releaseAsyncIteratorClose(self.adapter, owned);
                } else {
                    _ = self.async_adapter.iteratorCloseResult(self.async_adapter.userdata, self.iterator, .abrupt) catch {};
                }
            }
            if (!self.ownership_transferred.*) {
                if (self.destroy) |drop| {
                    var index = self.items.items.len;
                    while (index != 0) {
                        index -= 1;
                        drop(self.adapter, &self.items.items[index], self.allocator);
                    }
                }
                self.items.deinit(self.allocator);
            }
        }
    };
}

pub fn sequenceWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
) Error![]T {
    const iterator = try runtime.getIterator(adapter, input);
    var items: std.ArrayList(T) = .empty;
    var ownership_transferred = false;
    var iterator_close_needed = true;
    var actions: [1]runtime.CleanupScope.Action = undefined;
    var cleanup_scope = runtime.CleanupScope.init(actions[0..]);
    var cleanup = SequenceCleanup(T){
        .adapter = adapter,
        .allocator = allocator,
        .iterator = iterator,
        .items = &items,
        .destroy = destroy,
        .iterator_close_needed = &iterator_close_needed,
        .ownership_transferred = &ownership_transferred,
    };
    _ = try cleanup_scope.push(@ptrCast(&cleanup), SequenceCleanup(T).release);
    defer cleanup_scope.deinit();
    while (true) {
        const step = try runtime.iteratorNext(adapter, iterator);
        if (step.done) {
            // IteratorClose is only required for abrupt completion before the
            // iterator reports done. Native ownership transfer can still fail
            // while materializing the final slice, but that must not turn a
            // completed iterator back into an active one.
            iterator_close_needed = false;
            const result = try items.toOwnedSlice(allocator);
            ownership_transferred = true;
            cleanup_scope.commit();
            return result;
        }
        if (items.items.len == max_items) return error.ResourceLimit;
        // Convert exactly once. If conversion throws, errdefer performs the
        // required IteratorClose while preserving the original error.
        var converted = try convert(adapter, step.value, allocator);
        items.append(allocator, converted) catch |err| {
            // append did not take ownership when allocation failed.
            if (destroy) |drop| drop(adapter, &converted, allocator);
            return err;
        };
    }
}

/// Sequence conversion with no owned element destructor. This is the fast
/// path for trivially destructible values such as integers and handles whose
/// lifetime is owned by the adapter.
pub fn sequence(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
) Error![]T {
    return sequenceWithDestroy(T, allocator, adapter, input, convert, max_items, null);
}

/// Concatenate a bounded list of already-converted sequences in source order.
/// This is the engine-neutral part of WHATWG's `concatN` algorithm: the
/// caller owns the input slices, the result is a fresh native allocation, and
/// overflow/resource-limit checks happen before allocation or copying.
pub fn concatN(
    comptime T: type,
    allocator: std.mem.Allocator,
    sequences: []const []const T,
    max_items: usize,
) Error![]T {
    var total: usize = 0;
    for (sequences) |sequence_items| {
        if (sequence_items.len > max_items -| total) return error.ResourceLimit;
        total += sequence_items.len;
    }

    const result = try allocator.alloc(T, total);
    var offset: usize = 0;
    for (sequences) |sequence_items| {
        @memcpy(result[offset .. offset + sequence_items.len], sequence_items);
        offset += sequence_items.len;
    }
    return result;
}

/// Host boundary for an async iterable. A compatibility host may complete an
/// async step before returning; a Promise-aware host can instead return a
/// `PromiseResolution` and decode it through `resolveIteratorStep`. In both
/// modes this module never treats a promise as an already-settled step and
/// releases the resolution exactly once.
pub const AsyncIterableAdapter = struct {
    userdata: *anyopaque,
    getIterator: *const fn (userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value,
    /// Compatibility path for hosts that complete async iterator steps at
    /// their boundary before returning. New hosts can return the actual
    /// Promise resolution and provide `resolveIteratorStep` below, keeping
    /// promise ownership explicit until the step has been decoded.
    iteratorNext: ?*const fn (userdata: *anyopaque, iterator: runtime.Value) runtime.Error!runtime.IteratorStep = null,
    iteratorNextResolution: ?*const fn (userdata: *anyopaque, iterator: runtime.Value) runtime.Error!runtime.PromiseResolution = null,
    resolveIteratorStep: ?*const fn (userdata: *anyopaque, resolution: *const runtime.PromiseResolution) runtime.Error!runtime.IteratorStep = null,
    iteratorCloseResult: *const fn (
        userdata: *anyopaque,
        iterator: runtime.Value,
        completion: runtime.IteratorCompletion,
    ) runtime.Error!runtime.IteratorCloseResult,
    /// Optional async close capability for hosts that need to return a
    /// PromiseResolution from `return()`. The legacy enum-only hook remains
    /// valid for hosts whose close operation has no unobserved promise.
    iteratorCloseWithResolution: ?*const fn (
        userdata: *anyopaque,
        iterator: runtime.Value,
        completion: runtime.IteratorCompletion,
    ) runtime.Error!runtime.AsyncIteratorCloseResult = null,
};

/// Convert a bounded async iterable while preserving acquisition order and the
/// original abrupt error. The async host contract is deliberately narrower
/// than `composite.Error`: host operations report only runtime-observable
/// failures, while allocation, limits and element conversion remain local.
pub fn asyncSequenceWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    async_adapter: *const AsyncIterableAdapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
) Error![]T {
    const iterator = try async_adapter.getIterator(async_adapter.userdata, input);
    if (!(try runtime.isObject(adapter, iterator))) return error.TypeError;
    var items: std.ArrayList(T) = .empty;
    var ownership_transferred = false;
    var iterator_close_needed = true;
    var actions: [1]runtime.CleanupScope.Action = undefined;
    var cleanup_scope = runtime.CleanupScope.init(actions[0..]);
    var cleanup = AsyncSequenceCleanup(T){
        .adapter = adapter,
        .async_adapter = async_adapter,
        .allocator = allocator,
        .iterator = iterator,
        .items = &items,
        .destroy = destroy,
        .iterator_close_needed = &iterator_close_needed,
        .ownership_transferred = &ownership_transferred,
    };
    _ = try cleanup_scope.push(@ptrCast(&cleanup), AsyncSequenceCleanup(T).release);
    defer cleanup_scope.deinit();

    while (true) {
        const step = if (async_adapter.iteratorNextResolution) |next_resolution| blk: {
            const resolve_step = async_adapter.resolveIteratorStep orelse return error.Unsupported;
            var resolution = try next_resolution(async_adapter.userdata, iterator);
            defer runtime.releasePromiseResolution(adapter, &resolution);
            break :blk try resolve_step(async_adapter.userdata, &resolution);
        } else blk: {
            const next = async_adapter.iteratorNext orelse return error.Unsupported;
            break :blk try next(async_adapter.userdata, iterator);
        };
        if (step.done) {
            iterator_close_needed = false;
            const result = try items.toOwnedSlice(allocator);
            ownership_transferred = true;
            cleanup_scope.commit();
            return result;
        }
        if (items.items.len == max_items) return error.ResourceLimit;
        var converted = try convert(adapter, step.value, allocator);
        items.append(allocator, converted) catch |err| {
            if (destroy) |drop| drop(adapter, &converted, allocator);
            return err;
        };
    }
}

pub fn asyncSequence(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    async_adapter: *const AsyncIterableAdapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
) Error![]T {
    return asyncSequenceWithDestroy(T, allocator, adapter, async_adapter, input, convert, max_items, null);
}

/// Host operation that materializes a native list as a JavaScript FrozenArray.
/// `values` is borrowed only for the duration of `create`; the host must copy
/// it and apply the actual freeze operation before returning its managed value.
pub fn FrozenArrayHost(comptime T: type) type {
    return struct {
        userdata: *anyopaque,
        create: *const fn (userdata: *anyopaque, values: []const T, allocator: std.mem.Allocator) runtime.Error!runtime.Value,
    };
}

/// Host operation that materializes a native list as an ObservableArray. The
/// host owns the exotic object, backing list and mutation hooks; this module
/// only supplies the converted snapshot during creation.
pub fn ObservableArrayHost(comptime T: type) type {
    return struct {
        userdata: *anyopaque,
        create: *const fn (userdata: *anyopaque, values: []const T, allocator: std.mem.Allocator) runtime.Error!runtime.Value,
    };
}

fn materializeArrayWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
    host_userdata: *anyopaque,
    create: *const fn (*anyopaque, []const T, std.mem.Allocator) runtime.Error!runtime.Value,
) Error!runtime.Value {
    const values = try sequenceWithDestroy(T, allocator, adapter, input, convert, max_items, destroy);
    defer {
        if (destroy) |drop| for (values) |*value| drop(adapter, value, allocator);
        allocator.free(values);
    }
    return create(host_userdata, values, allocator);
}

pub fn frozenArrayWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
    host: *const FrozenArrayHost(T),
) Error!runtime.Value {
    return materializeArrayWithDestroy(T, allocator, adapter, input, convert, max_items, destroy, host.userdata, host.create);
}

pub fn frozenArray(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    host: *const FrozenArrayHost(T),
) Error!runtime.Value {
    return frozenArrayWithDestroy(T, allocator, adapter, input, convert, max_items, null, host);
}

pub fn observableArrayWithDestroy(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    destroy: ?*const fn (*const runtime.Adapter, *T, std.mem.Allocator) void,
    host: *const ObservableArrayHost(T),
) Error!runtime.Value {
    return materializeArrayWithDestroy(T, allocator, adapter, input, convert, max_items, destroy, host.userdata, host.create);
}

pub fn observableArray(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    input: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    max_items: usize,
    host: *const ObservableArrayHost(T),
) Error!runtime.Value {
    return observableArrayWithDestroy(T, allocator, adapter, input, convert, max_items, null, host);
}

test "async sequence normal completion returns ordered values without close" {
    const State = struct { next: usize = 0, closed: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 2) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.IteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed += 1;
            return .closed;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return @intCast(state.next);
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const async_adapter = AsyncIterableAdapter{
        .userdata = @ptrCast(&state),
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorCloseResult = Mock.close,
    };

    const values = try asyncSequence(u8, std.testing.allocator, &adapter, &async_adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4);
    defer std.testing.allocator.free(values);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, values);
    try std.testing.expectEqual(@as(usize, 0), state.closed);
}

test "async sequence abrupt completion closes and preserves conversion error" {
    const Owned = struct { value: u8 };
    const State = struct { next: usize = 0, destroyed: usize = 0, closed: usize = 0, close_completion: ?runtime.IteratorCompletion = null };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value, completion: runtime.IteratorCompletion) runtime.Error!runtime.IteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed += 1;
            state.close_completion = completion;
            return error.Unsupported;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!Owned {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            if (state.next == 2) return error.Exception;
            return .{ .value = @intCast(state.next) };
        }
        fn destroy(adapter: *const runtime.Adapter, item: *Owned, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed += 1;
            item.value = 0;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const async_adapter = AsyncIterableAdapter{
        .userdata = @ptrCast(&state),
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorCloseResult = Mock.close,
    };

    try std.testing.expectError(
        error.Exception,
        asyncSequenceWithDestroy(Owned, std.testing.allocator, &adapter, &async_adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4, Mock.destroy),
    );
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
    try std.testing.expectEqual(@as(usize, 1), state.closed);
    try std.testing.expectEqual(@as(?runtime.IteratorCompletion, .abrupt), state.close_completion);
}

test "async sequence releases an unobserved close promise on abrupt cleanup" {
    const State = struct { next: usize = 0, closes: usize = 0, close_releases: usize = 0, marker: u8 = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.IteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closes += 1;
            return .closed;
        }
        fn asyncClose(userdata: *anyopaque, _: runtime.Value, _: runtime.IteratorCompletion) runtime.Error!runtime.AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closes += 1;
            return .{ .status = .closed, .resolution = .{ .promise = .{ .handle = userdata }, .release = release } };
        }
        fn release(userdata: *anyopaque, _: *const runtime.PromiseResolution) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.close_releases += 1;
        }
        fn convert(_: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            return error.Exception;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const async_adapter = AsyncIterableAdapter{
        .userdata = @ptrCast(&state),
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorCloseResult = Mock.close,
        .iteratorCloseWithResolution = Mock.asyncClose,
    };

    try std.testing.expectError(
        error.Exception,
        asyncSequence(u8, std.testing.allocator, &adapter, &async_adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 2),
    );
    try std.testing.expectEqual(@as(usize, 1), state.closes);
    try std.testing.expectEqual(@as(usize, 1), state.close_releases);
}

test "array materialization destroys owned values when host creation fails" {
    const Owned = struct { bytes: []u8 };
    const State = struct { next: usize = 0, destroyed: usize = 0, host_calls: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 2) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(_: *anyopaque, _: runtime.Value) runtime.Error!void {
            return error.Unsupported;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, allocator: std.mem.Allocator) Error!Owned {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            const bytes = try allocator.alloc(u8, 8);
            bytes[0] = @intCast(state.next);
            return .{ .bytes = bytes };
        }
        fn destroy(adapter: *const runtime.Adapter, item: *Owned, allocator: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            allocator.free(item.bytes);
            state.destroyed += 1;
        }
        fn failCreate(userdata: *anyopaque, _: []const Owned, _: std.mem.Allocator) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.host_calls += 1;
            return error.Exception;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorClose = Mock.close,
    };
    const host = FrozenArrayHost(Owned){ .userdata = @ptrCast(&state), .create = Mock.failCreate };

    try std.testing.expectError(
        error.Exception,
        frozenArrayWithDestroy(Owned, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4, Mock.destroy, &host),
    );
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
    try std.testing.expectEqual(@as(usize, 2), state.destroyed);
}

test "frozen and observable materializers receive an owned ordered snapshot" {
    const State = struct { next: usize = 0, frozen_calls: usize = 0, observable_calls: usize = 0, mismatch: bool = false };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 2) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(_: *anyopaque, _: runtime.Value) runtime.Error!void {}
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return @intCast(state.next);
        }
        fn frozen(userdata: *anyopaque, values: []const u8, _: std.mem.Allocator) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.frozen_calls += 1;
            if (!std.mem.eql(u8, values, &.{ 1, 2 })) state.mismatch = true;
            return .{ .handle = userdata };
        }
        fn observable(userdata: *anyopaque, values: []const u8, _: std.mem.Allocator) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.observable_calls += 1;
            if (!std.mem.eql(u8, values, &.{ 1, 2 })) state.mismatch = true;
            return .{ .handle = userdata };
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorClose = Mock.close,
    };
    const frozen_host = FrozenArrayHost(u8){ .userdata = @ptrCast(&state), .create = Mock.frozen };
    _ = try frozenArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4, &frozen_host);

    state.next = 0;
    const observable_host = ObservableArrayHost(u8){ .userdata = @ptrCast(&state), .create = Mock.observable };
    _ = try observableArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4, &observable_host);

    try std.testing.expectEqual(@as(usize, 1), state.frozen_calls);
    try std.testing.expectEqual(@as(usize, 1), state.observable_calls);
    try std.testing.expect(!state.mismatch);
}

pub fn UnionBranch(comptime T: type) type {
    return struct {
        probe: *const fn (*const runtime.Adapter, runtime.Value) bool,
        convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
    };
}

/// Convert a nullable IDL value. Web IDL treats both JavaScript `null` and
/// `undefined` as the nullable value; every other value is passed to the inner
/// converter exactly once. The adapter remains responsible for the inner type
/// conversion and its observable errors.
pub fn nullableValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    convert: *const fn (*const runtime.Adapter, runtime.Value, std.mem.Allocator) Error!T,
) Error!?T {
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .null, .undefined => null,
        else => try convert(adapter, value, allocator),
    };
}

/// Convert a union using a bounded, host-supplied distinguishability plan.
/// Probes must be non-observable and must implement the WHATWG union
/// distinguishability decision for their branch. Once a probe matches, only
/// that branch is converted; conversion errors are returned unchanged and no
/// speculative branch conversion is attempted.
pub fn unionValueBounded(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    branches: []const UnionBranch(T),
    max_branches: usize,
) Error!T {
    if (branches.len > max_branches) return error.ResourceLimit;
    for (branches) |branch| {
        if (branch.probe(adapter, value)) return branch.convert(adapter, value, allocator);
    }
    return error.NoUnionBranch;
}

/// Branch probes must be non-observable type checks. Once a branch matches,
/// conversion runs once and no later candidate is attempted.
pub fn unionValue(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    branches: []const UnionBranch(T),
) Error!T {
    return unionValueBounded(T, allocator, adapter, value, branches, branches.len);
}

/// Convert a nullable union. The nullable union rule is applied before branch
/// selection, so both `null` and `undefined` become native `null`. A
/// non-nullish value follows the same bounded, non-speculative branch plan as
/// `unionValueBounded`; a dictionary branch may still explicitly match a
/// non-nullable `null`/`undefined` union input through its probe.
pub fn unionValueNullable(
    comptime T: type,
    allocator: std.mem.Allocator,
    adapter: *const runtime.Adapter,
    value: runtime.Value,
    branches: []const UnionBranch(T),
    max_branches: usize,
) Error!?T {
    if (branches.len > max_branches) return error.ResourceLimit;
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .null, .undefined => null,
        else => try unionValueBounded(T, allocator, adapter, value, branches, max_branches),
    };
}

test "nullable conversion maps nullish values without invoking the inner converter" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        null_value: Cell = .{ .kind = .null },
        undefined_value: Cell = .{ .kind = .undefined },
        number_value: Cell = .{ .kind = .number },
        convert_calls: usize = 0,
        fail_type: bool = false,
        fail_conversion: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.fail_type) return error.Exception;
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.convert_calls += 1;
            if (state.fail_conversion) return error.TypeError;
            return 9;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const null_value = runtime.Value{ .handle = @ptrCast(&state.null_value) };
    const undefined_value = runtime.Value{ .handle = @ptrCast(&state.undefined_value) };
    const number_value = runtime.Value{ .handle = @ptrCast(&state.number_value) };

    try std.testing.expectEqual(@as(?u8, null), try nullableValue(u8, std.testing.allocator, &adapter, null_value, Mock.convert));
    try std.testing.expectEqual(@as(?u8, null), try nullableValue(u8, std.testing.allocator, &adapter, undefined_value, Mock.convert));
    try std.testing.expectEqual(@as(?u8, 9), try nullableValue(u8, std.testing.allocator, &adapter, number_value, Mock.convert));
    try std.testing.expectEqual(@as(usize, 1), state.convert_calls);

    state.fail_conversion = true;
    try std.testing.expectError(error.TypeError, nullableValue(u8, std.testing.allocator, &adapter, number_value, Mock.convert));
    try std.testing.expectEqual(@as(usize, 2), state.convert_calls);

    state.fail_type = true;
    try std.testing.expectError(error.Exception, nullableValue(u8, std.testing.allocator, &adapter, number_value, Mock.convert));
    try std.testing.expectEqual(@as(usize, 2), state.convert_calls);
}

test "bounded union conversion selects one non-observable branch and preserves errors" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        number_value: Cell = .{ .kind = .number },
        string_value: Cell = .{ .kind = .string },
        symbol_value: Cell = .{ .kind = .symbol },
        conversions: usize = 0,
        fail_conversion: bool = false,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn isNumber(_: *const runtime.Adapter, value: runtime.Value) bool {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind == .number;
        }
        fn isString(_: *const runtime.Adapter, value: runtime.Value) bool {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind == .string;
        }
        fn convertNumber(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.conversions += 1;
            if (state.fail_conversion) return error.Exception;
            return 1;
        }
        fn convertString(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.conversions += 1;
            return 2;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const branches = [_]UnionBranch(u8){
        .{ .probe = Mock.isNumber, .convert = Mock.convertNumber },
        .{ .probe = Mock.isString, .convert = Mock.convertString },
    };
    const number_value = runtime.Value{ .handle = @ptrCast(&state.number_value) };
    const string_value = runtime.Value{ .handle = @ptrCast(&state.string_value) };
    const symbol_value = runtime.Value{ .handle = @ptrCast(&state.symbol_value) };

    try std.testing.expectEqual(@as(u8, 1), try unionValueBounded(u8, std.testing.allocator, &adapter, number_value, &branches, 2));
    try std.testing.expectEqual(@as(u8, 2), try unionValue(u8, std.testing.allocator, &adapter, string_value, &branches));
    try std.testing.expectEqual(@as(usize, 2), state.conversions);
    try std.testing.expectError(error.NoUnionBranch, unionValueBounded(u8, std.testing.allocator, &adapter, symbol_value, &branches, 2));
    try std.testing.expectEqual(@as(usize, 2), state.conversions);
    try std.testing.expectError(error.ResourceLimit, unionValueBounded(u8, std.testing.allocator, &adapter, number_value, &branches, 1));
    try std.testing.expectEqual(@as(usize, 2), state.conversions);

    state.fail_conversion = true;
    try std.testing.expectError(error.Exception, unionValueBounded(u8, std.testing.allocator, &adapter, number_value, &branches, 2));
    try std.testing.expectEqual(@as(usize, 3), state.conversions);
}

test "nullable union handles nullish input before bounded branch selection" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        null_value: Cell = .{ .kind = .null },
        undefined_value: Cell = .{ .kind = .undefined },
        number_value: Cell = .{ .kind = .number },
        conversions: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn isNumber(_: *const runtime.Adapter, value: runtime.Value) bool {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind == .number;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.conversions += 1;
            return 4;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const branches = [_]UnionBranch(u8){.{ .probe = Mock.isNumber, .convert = Mock.convert }};
    const null_value = runtime.Value{ .handle = @ptrCast(&state.null_value) };
    const undefined_value = runtime.Value{ .handle = @ptrCast(&state.undefined_value) };
    const number_value = runtime.Value{ .handle = @ptrCast(&state.number_value) };

    try std.testing.expectEqual(@as(?u8, null), try unionValueNullable(u8, std.testing.allocator, &adapter, null_value, &branches, 1));
    try std.testing.expectEqual(@as(?u8, null), try unionValueNullable(u8, std.testing.allocator, &adapter, undefined_value, &branches, 1));
    try std.testing.expectEqual(@as(?u8, 4), try unionValueNullable(u8, std.testing.allocator, &adapter, number_value, &branches, 1));
    try std.testing.expectEqual(@as(usize, 1), state.conversions);
}

test "sequence conversion closes only on abrupt completion" {
    const State = struct { next: usize = 0, closed: bool = false };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 3) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed = true;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return @intCast(state.next);
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorClose = Mock.close,
    };
    const values = try sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 8);
    defer std.testing.allocator.free(values);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, values);
    try std.testing.expect(!state.closed);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8194 rolls back JS-to-sequence ownership in reverse order" {
    const Owned = struct { value: u8 };
    const State = struct { next: usize = 0, destroyed: usize = 0, destroyed_values: [2]u8 = undefined, closed: bool = false };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.next == 3) return .{ .value = .{ .handle = userdata }, .done = true };
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed = true;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!Owned {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return .{ .value = @intCast(state.next) };
        }
        fn destroy(adapter: *const runtime.Adapter, item: *Owned, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed_values[state.destroyed] = item.value;
            state.destroyed += 1;
            item.value = 0;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .getIterator = Mock.getIterator, .iteratorNext = Mock.next, .iteratorClose = Mock.close };
    try std.testing.expectError(error.ResourceLimit, sequenceWithDestroy(Owned, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 2, Mock.destroy));
    try std.testing.expectEqual(@as(usize, 2), state.destroyed);
    try std.testing.expectEqualSlices(u8, &.{ 2, 1 }, state.destroyed_values[0..state.destroyed]);
    try std.testing.expect(state.closed);
}

test "sequence allocation failures release converted owned elements" {
    const Harness = struct {
        const Owned = struct { bytes: []u8 };
        const State = struct { next: usize = 0, destroyed: usize = 0 };
        const Mock = struct {
            fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                return .object;
            }
            fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                return 0;
            }
            fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
                return &.{};
            }
            fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
            fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
            fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
                return value;
            }
            fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
                const state: *State = @ptrCast(@alignCast(userdata));
                if (state.next == 3) return .{ .value = .{ .handle = userdata }, .done = true };
                state.next += 1;
                return .{ .value = .{ .handle = userdata }, .done = false };
            }
            fn close(_: *anyopaque, _: runtime.Value) runtime.Error!void {}
            fn convert(adapter: *const runtime.Adapter, _: runtime.Value, allocator: std.mem.Allocator) Error!Owned {
                const state: *State = @ptrCast(@alignCast(adapter.userdata));
                const bytes = try allocator.alloc(u8, 32);
                bytes[0] = @intCast(state.next);
                return .{ .bytes = bytes };
            }
            fn destroy(adapter: *const runtime.Adapter, item: *Owned, allocator: std.mem.Allocator) void {
                const state: *State = @ptrCast(@alignCast(adapter.userdata));
                allocator.free(item.bytes);
                state.destroyed += 1;
            }
        };
        fn run(allocator: std.mem.Allocator) !void {
            var state = State{};
            const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .getIterator = Mock.getIterator, .iteratorNext = Mock.next, .iteratorClose = Mock.close };
            const values = try sequenceWithDestroy(Owned, allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 8, Mock.destroy);
            for (values) |*item| Mock.destroy(&adapter, item, allocator);
            allocator.free(values);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Harness.run, .{});
}

test "final slice allocation failure does not close a completed iterator" {
    const Harness = struct {
        const Owned = struct { bytes: []u8 };
        const State = struct { next: usize = 0, done: bool = false, closed: bool = false, destroyed: usize = 0 };
        const Mock = struct {
            fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
                return .object;
            }
            fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
                return 0;
            }
            fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
                return &.{};
            }
            fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
            fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
                return error.Unsupported;
            }
            fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
                return value;
            }
            fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
                const state: *State = @ptrCast(@alignCast(userdata));
                if (state.next == 2) {
                    state.done = true;
                    return .{ .value = .{ .handle = userdata }, .done = true };
                }
                state.next += 1;
                return .{ .value = .{ .handle = userdata }, .done = false };
            }
            fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
                const state: *State = @ptrCast(@alignCast(userdata));
                state.closed = true;
                return error.Unsupported;
            }
            fn convert(adapter: *const runtime.Adapter, _: runtime.Value, allocator: std.mem.Allocator) Error!Owned {
                const state: *State = @ptrCast(@alignCast(adapter.userdata));
                return .{ .bytes = try allocator.alloc(u8, state.next + 1) };
            }
            fn destroy(adapter: *const runtime.Adapter, item: *Owned, allocator: std.mem.Allocator) void {
                const state: *State = @ptrCast(@alignCast(adapter.userdata));
                allocator.free(item.bytes);
                state.destroyed += 1;
            }
        };
        fn run(allocator: std.mem.Allocator) !void {
            var state = State{};
            const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .getIterator = Mock.getIterator, .iteratorNext = Mock.next, .iteratorClose = Mock.close };
            const result = sequenceWithDestroy(Owned, allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 8, Mock.destroy) catch |err| {
                if (state.done) try std.testing.expect(!state.closed);
                return err;
            };
            for (result) |*item| Mock.destroy(&adapter, item, allocator);
            allocator.free(result);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Harness.run, .{});
}

test "iterator close failure never replaces the original conversion error" {
    const State = struct { closed: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            return error.TypeError;
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed += 1;
            return error.Unsupported;
        }
        fn convert(_: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            return 0;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .getIterator = Mock.getIterator, .iteratorNext = Mock.next, .iteratorClose = Mock.close };
    try std.testing.expectError(error.TypeError, sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 4));
    try std.testing.expectEqual(@as(usize, 1), state.closed);
}

test "sequence resource limit closes once and preserves converted ownership" {
    const State = struct { next: usize = 0, closed: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            return value;
        }
        fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.next += 1;
            return .{ .value = .{ .handle = userdata }, .done = false };
        }
        fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closed += 1;
        }
        fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            return @intCast(state.next);
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getIterator = Mock.getIterator,
        .iteratorNext = Mock.next,
        .iteratorClose = Mock.close,
    };
    try std.testing.expectError(
        error.ResourceLimit,
        sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, Mock.convert, 2),
    );
    try std.testing.expectEqual(@as(usize, 3), state.next);
    try std.testing.expectEqual(@as(usize, 1), state.closed);
}

test "dictionary conversion gets fields once in declaration order and applies defaults" {
    const Cell = struct { kind: runtime.ValueKind, tag: u8 = 0 };
    const State = struct {
        object: Cell = .{ .kind = .object },
        first: Cell = .{ .kind = .number, .tag = 7 },
        missing: Cell = .{ .kind = .undefined },
        default_value: Cell = .{ .kind = .number, .tag = 9 },
        gets: [3][]const u8 = undefined,
        get_count: usize = 0,
        assigned: [2]u8 = .{ 0, 0 },
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets[state.get_count] = key;
            state.get_count += 1;
            if (std.mem.eql(u8, key, "first")) return .{ .handle = @ptrCast(&state.first) };
            return .{ .handle = @ptrCast(&state.missing) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assignFirst(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[0] = cell.tag;
        }
        fn assignDefault(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[1] = cell.tag;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const fields = [_]DictionaryField{
        .{ .name = "first", .assign = Mock.assignFirst },
        .{ .name = "second", .default_value = .{ .handle = @ptrCast(&state.default_value) }, .assign = Mock.assignDefault },
        .{ .name = "third", .assign = Mock.assignDefault },
    };
    try dictionary(&adapter, .{ .handle = @ptrCast(&state.object) }, @ptrCast(&state), &fields);
    try std.testing.expectEqual(@as(usize, 3), state.get_count);
    try std.testing.expectEqualStrings("first", state.gets[0]);
    try std.testing.expectEqualStrings("second", state.gets[1]);
    try std.testing.expectEqualStrings("third", state.gets[2]);
    try std.testing.expectEqual(@as(u8, 7), state.assigned[0]);
    try std.testing.expectEqual(@as(u8, 9), state.assigned[1]);
}

test "dictionary conversion rejects primitive input and missing required members" {
    const Cell = struct { kind: runtime.ValueKind };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assign(_: *anyopaque, _: runtime.Value) Error!void {
            return;
        }
    };
    var number = Cell{ .kind = .number };
    var object = Cell{ .kind = .object };
    var missing = Cell{ .kind = .undefined };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&object), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const field = [_]DictionaryField{.{ .name = "required", .required = true, .assign = Mock.assign }};
    try std.testing.expectError(error.TypeError, dictionary(&adapter, .{ .handle = @ptrCast(&number) }, @ptrCast(&object), &field));
    const missing_adapter = runtime.Adapter{ .userdata = @ptrCast(&missing), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    try std.testing.expectError(error.RequiredMemberMissing, dictionary(&missing_adapter, .{ .handle = @ptrCast(&missing) }, @ptrCast(&object), &field));
}

test "dictionary conversion boxes primitive input once before member lookup" {
    const Cell = struct { kind: runtime.ValueKind, tag: u8 = 0 };
    const State = struct {
        primitive: Cell = .{ .kind = .number },
        boxed: Cell = .{ .kind = .object },
        member: Cell = .{ .kind = .number, .tag = 42 },
        boxes: usize = 0,
        gets: usize = 0,
        assigned: u8 = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, object: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (!std.mem.eql(u8, key, "value") or object.handle != @as(*anyopaque, @ptrCast(&state.boxed))) return error.Exception;
            state.gets += 1;
            return .{ .handle = @ptrCast(&state.member) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn toObject(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (value.handle != @as(*anyopaque, @ptrCast(&state.primitive))) return error.Exception;
            state.boxes += 1;
            return .{ .handle = @ptrCast(&state.boxed) };
        }
        fn assign(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            state.assigned = (@as(*Cell, @ptrCast(@alignCast(value.handle)))).tag;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const fields = [_]DictionaryField{.{ .name = "value", .assign = Mock.assign }};
    const boxing = DictionaryObjectAdapter{ .adapter = &adapter, .toObject = Mock.toObject };
    try dictionaryWithObjectConversion(
        &adapter,
        .{ .handle = @ptrCast(&state.primitive) },
        @ptrCast(&state),
        &fields,
        &boxing,
    );
    try std.testing.expectEqual(@as(usize, 1), state.boxes);
    try std.testing.expectEqual(@as(usize, 1), state.gets);
    try std.testing.expectEqual(@as(u8, 42), state.assigned);
}

test "null and undefined dictionary inputs use empty-dictionary semantics" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        null_input: Cell = .{ .kind = .null },
        undefined_input: Cell = .{ .kind = .undefined },
        object_input: Cell = .{ .kind = .object },
        null_member: Cell = .{ .kind = .null },
        undefined_member: Cell = .{ .kind = .undefined },
        default_member: Cell = .{ .kind = .number },
        gets: usize = 0,
        assigned: [2]runtime.ValueKind = .{ .undefined, .undefined },
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets += 1;
            if (std.mem.eql(u8, key, "value")) return .{ .handle = @ptrCast(&state.null_member) };
            return .{ .handle = @ptrCast(&state.undefined_member) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assignFirst(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[0] = cell.kind;
        }
        fn assignSecond(context: *anyopaque, value: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            state.assigned[1] = cell.kind;
        }
        fn defaultValue(_: *const runtime.Adapter, context: *anyopaque) Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(context));
            return .{ .handle = @ptrCast(&state.default_member) };
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const required_fields = [_]DictionaryField{
        .{ .name = "default", .default_factory = Mock.defaultValue, .assign = Mock.assignFirst },
        .{ .name = "required", .required = true, .assign = Mock.assignSecond },
    };
    try std.testing.expectError(error.RequiredMemberMissing, dictionary(&adapter, .{ .handle = @ptrCast(&state.null_input) }, @ptrCast(&state), &required_fields));
    try std.testing.expectEqual(@as(usize, 0), state.gets);
    try std.testing.expectEqual(runtime.ValueKind.number, state.assigned[0]);

    state.assigned = .{ .undefined, .undefined };
    try dictionary(&adapter, .{ .handle = @ptrCast(&state.undefined_input) }, @ptrCast(&state), required_fields[0..1]);
    try std.testing.expectEqual(runtime.ValueKind.number, state.assigned[0]);

    state.assigned = .{ .undefined, .undefined };
    const present_fields = [_]DictionaryField{
        .{ .name = "missing", .assign = Mock.assignFirst },
        .{ .name = "value", .assign = Mock.assignSecond },
    };
    try dictionary(&adapter, .{ .handle = @ptrCast(&state.object_input) }, @ptrCast(&state), &present_fields);
    try std.testing.expectEqual(@as(usize, 2), state.gets);
    try std.testing.expectEqual(runtime.ValueKind.null, state.assigned[1]);
}

test "dictionaryOrdered sorts inherited groups and member names" {
    const Cell = struct { kind: runtime.ValueKind = .object };
    const State = struct { object: Cell = .{}, gets: [4][]const u8 = undefined, count: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets[state.count] = key;
            state.count += 1;
            return .{ .handle = @ptrCast(&state.object) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assign(_: *anyopaque, _: runtime.Value) Error!void {
            return;
        }
    };
    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const unsorted = [_]DictionaryField{
        .{ .name = "z", .order_group = 0, .assign = Mock.assign },
        .{ .name = "c", .order_group = 0, .assign = Mock.assign },
        .{ .name = "b", .order_group = 1, .assign = Mock.assign },
        .{ .name = "a", .order_group = 1, .assign = Mock.assign },
    };
    var scratch: [4]DictionaryField = undefined;
    try dictionaryOrdered(&adapter, .{ .handle = @ptrCast(&state.object) }, @ptrCast(&state), &unsorted, &scratch);
    try std.testing.expectEqualStrings("c", state.gets[0]);
    try std.testing.expectEqualStrings("z", state.gets[1]);
    try std.testing.expectEqualStrings("a", state.gets[2]);
    try std.testing.expectEqualStrings("b", state.gets[3]);
}

test "dictionary transaction cleans only state acquired by this conversion" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        object: Cell = .{ .kind = .object },
        missing: Cell = .{ .kind = .undefined },
        partial: Cell = .{ .kind = .object },
        acquired: usize = 0,
        destroyed: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (std.mem.eql(u8, key, "missing")) return .{ .handle = @ptrCast(&state.missing) };
            return .{ .handle = @ptrCast(&state.partial) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assignPartial(context: *anyopaque, _: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            state.acquired += 1;
            return error.TypeError;
        }
        fn assignMissing(_: *anyopaque, _: runtime.Value) Error!void {
            return;
        }
        fn alwaysInitialized(_: *anyopaque) bool {
            return true;
        }
        fn destroy(context: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(context));
            state.destroyed += 1;
        }
    };
    var state = State{};
    var initialized = [_]bool{ false, false };
    var transaction = DictionaryTransaction{ .initialized = &initialized };
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const fields = [_]DictionaryField{
        .{ .name = "missing", .assign = Mock.assignMissing, .is_initialized = Mock.alwaysInitialized, .destroy = Mock.destroy },
        .{ .name = "partial", .assign = Mock.assignPartial, .is_initialized = Mock.alwaysInitialized, .destroy = Mock.destroy },
    };
    try std.testing.expectError(error.TypeError, dictionaryWithTransaction(&adapter, .{ .handle = @ptrCast(&state.object) }, @ptrCast(&state), &fields, &transaction));
    try std.testing.expectEqual(@as(usize, 1), state.acquired);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
    try std.testing.expect(!initialized[0]);
    // Failed conversions clear the transaction ledger after cleanup so it
    // cannot be reused as stale ownership evidence.
    try std.testing.expect(!initialized[1]);
}

test "dictionary preserves property errors and cleans earlier owned fields" {
    const Cell = struct { kind: runtime.ValueKind };
    const State = struct {
        object: Cell = .{ .kind = .object },
        first: Cell = .{ .kind = .number },
        destroyed: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(value.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (std.mem.eql(u8, key, "first")) return .{ .handle = @ptrCast(&state.first) };
            return error.Exception;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assign(_: *anyopaque, _: runtime.Value) Error!void {}
        fn destroy(context: *anyopaque) void {
            const state: *State = @ptrCast(@alignCast(context));
            state.destroyed += 1;
        }
    };
    var state = State{};
    var initialized = [_]bool{ false, false };
    var transaction = DictionaryTransaction{ .initialized = &initialized };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const fields = [_]DictionaryField{
        .{ .name = "first", .assign = Mock.assign, .destroy = Mock.destroy },
        .{ .name = "second", .assign = Mock.assign, .destroy = Mock.destroy },
    };
    try std.testing.expectError(
        error.Exception,
        dictionaryWithTransaction(&adapter, .{ .handle = @ptrCast(&state.object) }, @ptrCast(&state), &fields, &transaction),
    );
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
    try std.testing.expectEqual(@as(bool, false), initialized[0]);
    try std.testing.expectEqual(@as(bool, false), initialized[1]);
}

test "dictionary plan rejects duplicate inherited members" {
    const Mock = struct {
        fn assign(_: *anyopaque, _: runtime.Value) Error!void {}
    };
    const fields = [_]DictionaryField{
        .{ .name = "x", .assign = Mock.assign },
        .{ .name = "x", .order_group = 1, .assign = Mock.assign },
    };
    try std.testing.expect(!dictionaryFieldsOrdered(&fields));
    try std.testing.expect(dictionaryFieldsOrdered(fields[0..1]));
}

test "record key contract is ordered, bounded, and explicitly released" {
    const State = struct {
        keys: [2]runtime.PropertyKey = .{ "first", "second" },
        enumerations: usize = 0,
        releases: usize = 0,
        ignore_limit: bool = false,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn enumerate(
            userdata: *anyopaque,
            _: runtime.Value,
            _: std.mem.Allocator,
            max_entries: usize,
        ) Error!RecordKeySnapshot {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.enumerations += 1;
            if (!state.ignore_limit and max_entries < state.keys.len) return error.ResourceLimit;
            return .{
                .keys = state.keys[0..],
                .release_context = userdata,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, _: std.mem.Allocator) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const record_adapter = RecordAdapter{
        .adapter = &adapter,
        .enumerateOwnEnumerableStringKeys = Mock.enumerate,
    };
    const object = runtime.Value{ .handle = @ptrCast(&state) };

    const snapshot = try enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 2);
    try std.testing.expectEqual(@as(usize, 1), state.enumerations);
    try std.testing.expectEqualStrings("first", snapshot.keys[0]);
    try std.testing.expectEqualStrings("second", snapshot.keys[1]);
    _ = try releaseRecordKeysPreserving(u8, snapshot, std.testing.allocator, @as(Error!u8, 7));
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    try std.testing.expectError(
        error.ResourceLimit,
        enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 1),
    );
    try std.testing.expectEqual(@as(usize, 2), state.enumerations);
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.ignore_limit = true;
    try std.testing.expectError(
        error.ResourceLimit,
        enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 1),
    );
    // The defensive wrapper releases a malformed oversized result before
    // reporting the bound violation.
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "record key release preserves an abrupt error and exposes normal release errors" {
    const State = struct {
        releases: usize = 0,
        release_error: ?Error = null,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) Error!RecordKeySnapshot {
            return .{
                .keys = &.{"key"},
                .release_context = userdata,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, _: std.mem.Allocator) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
            if (state.release_error) |err| return err;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const record_adapter = RecordAdapter{
        .adapter = &adapter,
        .enumerateOwnEnumerableStringKeys = Mock.enumerate,
    };
    const object = runtime.Value{ .handle = @ptrCast(&state) };

    var snapshot = try enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 1);
    try std.testing.expectEqual(@as(u8, 7), try releaseRecordKeysPreserving(
        u8,
        snapshot,
        std.testing.allocator,
        @as(Error!u8, 7),
    ));
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.release_error = error.TypeError;
    snapshot = try enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 1);
    try std.testing.expectError(
        error.Exception,
        releaseRecordKeysPreserving(u8, snapshot, std.testing.allocator, @as(Error!u8, error.Exception)),
    );
    try std.testing.expectEqual(@as(usize, 2), state.releases);

    snapshot = try enumerateRecordKeys(&record_adapter, object, std.testing.allocator, 1);
    try std.testing.expectError(
        error.TypeError,
        releaseRecordKeysPreserving(u8, snapshot, std.testing.allocator, @as(Error!u8, 7)),
    );
    try std.testing.expectEqual(@as(usize, 3), state.releases);
}

test "record conversion preserves order and applies last value for equal converted keys" {
    const Cell = struct { kind: runtime.ValueKind, tag: u8 = 0 };
    const State = struct {
        object: Cell = .{ .kind = .object },
        values: [3]Cell = .{
            .{ .kind = .number, .tag = 3 },
            .{ .kind = .number, .tag = 4 },
            .{ .kind = .number, .tag = 9 },
        },
        keys: [3]runtime.PropertyKey = .{ "first", "second", "third" },
        key_count: usize = 3,
        gets: [3]runtime.PropertyKey = undefined,
        get_count: usize = 0,
        releases: usize = 0,
        destroyed_keys: usize = 0,
        destroyed_values: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, input: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(input.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, property_key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets[state.get_count] = property_key;
            state.get_count += 1;
            if (std.mem.eql(u8, property_key, "first")) return .{ .handle = @ptrCast(&state.values[0]) };
            if (std.mem.eql(u8, property_key, "second")) return .{ .handle = @ptrCast(&state.values[1]) };
            if (std.mem.eql(u8, property_key, "third")) return .{ .handle = @ptrCast(&state.values[2]) };
            return error.Exception;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, max_entries: usize) Error!RecordKeySnapshot {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (state.key_count > max_entries) return error.ResourceLimit;
            return .{ .keys = state.keys[0..state.key_count], .release_context = userdata, .release = release };
        }
        fn release(userdata: *anyopaque, _: std.mem.Allocator) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn keyConvert(_: *const runtime.Adapter, property_key: runtime.PropertyKey, _: std.mem.Allocator) Error!u8 {
            if (std.mem.eql(u8, property_key, "first") or std.mem.eql(u8, property_key, "second")) return 1;
            if (std.mem.eql(u8, property_key, "third")) return 2;
            return 3;
        }
        fn equal(left: *const u8, right: *const u8) bool {
            return left.* == right.*;
        }
        fn valueConvert(_: *const runtime.Adapter, raw: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const cell: *Cell = @ptrCast(@alignCast(raw.handle));
            return cell.tag;
        }
        fn destroyKey(adapter: *const runtime.Adapter, _: *u8, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed_keys += 1;
        }
        fn destroyValue(adapter: *const runtime.Adapter, _: *u8, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed_values += 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerateOwnEnumerableStringKeys = Mock.enumerate };
    const result = try recordValueWithDestroy(
        u8,
        u8,
        std.testing.allocator,
        &record_adapter,
        .{ .handle = @ptrCast(&state.object) },
        Mock.keyConvert,
        Mock.equal,
        Mock.valueConvert,
        3,
        Mock.destroyKey,
        Mock.destroyValue,
    );
    try std.testing.expectEqual(@as(usize, 3), state.get_count);
    try std.testing.expectEqualStrings("first", state.gets[0]);
    try std.testing.expectEqualStrings("second", state.gets[1]);
    try std.testing.expectEqualStrings("third", state.gets[2]);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 2), result.len);
    try std.testing.expectEqual(@as(u8, 1), result[0].key);
    try std.testing.expectEqual(@as(u8, 4), result[0].value);
    try std.testing.expectEqual(@as(u8, 2), result[1].key);
    try std.testing.expectEqual(@as(u8, 9), result[1].value);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed_keys);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed_values);

    cleanupRecordEntries(u8, u8, &adapter, result, std.testing.allocator, Mock.destroyKey, Mock.destroyValue);
    std.testing.allocator.free(result);
    try std.testing.expectEqual(@as(usize, 3), state.destroyed_keys);
    try std.testing.expectEqual(@as(usize, 3), state.destroyed_values);
}

test "record conversion cleans owned entries and preserves abrupt errors" {
    const Cell = struct { kind: runtime.ValueKind, tag: u8 = 0 };
    const State = struct {
        object: Cell = .{ .kind = .object },
        first: Cell = .{ .kind = .number, .tag = 7 },
        keys: [2]runtime.PropertyKey = .{ "first", "missing" },
        get_count: usize = 0,
        releases: usize = 0,
        destroyed_keys: usize = 0,
        destroyed_values: usize = 0,
        release_error: ?Error = error.TypeError,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, input: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(input.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, property_key: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.get_count += 1;
            if (std.mem.eql(u8, property_key, "first")) return .{ .handle = @ptrCast(&state.first) };
            return error.Exception;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) Error!RecordKeySnapshot {
            return .{ .keys = &[_]runtime.PropertyKey{ "first", "missing" }, .release_context = userdata, .release = release };
        }
        fn release(userdata: *anyopaque, _: std.mem.Allocator) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
            if (state.release_error) |err| return err;
        }
        fn keyConvert(_: *const runtime.Adapter, _: runtime.PropertyKey, _: std.mem.Allocator) Error!u8 {
            return 1;
        }
        fn equal(left: *const u8, right: *const u8) bool {
            return left.* == right.*;
        }
        fn valueConvert(_: *const runtime.Adapter, raw: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const cell: *Cell = @ptrCast(@alignCast(raw.handle));
            return cell.tag;
        }
        fn destroyKey(adapter: *const runtime.Adapter, _: *u8, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed_keys += 1;
        }
        fn destroyValue(adapter: *const runtime.Adapter, _: *u8, _: std.mem.Allocator) void {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.destroyed_values += 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerateOwnEnumerableStringKeys = Mock.enumerate };
    try std.testing.expectError(
        error.Exception,
        recordValueWithDestroy(
            u8,
            u8,
            std.testing.allocator,
            &record_adapter,
            .{ .handle = @ptrCast(&state.object) },
            Mock.keyConvert,
            Mock.equal,
            Mock.valueConvert,
            2,
            Mock.destroyKey,
            Mock.destroyValue,
        ),
    );
    try std.testing.expectEqual(@as(usize, 2), state.get_count);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 2), state.destroyed_keys);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed_values);
}

test "record conversion rejects duplicate raw keys before a second Get" {
    const Cell = struct { kind: runtime.ValueKind = .object };
    const State = struct { object: Cell = .{}, gets: usize = 0, releases: usize = 0 };
    const Mock = struct {
        fn typeOf(_: *anyopaque, input: runtime.Value) runtime.Error!runtime.ValueKind {
            const cell: *Cell = @ptrCast(@alignCast(input.handle));
            return cell.kind;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.gets += 1;
            return .{ .handle = @ptrCast(&state.object) };
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) Error!RecordKeySnapshot {
            return .{ .keys = &[_]runtime.PropertyKey{ "same", "same" }, .release_context = userdata, .release = release };
        }
        fn release(userdata: *anyopaque, _: std.mem.Allocator) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn keyConvert(_: *const runtime.Adapter, _: runtime.PropertyKey, _: std.mem.Allocator) Error!u8 {
            return 1;
        }
        fn equal(left: *const u8, right: *const u8) bool {
            return left.* == right.*;
        }
        fn valueConvert(_: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            return 0;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerateOwnEnumerableStringKeys = Mock.enumerate };
    try std.testing.expectError(
        error.DuplicateRecordKey,
        recordValue(u8, u8, std.testing.allocator, &record_adapter, .{ .handle = @ptrCast(&state.object) }, Mock.keyConvert, Mock.equal, Mock.valueConvert, 2),
    );
    try std.testing.expectEqual(@as(usize, 1), state.gets);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "dictionary and record conversion keep host property results alive through conversion" {
    const State = struct {
        input: u8 = 0,
        raw: u8 = 0,
        live: bool = false,
        releases: usize = 0,
        dictionary_saw_live: bool = false,
        record_saw_live: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (value.handle == @as(*anyopaque, @ptrCast(&state.input))) return .object;
            if (value.handle == @as(*anyopaque, @ptrCast(&state.raw))) return .string;
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn getProperty(userdata: *anyopaque, _: runtime.Value, _: runtime.OwnPropertyKey) runtime.Error!runtime.PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.live = true;
            return .{ .value = .{ .handle = @ptrCast(&state.raw) }, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const runtime.PropertyResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.live = false;
            state.releases += 1;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn assign(context: *anyopaque, _: runtime.Value) Error!void {
            const state: *State = @ptrCast(@alignCast(context));
            state.dictionary_saw_live = state.live;
        }
        fn enumerate(userdata: *anyopaque, _: runtime.Value, _: std.mem.Allocator, _: usize) Error!RecordKeySnapshot {
            return .{ .keys = &.{"value"}, .release_context = userdata, .release = releaseSnapshot };
        }
        fn releaseSnapshot(_: *anyopaque, _: std.mem.Allocator) Error!void {}
        fn convertKey(_: *const runtime.Adapter, key: runtime.PropertyKey, _: std.mem.Allocator) Error!runtime.PropertyKey {
            return key;
        }
        fn equal(left: *const runtime.PropertyKey, right: *const runtime.PropertyKey) bool {
            return std.mem.eql(u8, left.*, right.*);
        }
        fn convertValue(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
            const state: *State = @ptrCast(@alignCast(adapter.userdata));
            state.record_saw_live = state.live;
            return 1;
        }
    };

    var state = State{};
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.getProperty,
        .call = Mock.call,
    };
    const input = runtime.Value{ .handle = @ptrCast(&state.input) };
    const fields = [_]DictionaryField{.{ .name = "value", .assign = Mock.assign }};
    try dictionary(&adapter, input, @ptrCast(&state), &fields);
    try std.testing.expect(state.dictionary_saw_live);
    try std.testing.expect(!state.live);

    const record_adapter = RecordAdapter{ .adapter = &adapter, .enumerateOwnEnumerableStringKeys = Mock.enumerate };
    const entries = try recordValue(runtime.PropertyKey, u8, std.testing.allocator, &record_adapter, input, Mock.convertKey, Mock.equal, Mock.convertValue, 1);
    defer std.testing.allocator.free(entries);
    try std.testing.expect(state.record_saw_live);
    try std.testing.expect(!state.live);
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

const NormativeSequenceFixture = struct {
    position: usize = 0,
    item_count: usize = 3,
    fail_at: ?usize = null,
    close_count: usize = 0,
    destroyed: usize = 0,
    host_calls: usize = 0,
    host_error: bool = false,
    kind: runtime.ValueKind = .object,
    seen: [8]u8 = undefined,
    seen_len: usize = 0,

    fn typeOf(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
        return (@as(*NormativeSequenceFixture, @ptrCast(@alignCast(userdata)))).kind;
    }

    fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
        return 0;
    }

    fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
        return &.{};
    }

    fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
        return error.Unsupported;
    }

    fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
        return error.Unsupported;
    }

    fn getIterator(_: *anyopaque, value: runtime.Value) runtime.Error!runtime.Value {
        return value;
    }

    fn next(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.IteratorStep {
        const state: *NormativeSequenceFixture = @ptrCast(@alignCast(userdata));
        if (state.position == state.item_count) return .{ .value = .{ .handle = userdata }, .done = true };
        state.position += 1;
        return .{ .value = .{ .handle = userdata }, .done = false };
    }

    fn close(userdata: *anyopaque, _: runtime.Value) runtime.Error!void {
        (@as(*NormativeSequenceFixture, @ptrCast(@alignCast(userdata)))).close_count += 1;
    }

    fn convert(adapter: *const runtime.Adapter, _: runtime.Value, _: std.mem.Allocator) Error!u8 {
        const state: *NormativeSequenceFixture = @ptrCast(@alignCast(adapter.userdata));
        if (state.fail_at) |fail_at| if (state.position == fail_at) return error.Exception;
        return @intCast(state.position);
    }

    fn destroy(adapter: *const runtime.Adapter, _: *u8, _: std.mem.Allocator) void {
        (@as(*NormativeSequenceFixture, @ptrCast(@alignCast(adapter.userdata)))).destroyed += 1;
    }

    fn create(userdata: *anyopaque, values: []const u8, _: std.mem.Allocator) runtime.Error!runtime.Value {
        const state: *NormativeSequenceFixture = @ptrCast(@alignCast(userdata));
        state.host_calls += 1;
        if (state.host_error) return error.Exception;
        state.seen_len = values.len;
        @memcpy(state.seen[0..values.len], values);
        return .{ .handle = userdata };
    }

    fn makeAdapter(state: *NormativeSequenceFixture) runtime.Adapter {
        return .{
            .userdata = @ptrCast(state),
            .typeOf = typeOf,
            .toNumber = number,
            .toStringUtf16 = string,
            .get = get,
            .call = call,
            .getIterator = getIterator,
            .iteratorNext = next,
            .iteratorClose = close,
        };
    }
};

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8234 creates a sequence from an iterable in order" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const values = try sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8);
    defer std.testing.allocator.free(values);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, values);
    try std.testing.expectEqual(@as(usize, 0), state.close_count);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8377 closes an iterator after an element conversion abrupt completion" {
    var state = NormativeSequenceFixture{ .fail_at = 2 };
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    try std.testing.expectError(
        error.Exception,
        sequenceWithDestroy(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, NormativeSequenceFixture.destroy),
    );
    try std.testing.expectEqual(@as(usize, 1), state.close_count);
    try std.testing.expectEqual(@as(usize, 1), state.destroyed);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8393 rejects a non-object iterator result" {
    var state = NormativeSequenceFixture{ .kind = .number };
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    try std.testing.expectError(
        error.TypeError,
        sequence(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8),
    );
    try std.testing.expectEqual(@as(usize, 0), state.close_count);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8418 applies a sequence resource bound and closes once" {
    var state = NormativeSequenceFixture{ .item_count = 4 };
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    try std.testing.expectError(
        error.ResourceLimit,
        sequenceWithDestroy(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 2, NormativeSequenceFixture.destroy),
    );
    try std.testing.expectEqual(@as(usize, 1), state.close_count);
    try std.testing.expectEqual(@as(usize, 2), state.destroyed);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8456 concatN preserves source order and rejects bounded overflow" {
    const parts = [_][]const u8{ &.{ 1, 2 }, &.{3}, &.{ 4, 5 } };
    const joined = try concatN(u8, std.testing.allocator, &parts, 5);
    defer std.testing.allocator.free(joined);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5 }, joined);
    try std.testing.expectError(error.ResourceLimit, concatN(u8, std.testing.allocator, &parts, 4));
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9514 materializes a frozen array from the converted snapshot" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = FrozenArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    _ = try frozenArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host);
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, state.seen[0..state.seen_len]);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9528 propagates frozen-array host failure after conversion" {
    var state = NormativeSequenceFixture{ .host_error = true };
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = FrozenArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    try std.testing.expectError(
        error.Exception,
        frozenArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host),
    );
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9548 concatN allocation failure leaves input snapshots untouched" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const parts = [_][]const u8{ &.{ 1, 2, 3 }, &.{ 4, 5, 6 } };
            const joined = try concatN(u8, allocator, &parts, 8);
            defer allocator.free(joined);
            try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6 }, joined);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9570 materializes an observable-array snapshot without retaining iterator storage" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = ObservableArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    _ = try observableArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host);
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, state.seen[0..state.seen_len]);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8727 creates FrozenArray from one ordered iterable snapshot" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = FrozenArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    _ = try frozenArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host);
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, state.seen[0..state.seen_len]);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8738 routes ObservableArray through its host exotic object" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = ObservableArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    _ = try observableArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host);
    try std.testing.expectEqual(@as(usize, 1), state.host_calls);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, state.seen[0..state.seen_len]);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8749 passes the ObservableArray backing list in source order" {
    var state = NormativeSequenceFixture{};
    const adapter = NormativeSequenceFixture.makeAdapter(&state);
    const host = ObservableArrayHost(u8){ .userdata = @ptrCast(&state), .create = NormativeSequenceFixture.create };
    _ = try observableArray(u8, std.testing.allocator, &adapter, .{ .handle = @ptrCast(&state) }, NormativeSequenceFixture.convert, 8, &host);
    try std.testing.expectEqual(@as(usize, 3), state.seen_len);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, state.seen[0..state.seen_len]);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors" {
    const State = struct {
        realm: runtime.Value,
        target: runtime.Value,
        getter: runtime.Value,
        setter: runtime.Value,
        define_calls: usize = 0,
        initial_calls: usize = 0,
        last_descriptor: runtime.PropertyDescriptor = .{},
        last_identifier: runtime.PropertyKey = "",
        last_kind: runtime.InitialObjectKind = .interface_object,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: runtime.Value) runtime.Error!runtime.ValueKind {
            const s = state(userdata);
            if (value.handle == s.getter.handle or value.handle == s.setter.handle) return .function;
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn isCallable(userdata: *anyopaque, value: runtime.Value) runtime.Error!bool {
            const s = state(userdata);
            return value.handle == s.getter.handle or value.handle == s.setter.handle;
        }
        fn realm(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.Value {
            return state(userdata).realm;
        }
        fn initial(userdata: *anyopaque, _: runtime.Value, descriptor: runtime.InitialObjectDescriptor) runtime.Error!runtime.Value {
            const s = state(userdata);
            s.initial_calls += 1;
            s.last_kind = descriptor.kind;
            s.last_identifier = descriptor.identifier;
            return switch (descriptor.kind) {
                .attribute_getter => s.getter,
                .attribute_setter => s.setter,
                .interface_prototype_object => s.target,
                .named_properties_object => s.target,
                else => s.target,
            };
        }
        fn define(userdata: *anyopaque, _: runtime.Value, key: runtime.OwnPropertyKey, descriptor: runtime.PropertyDescriptor) runtime.Error!bool {
            const s = state(userdata);
            s.define_calls += 1;
            s.last_descriptor = descriptor;
            s.last_identifier = switch (key) {
                .string => |name| name,
                .symbol => return error.TypeError,
            };
            return true;
        }
    };

    var markers: [4]u8 = .{ 0, 1, 2, 3 };
    var state = State{
        .realm = .{ .handle = @ptrCast(&markers[0]) },
        .target = .{ .handle = @ptrCast(&markers[1]) },
        .getter = .{ .handle = @ptrCast(&markers[2]) },
        .setter = .{ .handle = @ptrCast(&markers[3]) },
    };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isCallable = Host.isCallable,
        .getRealm = Host.realm,
        .getInitialObject = Host.initial,
        .defineOwnProperty = Host.define,
    };

    const constant_value = runtime.Value{ .handle = @ptrCast(&markers[0]) };
    try defineConstants(&adapter, state.target, &.{.{ .identifier = "answer", .value = constant_value }});
    try std.testing.expectEqual(@as(usize, 1), state.define_calls);
    try std.testing.expectEqual(constant_value.handle, state.last_descriptor.value.?.handle);
    try std.testing.expectEqual(false, state.last_descriptor.writable.?);
    try std.testing.expectEqual(true, state.last_descriptor.enumerable.?);
    try std.testing.expectEqual(false, state.last_descriptor.configurable.?);

    const attributes = [_]AttributeDefinition{
        .{ .identifier = "regular" },
        .{ .identifier = "readonly", .readonly = true },
        .{ .identifier = "own", .unforgeable = true },
    };
    try defineRegularAttributes(&adapter, state.target, state.realm, &attributes);
    try std.testing.expectEqual(@as(usize, 3), state.define_calls);
    try std.testing.expectEqual(@as(usize, 3), state.initial_calls);
    try std.testing.expect(state.last_descriptor.setter == null);
    try std.testing.expectEqual(true, state.last_descriptor.configurable.?);

    try defineUnforgeableRegularAttributes(&adapter, state.target, state.realm, &attributes);
    try std.testing.expectEqual(@as(usize, 4), state.define_calls);
    try std.testing.expectEqual(@as(usize, 5), state.initial_calls);
    try std.testing.expect(state.last_descriptor.setter != null);
    try std.testing.expectEqual(false, state.last_descriptor.configurable.?);

    try defineStaticAttributes(&adapter, state.target, state.realm, attributes[0..1]);
    try std.testing.expectEqual(@as(usize, 5), state.define_calls);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12075 #L12181 composes realm-local prototype and named-properties creation" {
    const State = struct {
        realm: runtime.Value,
        prototype: runtime.Value,
        named: runtime.Value,
        last_kind: runtime.InitialObjectKind = .interface_object,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: runtime.Value) runtime.Error!runtime.ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: runtime.Value) runtime.Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: runtime.Value, _: std.mem.Allocator) runtime.Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: runtime.Value, _: runtime.PropertyKey) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: runtime.Value, _: runtime.Value, _: []const runtime.Value) runtime.Error!runtime.Value {
            return error.Unsupported;
        }
        fn realm(userdata: *anyopaque, _: runtime.Value) runtime.Error!runtime.Value {
            return state(userdata).realm;
        }
        fn initial(userdata: *anyopaque, _: runtime.Value, descriptor: runtime.InitialObjectDescriptor) runtime.Error!runtime.Value {
            const s = state(userdata);
            s.last_kind = descriptor.kind;
            return if (descriptor.kind == .interface_prototype_object) s.prototype else s.named;
        }
    };

    var markers: [3]u8 = .{ 0, 1, 2 };
    var state = State{
        .realm = .{ .handle = @ptrCast(&markers[0]) },
        .prototype = .{ .handle = @ptrCast(&markers[1]) },
        .named = .{ .handle = @ptrCast(&markers[2]) },
    };
    const adapter = runtime.Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .getRealm = Host.realm,
        .getInitialObject = Host.initial,
    };
    try std.testing.expectEqual(state.prototype.handle, (try createInterfacePrototype(&adapter, state.realm, &.{}, &.{})).handle);
    try std.testing.expectEqual(runtime.InitialObjectKind.interface_prototype_object, state.last_kind);
    try std.testing.expectEqual(state.named.handle, (try createNamedPropertiesObject(&adapter, state.realm)).handle);
    try std.testing.expectEqual(runtime.InitialObjectKind.named_properties_object, state.last_kind);
}
