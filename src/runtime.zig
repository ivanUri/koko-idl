//! Runtime-neutral adapter contracts used by generated bindings.
//! No JavaScript engine types or ownership rules are embedded here.
const std = @import("std");

pub const Error = error{ TypeError, RangeError, Exception, OutOfMemory, Unsupported, RequiredMemberMissing, ResourceLimit };
pub const ValueKind = enum { undefined, null, boolean, number, bigint, string, object, function, symbol };
pub const Value = struct { handle: *anyopaque };
pub const PropertyKey = []const u8;
pub const Lifetime = enum { borrowed, owned, shared, engine_managed, context_bound };

/// A fixed-capacity rollback scope for host-owned values acquired by a
/// runtime algorithm.  The caller supplies the action storage, so this
/// helper cannot allocate while handling an exception.  Actions are released
/// in reverse acquisition order, are cleared before invoking host code, and
/// therefore remain safe when a release callback re-enters `rollback` or
/// releases another value in the same scope.
pub const CleanupScope = struct {
    pub const Action = struct {
        userdata: *anyopaque,
        release: ?*const fn (userdata: *anyopaque) void,
    };

    actions: []Action,
    count: usize = 0,
    active: bool = true,

    pub fn init(actions: []Action) CleanupScope {
        return .{ .actions = actions };
    }

    /// Register one cleanup action.  Registration itself never allocates.
    /// `TypeError` means the scope has already been committed or rolled back;
    /// `ResourceLimit` means the caller-provided action storage is exhausted.
    pub fn push(self: *CleanupScope, userdata: *anyopaque, release: *const fn (userdata: *anyopaque) void) Error!usize {
        if (!self.active) return error.TypeError;
        if (self.count == self.actions.len) return error.ResourceLimit;
        const index = self.count;
        self.actions[index] = .{ .userdata = userdata, .release = release };
        self.count += 1;
        return index;
    }

    /// Disarm one action without changing the acquisition order.  This is
    /// used when ownership is transferred to a successful result.
    pub fn disarm(self: *CleanupScope, index: usize) void {
        if (index < self.count) self.actions[index].release = null;
    }

    /// Commit ownership transfer.  A committed scope never invokes host
    /// cleanup callbacks, and can be safely committed more than once.
    pub fn commit(self: *CleanupScope) void {
        self.active = false;
        self.count = 0;
    }

    /// Roll back all registered actions in LIFO order.  The scope is marked
    /// inactive and emptied before the first callback, making re-entrant
    /// rollback and repeated cleanup harmless.
    pub fn rollback(self: *CleanupScope) void {
        if (!self.active) return;
        self.active = false;
        var count = self.count;
        self.count = 0;
        while (count != 0) {
            count -= 1;
            if (self.actions[count].release) |release| {
                self.actions[count].release = null;
                release(self.actions[count].userdata);
            }
        }
    }

    pub fn deinit(self: *CleanupScope) void {
        self.rollback();
    }
};
/// A property key keeps symbols opaque while allowing string keys to remain
/// runtime-neutral byte slices. The adapter supplies the host's canonical
/// representation for string property names.
pub const OwnPropertyKey = union(enum) {
    string: PropertyKey,
    symbol: Value,
};

pub const BufferSourceKind = enum { array_buffer, array_buffer_view };

/// A host-provided byte range for Web IDL `ArrayBuffer`/`ArrayBufferView`
/// conversion. `bytes` is the accessible range, not a copy owned by this
/// layer. A host must keep it valid for the declared lifetime and use `release`
/// to unpin or free host storage when the caller is finished.
pub const BufferSource = struct {
    kind: BufferSourceKind,
    bytes: []u8,
    byte_offset: usize = 0,
    byte_length: usize = 0,
    lifetime: Lifetime = .borrowed,
    detached: bool = false,
    shared: bool = false,
    resizable: bool = false,
    release: ?*const fn (userdata: *anyopaque, source: *const BufferSource) void = null,
};

/// The ordered result of an adapter's [[OwnPropertyKeys]] operation. Unless a
/// release hook is supplied, the keys are borrowed and must be consumed before
/// another adapter operation can invalidate them. A release hook is called at
/// most once by `releaseOwnPropertyKeys` and is responsible for host-owned
/// storage or handles.
pub const OwnPropertyKeys = struct {
    keys: []const OwnPropertyKey,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, keys: []const OwnPropertyKey) void = null,
};

/// A property lookup result returned by the generic property capability. The
/// value is opaque and may be borrowed, engine-managed, or backed by a host
/// handle. A host release hook is invoked at most once by
/// `releasePropertyResult`; this layer never retains the value implicitly.
pub const PropertyResult = struct {
    value: Value,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, result: *const PropertyResult) void = null,
};

/// The runtime-neutral portion of an IDL attribute declaration. The host
/// still owns property descriptors, prototype lookup, and value conversion;
/// this descriptor only carries the key and the Web IDL readonly contract.
pub const AttributeDescriptor = struct {
    key: OwnPropertyKey,
    readonly: bool = false,
    /// Optional IDL identifier used for the host security check. Keeping this
    /// separate from `key` avoids coercing an opaque Symbol into an identifier.
    security_identifier: ?PropertyKey = null,
    /// A readonly attribute carrying [LegacyLenientSetter] has a generated
    /// no-op setter instead of throwing in strict mode.
    legacy_lenient_setter: bool = false,
    /// [LegacyLenientThis] ignores access when the receiver does not implement
    /// the declaring interface. The host supplies that interface identity.
    legacy_lenient_this: bool = false,
    interface_identifier: ?PropertyKey = null,
};

/// A runtime-neutral own-property descriptor. Optional fields distinguish an
/// omitted descriptor member from a JavaScript value supplied by the host.
/// Data and accessor members are mutually exclusive; descriptor validation is
/// performed here, while configurability and prototype semantics stay in the
/// adapter.
pub const PropertyDescriptor = struct {
    value: ?Value = null,
    writable: ?bool = null,
    getter: ?Value = null,
    setter: ?Value = null,
    enumerable: ?bool = null,
    configurable: ?bool = null,
};

/// A host-owned result for an own-property descriptor lookup. `found` is
/// separate from `descriptor` so a missing property cannot be confused with a
/// descriptor whose members are all omitted. The cleanup hook is allowed to
/// release temporary host handles referenced by the descriptor.
pub const PropertyDescriptorResult = struct {
    found: bool = false,
    descriptor: ?PropertyDescriptor = null,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, result: *const PropertyDescriptorResult) void = null,
};

/// A host-owned prototype result. A null prototype is represented by null;
/// an opaque Value is otherwise returned unchanged. The host may retain a
/// temporary handle until the caller releases this result.
pub const PrototypeResult = struct {
    prototype: ?Value = null,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, result: *const PrototypeResult) void = null,
};

/// An overload candidate after semantic validation. `matches`, when supplied,
/// is the host/IDL conversion predicate for the argument list. This layer
/// filters by arity and chooses the highest specificity; it never guesses a
/// conversion from ValueKind or invokes a candidate more than once.
pub const OverloadCandidate = struct {
    min_arguments: usize,
    max_arguments: ?usize = null,
    specificity: u16 = 0,
    matches: ?*const fn (userdata: *anyopaque, arguments: []const Value) Error!bool = null,
};

/// A generated operation descriptor keeps property lookup and overload
/// selection together without importing an engine object model. The host
/// still owns the property value, callability rules, conversion predicates,
/// and exception identity.
pub const OperationKind = enum {
    ordinary,
    default,
    to_json,
    stringifier,
};

pub const OperationDescriptor = struct {
    key: OwnPropertyKey,
    candidates: []const OverloadCandidate,
    /// Special operations have the same host call path as ordinary operations,
    /// but generated bindings must not accidentally route an ordinary member
    /// through a synthesized Web IDL default/stringifier contract.
    kind: OperationKind = .ordinary,
    /// When present, the host security check is performed with this IDL
    /// identifier before the operation is looked up and invoked.
    security_identifier: ?PropertyKey = null,
};

/// The executable boundary used by generated interface operations.  When an
/// interface identifier is present, the receiver goes through the Web IDL
/// implementation check before property lookup.  Otherwise the operation is
/// still restricted to an object receiver; generated code must not dispatch a
/// method by accidentally boxing a primitive in the host.
pub const BindingOperationDescriptor = struct {
    interface_identifier: ?PropertyKey = null,
    operation: OperationDescriptor,
    returns_promise: bool = false,
};

/// A generated binding call either returns the opaque host value directly or
/// returns a host-owned Promise resolution.  The runtime-neutral layer never
/// schedules jobs or inspects a promise; callers release the latter with
/// `releaseBindingCallResult` when the generated binding is done with it.
pub const BindingCallResult = union(enum) {
    value: Value,
    promise: PromiseResolution,
};

/// Generated callback descriptors select ordinary callback-function dispatch
/// or callback-interface dispatch.  The latter intentionally defers operation
/// lookup until invocation, preserving replacement/getter/proxy visibility.
pub const BindingCallbackDescriptor = struct {
    callback_interface: ?CallbackInterfaceDescriptor = null,
    returns_promise: bool = false,
};

/// The subset of interface metadata needed by the default `toJSON` algorithm.
/// The compiler supplies the inheritance stack in derived-to-base order; the
/// runtime walks it backwards, matching the specification's stack-pop order.
/// `json_type` is already decided by semantic analysis, so this layer never
/// guesses whether a host value is JSON-serializable.
pub const DefaultToJsonAttribute = struct {
    identifier: PropertyKey,
    json_type: bool = true,
};

pub const DefaultToJsonInterface = struct {
    has_default_to_json: bool,
    attributes: []const DefaultToJsonAttribute = &.{},
};

/// An ordered-map entry produced by `collectDefaultToJsonAttributes`. The
/// property result remains owned by the caller until the entry is released;
/// this preserves host handle lifetimes across the later object-property
/// creation step.
pub const DefaultToJsonEntry = struct {
    identifier: PropertyKey,
    value: PropertyResult,
};

/// The initial objects that a JavaScript Web IDL environment creates per
/// realm. The adapter owns their construction and identity; this enum only
/// gives generated bindings a stable, engine-neutral request vocabulary.
pub const InitialObjectKind = enum {
    interface_object,
    legacy_callback_interface_object,
    legacy_factory_function,
    interface_prototype_object,
    namespace_object,
    iterator_prototype_object,
    default_iterator_object,
    named_properties_object,
    attribute_getter,
    attribute_setter,
    operation,
    stringifier,
    /// The DOMException prototype has host-defined ErrorData/Stack state and
    /// an Error.prototype parent. The adapter creates that object; this module
    /// never manufactures JavaScript intrinsic objects.
    dom_exception_prototype,
};

pub const InitialObjectDescriptor = struct {
    kind: InitialObjectKind,
    identifier: PropertyKey = "",
};

/// A realm-local property installed while defining the global object. The
/// caller supplies references in the binding's required order (derived
/// interfaces after their bases); this layer creates each value in `realm`
/// and leaves the host's DefineMethodProperty descriptor policy intact.
pub const GlobalPropertyReferenceKind = enum {
    interface_object,
    legacy_factory_function,
    legacy_callback_interface_object,
    namespace_object,
};

pub const GlobalPropertyReference = struct {
    identifier: PropertyKey,
    kind: GlobalPropertyReferenceKind,
};

/// A realm-global reference together with the environment in which the
/// generated binding may expose it. Exposure is kept separate from the
/// reference kind so the same interface object can be described for multiple
/// environments without making the host callback infer Web IDL metadata.
pub const ExposedGlobalPropertyReference = struct {
    reference: GlobalPropertyReference,
    exposure: ExposureSet,
};

pub const GlobalProperty = struct {
    identifier: PropertyKey,
    kind: GlobalPropertyReferenceKind,
    value: Value,
};

/// A namespace member is passed to the host's namespace-definition hook after
/// the realm-local namespace object has been obtained. The member value is
/// already the host-created function/accessor/constant/interface object; this
/// layer does not synthesize JavaScript property descriptors.
pub const NamespaceMemberKind = enum { attribute, operation, constant, legacy_interface };
pub const NamespaceMember = struct {
    identifier: PropertyKey,
    kind: NamespaceMemberKind,
    value: Value,
};

pub const NamespaceDefinition = struct {
    identifier: PropertyKey,
    members: []const NamespaceMember = &.{},
};

/// A legacy-namespaced interface is installed on the namespace object rather
/// than on the realm global.  The interface-object kind is kept explicit so a
/// `[LegacyFactoryFunction]` constructor can use the same realm-safe path.
pub const LegacyNamespaceInterface = struct {
    namespace_identifier: PropertyKey,
    interface_identifier: PropertyKey,
    interface_kind: GlobalPropertyReferenceKind = .interface_object,
};

/// Exposure sets use `all` for the Web IDL wildcard and a borrowed slice for
/// an explicit set. `intersectExposureSets` writes only explicit intersections
/// into caller-provided storage, so no hidden allocator or string ownership is
/// introduced into the runtime contract.
pub const ExposureSet = union(enum) {
    all,
    names: []const PropertyKey,
};

/// The host owns the result of internal platform-object allocation. `realm`
/// and `new_target` are retained in the descriptor because prototype and realm
/// selection are observable platform-object semantics.
pub const PlatformObjectDescriptor = struct {
    interface_identifier: PropertyKey,
    realm: Value,
    new_target: ?Value = null,
};

/// The [LegacyOverrideBuiltIns] bit changes named-property visibility; indexed
/// and named support are kept explicit so a generated binding cannot silently
/// route one legacy exotic algorithm through the other.
pub const LegacyPlatformObjectOptions = struct {
    supports_indexed: bool = false,
    supports_named: bool = false,
    override_built_ins: bool = false,
};

/// A realm-qualified exception creation request. For DOMException and derived
/// interfaces the host is responsible for platform-object slots, ErrorData,
/// Stack, name/message state, and any caller-specific initialization.
pub const ExceptionCreation = struct {
    kind: ExceptionKind,
    realm: Value,
    type_identifier: PropertyKey,
    message: Value,
    name: ?PropertyKey = null,
};

/// The two Web IDL-specific internal slots carried by QuotaExceededError.
/// `null` is observable state, not a missing host capability: both slots are
/// initially null and are serialized as null when they remain unset.
pub const QuotaExceededErrorState = struct {
    quota: ?f64 = null,
    requested: ?f64 = null,
};

/// The opaque result of the base DOMException serialization steps. The host
/// owns the payload and may retain it only for the declared lifetime. This
/// layer never assumes that the serialized representation is a JavaScript
/// object or invents a structured-clone format.
pub const SerializedDomException = struct {
    payload: Value,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, serialized: *const SerializedDomException) void = null,
};

/// The serialized shape produced by QuotaExceededError's serialization
/// steps: the base DOMException payload plus the two nullable numeric slots.
/// The payload remains host-owned until `releaseQuotaExceededSerialization`
/// is called.
pub const QuotaExceededErrorSerialization = struct {
    dom_exception: SerializedDomException,
    quota: ?f64 = null,
    requested: ?f64 = null,
};

/// The three function-object categories accepted by Web IDL's security-check
/// hook. The actual policy is defined by the embedding specification (for
/// example HTML), not by this runtime-neutral package.
pub const SecurityOperation = enum { method, getter, setter };

/// A simple exception uses the host's current realm and constructor. A DOM
/// exception additionally receives its name; both remain opaque host values.
pub const ExceptionKind = enum { simple, dom_exception };

/// A callback interface is an object-valued callback boundary. Conversion
/// accepts every object; the declared operation is resolved only when a
/// non-callable callback-interface object is invoked. Function objects bypass
/// that lookup and are called directly.
pub const CallbackInterfaceDescriptor = struct {
    operation: OwnPropertyKey,
};

/// A legacy platform object keeps indexed and named property algorithms
/// separate from ordinary [[Get]]/[[Set]]. This matters for named property
/// visibility, indexed bounds, and legacy override behavior; a host can expose
/// only the algorithms it actually implements.
pub const LegacyPlatformProperty = enum { indexed, named };

/// The two keyed collection declarations defined by Web IDL. The host owns
/// the actual map/set and therefore remains responsible for Web IDL key/value
/// conversion and ECMAScript equality semantics.
pub const KeyedCollectionKind = enum { maplike, setlike };
pub const KeyedCollectionIteration = enum { keys, values, entries };

/// A host-owned lookup result. `found` is separate from `value` so a map entry
/// whose value is the host's `undefined` value is not confused with a missing
/// key. The optional cleanup hook keeps host handles or temporary conversions
/// alive until the caller releases the result.
pub const KeyedCollectionLookup = struct {
    found: bool = false,
    value: ?Value = null,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, lookup: *const KeyedCollectionLookup) void = null,
};

/// An ordered map/set iterator result. The host supplies the order and keeps
/// it valid for the declared lifetime; this layer never builds a JavaScript
/// iterator or copies entries. For setlike collections, `key` and `value` are
/// the same collection value for `entries` results, as required by Web IDL.
pub const KeyedCollectionEntry = struct { key: Value, value: Value };
pub const KeyedCollectionItems = struct {
    kind: KeyedCollectionKind,
    iteration: KeyedCollectionIteration,
    entries: []const KeyedCollectionEntry,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, entries: []const KeyedCollectionEntry) void = null,
};

/// Methods synthesized for Web IDL maplike/setlike declarations. The adapter
/// owns the backing store and method body; this enum only gives generated
/// bindings one stable dispatch surface.
pub const KeyedCollectionMethod = enum {
    size,
    get,
    has,
    set,
    add,
    delete,
    clear,
    keys,
    values,
    entries,
    iterator,
    for_each,
};

pub const KeyedCollectionMethodArguments = struct {
    key: ?Value = null,
    value: ?Value = null,
    callback: ?Value = null,
    this_value: ?Value = null,
};

/// Dispatch results are deliberately typed so a host cannot accidentally
/// return a map entry where a boolean or iterator result is required.
pub const KeyedCollectionMethodResult = union(enum) {
    size: usize,
    lookup: KeyedCollectionLookup,
    boolean: bool,
    receiver: Value,
    items: KeyedCollectionItems,
    undefined,
};

/// The observable-array proxy traps used by Web IDL's observable-array
/// bindings. No trap is implemented by this module: the host supplies the
/// actual JavaScript operation and therefore controls proxy, ordering,
/// descriptor, and exception behavior.
pub const ObservableArrayTrap = enum {
    get,
    set,
    delete_property,
    define_property,
    get_own_property_descriptor,
    has,
    own_keys,
    prevent_extensions,
};

pub const ObservableArrayTrapArguments = struct {
    key: ?OwnPropertyKey = null,
    value: ?Value = null,
    descriptor: ?PropertyDescriptor = null,
};

pub const ObservableArrayTrapResult = union(enum) {
    property: PropertyResult,
    boolean: bool,
    descriptor: PropertyDescriptorResult,
    keys: OwnPropertyKeys,
};

/// A unified legacy platform-property operation. The typed legacy callbacks
/// remain the compatibility path; this surface lets generated bindings use a
/// single operation table while preserving indexed versus named keys.
pub const LegacyPropertyOperation = enum { get, has, set, delete };
pub const LegacyPropertyKey = union(enum) {
    indexed: u32,
    named: PropertyKey,
};
pub const LegacyPropertyArguments = struct {
    value: ?Value = null,
};
pub const LegacyPropertyResult = union(enum) {
    property: PropertyResult,
    boolean: bool,
    undefined,
};

/// Named-property internal methods are kept separate from ordinary property
/// operations. In particular, legacy named getters may expose a property that
/// is not an ordinary own property, while delete and prevent-extensions still
/// have to observe the legacy platform object's invariants.
pub const NamedPropertyOperation = enum { get_own, define_own, delete, prevent_extensions };
pub const NamedPropertyArguments = struct {
    name: PropertyKey,
    descriptor: ?PropertyDescriptor = null,
};
pub const NamedPropertyResult = union(enum) {
    descriptor: PropertyDescriptorResult,
    boolean: bool,
};

pub const IteratorStep = struct { value: Value, done: bool };
pub const IteratorCloseResult = enum { closed, no_return };
pub const IteratorCompletion = enum { normal, abrupt };
pub const ExceptionObservation = struct { code: Error, value: ?Value };

/// The result of requesting an async iterator's `return` operation. Async
/// iterator close is itself promise-producing, so the host returns the
/// promise resolution capability instead of this layer pretending to await
/// it. `no_return` means the host observed no callable return operation; a
/// host may still provide a resolution when its close protocol has an
/// explicit asynchronous completion to expose.
pub const AsyncIteratorCloseResult = struct {
    status: IteratorCloseResult,
    resolution: ?PromiseResolution = null,
};

/// The result of starting an asynchronous IteratorClose observation. The
/// close promise is observed through the same one-shot PromiseObserver used by
/// ordinary Web IDL Promise operations; this layer never waits synchronously
/// or invents a microtask queue. `registration == null` is the successful
/// no-return case.
pub const AsyncIteratorCloseObservation = struct {
    status: IteratorCloseResult,
    registration: ?PromiseObservationRegistration = null,
};

/// The internal values of a Web IDL default asynchronous iterator. Promise
/// scheduling and iterator-result construction remain host-owned, while these
/// transitions make the state machine explicit and testable without an engine.
pub const AsyncIteratorKind = enum { key, value, key_value };
pub const DefaultAsyncIteratorState = struct {
    target: Value,
    kind: AsyncIteratorKind,
    ongoing_promise: ?Value = null,
    is_finished: bool = false,
};

/// The host-created JavaScript object paired with the runtime-neutral state
/// for a default asynchronous iterator. The object remains opaque: the host
/// must install the `next` method and internal slots, while this package owns
/// only the ordering and lifetime contract around its creation.
pub const DefaultAsyncIterator = struct {
    object: Value,
    state: DefaultAsyncIteratorState,
};

/// The engine-neutral preflight inputs for a generated asynchronous iterable
/// method. The host still creates the JavaScript iterator object and performs
/// argument conversion/initialization, but the binding must first execute the
/// shared ToObject, platform-security, and interface-membership boundary.
pub const AsyncIteratorMethodDescriptor = struct {
    interface_identifier: PropertyKey,
    method_identifier: PropertyKey,
    kind: AsyncIteratorKind,
};

pub const AsyncIteratorStepDisposition = enum { finished, started, queued };

pub const PromiseState = enum { fulfilled, rejected };

/// A host-owned result delivered by the Promise reaction capability. The
/// `value` is the exact fulfillment value or rejection reason; this layer does
/// not translate, copy, or replace it. When `release` is present, the host
/// keeps the value valid until the observer callback returns and the observer
/// releases it exactly once.
pub const PromiseSettlement = struct {
    state: PromiseState,
    value: Value,
    lifetime: Lifetime = .borrowed,
    release: ?*const fn (userdata: *anyopaque, settlement: *const PromiseSettlement) void = null,
};

/// The result of wrapping an arbitrary JavaScript value in an IDL Promise.
/// The host implements Web IDL's NewPromiseCapability(%Promise%) followed by
/// Call(resolve, undefined, « value »), including thenable adoption. No
/// scheduling is performed by this package.
pub const PromiseResolution = struct {
    promise: Value,
    lifetime: Lifetime = .engine_managed,
    release: ?*const fn (userdata: *anyopaque, resolution: *const PromiseResolution) void = null,
};

/// A host-created Promise capability. The runtime-neutral layer exposes only
/// the two settlement operations needed by Web IDL prose algorithms; promise
/// jobs, thenable adoption, and task scheduling remain host-owned.
pub const PromiseCapability = struct {
    adapter: *const Adapter,
    resolution: PromiseResolution,
    settled: bool = false,
    settling: bool = false,

    pub fn promise(self: *const PromiseCapability) Value {
        return self.resolution.promise;
    }

    pub fn resolve(self: *PromiseCapability, value: Value) Error!void {
        return self.settle(.fulfilled, value);
    }

    pub fn reject(self: *PromiseCapability, reason: Value) Error!void {
        return self.settle(.rejected, reason);
    }

    fn settle(self: *PromiseCapability, state: PromiseState, value: Value) Error!void {
        // PromiseResolve/Reject functions are one-shot even when the host
        // re-enters synchronously while applying its settlement operation
        // (for example while adopting a thenable).  Mark the operation as
        // in-flight before crossing the host boundary so a reentrant call
        // cannot recursively settle the same capability.  If the host
        // reports a pre-settlement failure, the guard is cleared and the
        // caller may retry; a successful host call permanently settles it.
        if (self.settled or self.settling) return error.TypeError;
        self.settling = true;
        defer self.settling = false;
        try settlePromise(self.adapter, self.resolution.promise, state, value);
        self.settled = true;
    }

    pub fn deinit(self: *PromiseCapability) void {
        releasePromiseResolution(self.adapter, &self.resolution);
        self.settled = true;
    }
};

/// Host storage for a registered one-shot Promise reaction. The host may call
/// `deliver` synchronously or later, but must retain this object until the
/// returned registration is released or delivery has completed. The caller
/// must keep it alive for that entire period.
pub const PromiseObserver = struct {
    adapter: *const Adapter,
    userdata: *anyopaque,
    onSettlement: *const fn (userdata: *anyopaque, settlement: PromiseSettlement) Error!void,
    active: bool = true,
    registered: bool = false,
    delivered: bool = false,

    /// Cancel a pending reaction. Cancellation is idempotent and turns every
    /// later host delivery into a cleaned-up TypeError rather than allowing a
    /// late callback to mutate generated-binding state.
    pub fn cancel(self: *PromiseObserver) void {
        self.active = false;
    }

    /// Deliver exactly one Promise settlement. A duplicate or late delivery is
    /// rejected without invoking user code. Settlement cleanup still happens
    /// for rejected duplicate/late deliveries, so host-owned values cannot be
    /// leaked through a bad callback sequence.
    pub fn deliver(self: *PromiseObserver, settlement: PromiseSettlement) Error!void {
        var owned = settlement;
        defer releasePromiseSettlement(self.adapter, &owned);

        if (!self.active or self.delivered) return error.TypeError;
        self.delivered = true;
        self.active = false;
        return self.onSettlement(self.userdata, owned);
    }
};

/// A host registration that keeps the observer reaction alive. The host owns
/// the token's meaning; this layer only supplies one-shot release and lifetime
/// bookkeeping. Releasing also closes the observer before dropping the host
/// registration, preventing a late host callback from reaching user code.
pub const PromiseObservationRegistration = struct {
    observer: ?*PromiseObserver = null,
    token: ?Value = null,
    lifetime: Lifetime = .context_bound,
    release: ?*const fn (userdata: *anyopaque, token: ?Value) void = null,
};

pub const Adapter = struct {
    userdata: *anyopaque,
    typeOf: *const fn (userdata: *anyopaque, value: Value) Error!ValueKind,
    toNumber: *const fn (userdata: *anyopaque, value: Value) Error!f64,
    toStringUtf16: *const fn (userdata: *anyopaque, value: Value, allocator: std.mem.Allocator) Error![]u16,
    /// Legacy string-only property access retained for existing hosts.
    get: *const fn (userdata: *anyopaque, object: Value, key: PropertyKey) Error!Value,
    /// Generic property access accepts both string and opaque Symbol keys and
    /// may return a host-owned value that requires one-shot cleanup.
    getProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!PropertyResult = null,
    /// Generic [[Set]]. There is deliberately no fallback through `get`:
    /// setters, PutForwards, Replaceable, and proxy traps are host semantics.
    setProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey, value: Value) Error!void = null,
    /// Generic [[Delete]]. Legacy platform objects have dedicated hooks below
    /// so deletion is not accidentally routed through ordinary properties.
    deleteProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!bool = null,
    /// The host performs the actual [[HasProperty]] operation, including the
    /// prototype chain and Symbol identity. No get/undefined emulation occurs.
    hasProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!bool = null,
    /// Own-property operations intentionally do not fall back to ordinary
    /// [[Get]]/[[HasProperty]]. This keeps prototype visibility and descriptor
    /// presence observable to generated bindings.
    getOwnProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!PropertyResult = null,
    hasOwnProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!bool = null,
    getOwnPropertyDescriptor: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult = null,
    defineOwnProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool = null,
    /// Prototype and extensibility operations are host capabilities. No
    /// synthetic prototype chain or descriptor table is maintained here.
    getPrototypeOf: ?*const fn (userdata: *anyopaque, object: Value) Error!PrototypeResult = null,
    setPrototypeOf: ?*const fn (userdata: *anyopaque, object: Value, prototype: ?Value) Error!bool = null,
    isExtensible: ?*const fn (userdata: *anyopaque, object: Value) Error!bool = null,
    preventExtensions: ?*const fn (userdata: *anyopaque, object: Value) Error!bool = null,
    call: *const fn (userdata: *anyopaque, function: Value, this_value: Value, arguments: []const Value) Error!Value,
    /// Optional host classification for callable values. Missing capability is
    /// explicit Unsupported; callers must not infer callability from a failed
    /// invocation.
    isCallable: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    /// Optional host classification for constructor values. When absent, the
    /// runtime still enforces the object boundary and lets [[Construct]] be
    /// the host's source of truth for callable/constructor policy.
    isConstructor: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    /// Return the host's canonical undefined value for callback invocation.
    /// The runtime never fabricates a null or object sentinel when a callback
    /// interface function must receive `undefined` as its this value.
    undefinedValue: ?*const fn (userdata: *anyopaque) Error!Value = null,
    /// Construct a value through the host's [[Construct]] operation. The host
    /// preserves constructor errors and the returned opaque value's lifetime.
    construct: ?*const fn (userdata: *anyopaque, constructor: Value, arguments: []const Value) Error!Value = null,
    /// Construct with an explicit newTarget/environment boundary. This is
    /// separate from `construct` because dropping newTarget would change
    /// prototype selection and cross-realm constructor observability.
    constructWithNewTarget: ?*const fn (userdata: *anyopaque, constructor: Value, new_target: Value, arguments: []const Value) Error!Value = null,
    /// Return the host's global object for this binding environment.
    getGlobalObject: ?*const fn (userdata: *anyopaque) Error!Value = null,
    /// Return the host realm/environment associated with an object.
    getRealm: ?*const fn (userdata: *anyopaque, value: Value) Error!Value = null,
    /// Box a value through the host's ToObject boundary. A missing capability
    /// is explicit Unsupported for primitive implementation-check inputs; no
    /// synthetic object is created here.
    toObject: ?*const fn (userdata: *anyopaque, value: Value) Error!Value = null,
    /// Return one of the realm-local initial objects defined by the JavaScript
    /// binding. The host performs the actual object construction and keeps
    /// prototypes in the requested realm.
    getInitialObject: ?*const fn (userdata: *anyopaque, realm: Value, descriptor: InitialObjectDescriptor) Error!Value = null,
    /// Perform the embedding specification's security check for an IDL
    /// operation or attribute accessor. Web IDL supplies the object,
    /// identifier, and function-object category; the host supplies policy.
    securityCheck: ?*const fn (userdata: *anyopaque, object: Value, identifier: PropertyKey, operation: SecurityOperation) Error!void = null,
    toBoolean: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    getIterator: ?*const fn (userdata: *anyopaque, value: Value) Error!Value = null,
    iteratorNext: ?*const fn (userdata: *anyopaque, iterator: Value) Error!IteratorStep = null,
    /// Decode the object returned by a JavaScript iterator `next` call. The
    /// host owns the result object's shape and lifetime; this callback is the
    /// explicit boundary where it becomes an engine-neutral IteratorStep.
    decodeIteratorStep: ?*const fn (userdata: *anyopaque, result: Value) Error!IteratorStep = null,
    iteratorClose: ?*const fn (userdata: *anyopaque, iterator: Value) Error!void = null,
    /// Preferred close hook. `no_return` models an iterator whose return
    /// method is absent; that is a successful IteratorClose, not an adapter
    /// failure. The legacy `iteratorClose` hook remains supported for hosts
    /// that already provide a close operation without this distinction.
    iteratorCloseResult: ?*const fn (userdata: *anyopaque, iterator: Value, completion: IteratorCompletion) Error!IteratorCloseResult = null,
    /// Async iterator operations are host capabilities. `asyncIteratorNext`
    /// and `asyncIteratorClose` return host-owned Promise resolutions; this
    /// layer does not schedule, adopt, or synchronously inspect them.
    /// `createDefaultAsyncIterator` is called only after the shared generated
    /// method preflight has succeeded. The host creates the object in the
    /// target's realm, installs its `next` method and stores the supplied
    /// target/kind as the Web IDL internal state.
    createDefaultAsyncIterator: ?*const fn (userdata: *anyopaque, target: Value, kind: AsyncIteratorKind) Error!Value = null,
    getAsyncIterator: ?*const fn (userdata: *anyopaque, value: Value) Error!Value = null,
    asyncIteratorNext: ?*const fn (userdata: *anyopaque, iterator: Value) Error!PromiseResolution = null,
    asyncIteratorClose: ?*const fn (userdata: *anyopaque, iterator: Value, completion: IteratorCompletion) Error!AsyncIteratorCloseResult = null,
    exceptionValue: ?*const fn (userdata: *anyopaque) ?Value = null,
    /// Raise a host-created exception object without replacing it with a
    /// runtime-neutral error sentinel. The host preserves the object's realm,
    /// identity, and engine-specific throw state.
    throwException: ?*const fn (userdata: *anyopaque, exception: Value) Error!void = null,
    /// The callback must preserve the host's [[OwnPropertyKeys]] order and
    /// return both String and Symbol keys without deduplicating or reordering
    /// them in this layer. Missing host capability is explicit Unsupported.
    ownPropertyKeys: ?*const fn (userdata: *anyopaque, object: Value) Error!OwnPropertyKeys = null,
    /// Keyed collection operations implement the host's Web IDL maplike or
    /// setlike backing store. Ordered iteration is returned as host-owned
    /// entries; this layer does not emulate Map/Set or create microtasks.
    /// Missing operations are explicit Unsupported.
    keyedCollectionSize: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value) Error!usize = null,
    keyedCollectionGet: ?*const fn (userdata: *anyopaque, object: Value, key: Value) Error!KeyedCollectionLookup = null,
    keyedCollectionHas: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool = null,
    keyedCollectionSet: ?*const fn (userdata: *anyopaque, object: Value, key: Value, value: Value) Error!void = null,
    keyedCollectionAdd: ?*const fn (userdata: *anyopaque, object: Value, value: Value) Error!void = null,
    keyedCollectionDelete: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool = null,
    keyedCollectionClear: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value) Error!void = null,
    keyedCollectionItems: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems = null,
    /// Compare opaque JavaScript values using the host's SameValueZero
    /// semantics. This is required when a setlike iterator represents the
    /// same primitive with distinct host handles; the identity fallback is
    /// retained for legacy hosts that only expose canonical handles.
    keyedCollectionSameValueZero: ?*const fn (userdata: *anyopaque, left: Value, right: Value) Error!bool = null,
    /// Optional unified collection method dispatch. Typed callbacks above
    /// remain available for hosts that prefer them; this callback is useful
    /// for generated method tables and must return the method's declared
    /// result shape.
    keyedCollectionDispatch: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, method: KeyedCollectionMethod, arguments: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult = null,
    /// Typed hosts may expose forEach without implementing the unified method
    /// table. The host owns callback invocation, mutation visibility, and
    /// exception propagation; this layer only validates the callback first.
    keyedCollectionForEach: ?*const fn (userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, callback: Value, this_value: ?Value) Error!void = null,
    /// Host-owned observable-array proxy trap dispatch. The callback must
    /// return the shape declared by the selected trap and any returned host
    /// storage is released through the normal result helpers.
    observableArrayDispatch: ?*const fn (userdata: *anyopaque, object: Value, trap: ObservableArrayTrap, arguments: ObservableArrayTrapArguments) Error!ObservableArrayTrapResult = null,
    /// Return a byte range for an ArrayBuffer or ArrayBufferView. The callback
    /// must preserve detached/shared state and the lifetime needed to keep the
    /// range valid. Missing host capability is explicit Unsupported.
    bufferSource: ?*const fn (userdata: *anyopaque, value: Value) Error!BufferSource = null,
    /// Wrap an arbitrary value in the host's native Web IDL Promise. This is
    /// the bounded capability for PromiseResolve/thenable adoption; a missing
    /// host capability is explicit Unsupported.
    promiseResolve: ?*const fn (userdata: *anyopaque, value: Value) Error!PromiseResolution = null,
    /// Create an initially unsettled Promise in the supplied realm. The host
    /// owns the intrinsic constructor and any allocation; this package does
    /// not manufacture a promise or schedule a task.
    promiseCreate: ?*const fn (userdata: *anyopaque, realm: Value) Error!PromiseResolution = null,
    /// Settle a host-created Promise capability. The host applies the normal
    /// PromiseResolve/Reject functions and queues reactions according to its
    /// own event-loop contract.
    promiseSettle: ?*const fn (userdata: *anyopaque, promise: Value, state: PromiseState, value: Value) Error!void = null,
    /// Register one fulfillment/rejection reaction on a host Promise. The
    /// host owns reaction scheduling and must call `PromiseObserver.deliver`
    /// once; this package never pretends to provide a microtask queue.
    promiseObserve: ?*const fn (userdata: *anyopaque, promise: Value, observer: *PromiseObserver) Error!PromiseObservationRegistration = null,
    /// Legacy platform-object indexed/named property algorithms. These hooks
    /// are intentionally independent from generic property access and may
    /// return host-owned results requiring the normal cleanup helper.
    legacyIndexedGet: ?*const fn (userdata: *anyopaque, object: Value, index: u32) Error!PropertyResult = null,
    legacyNamedGet: ?*const fn (userdata: *anyopaque, object: Value, name: PropertyKey) Error!PropertyResult = null,
    legacyIndexedHas: ?*const fn (userdata: *anyopaque, object: Value, index: u32) Error!bool = null,
    legacyNamedHas: ?*const fn (userdata: *anyopaque, object: Value, name: PropertyKey) Error!bool = null,
    legacyIndexedSet: ?*const fn (userdata: *anyopaque, object: Value, index: u32, value: Value) Error!void = null,
    legacyNamedSet: ?*const fn (userdata: *anyopaque, object: Value, name: PropertyKey, value: Value) Error!void = null,
    legacyIndexedDelete: ?*const fn (userdata: *anyopaque, object: Value, index: u32) Error!bool = null,
    legacyNamedDelete: ?*const fn (userdata: *anyopaque, object: Value, name: PropertyKey) Error!bool = null,
    /// Remaining legacy platform-object internal methods stay separate from
    /// ordinary object operations. A host may implement the legacy algorithm
    /// while deliberately leaving the generic capability unavailable.
    legacyGetOwnProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult = null,
    legacyDefineOwnProperty: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool = null,
    /// Legacy named-property objects keep prototype and extensibility
    /// internal methods separate from ordinary object operations. A host may
    /// therefore implement the legacy [[SetPrototypeOf]] invariant without
    /// accidentally routing it through a normal proxy/object capability.
    legacyGetPrototypeOf: ?*const fn (userdata: *anyopaque, object: Value) Error!PrototypeResult = null,
    legacySetPrototypeOf: ?*const fn (userdata: *anyopaque, object: Value, prototype: ?Value) Error!bool = null,
    legacyIsExtensible: ?*const fn (userdata: *anyopaque, object: Value) Error!bool = null,
    legacyPreventExtensions: ?*const fn (userdata: *anyopaque, object: Value) Error!bool = null,
    legacyOwnPropertyKeys: ?*const fn (userdata: *anyopaque, object: Value) Error!OwnPropertyKeys = null,
    /// Optional unified indexed/named legacy-property table. If absent, the
    /// typed callbacks above are used by `legacyPropertyDispatch`.
    legacyPropertyDispatch: ?*const fn (userdata: *anyopaque, object: Value, key: LegacyPropertyKey, operation: LegacyPropertyOperation, arguments: LegacyPropertyArguments) Error!LegacyPropertyResult = null,
    /// Platform-object identity and interface membership are host state. They
    /// correspond to [[PrimaryInterface]] and the inclusive inherited
    /// interface set, without exposing an engine object model here.
    isPlatformObject: ?*const fn (userdata: *anyopaque, value: Value) Error!bool = null,
    implementsInterface: ?*const fn (userdata: *anyopaque, object: Value, interface_identifier: PropertyKey) Error!bool = null,
    /// Host implementation of internally creating a new platform object. The
    /// host selects the interface prototype and records realm/interface slots.
    createPlatformObject: ?*const fn (userdata: *anyopaque, descriptor: PlatformObjectDescriptor) Error!Value = null,
    /// Define one namespace member using the host's DefineMethodProperty or
    /// accessor/constant rules. LegacyNamespace interface aliases are explicit
    /// member kinds rather than string-property guesses.
    defineNamespaceMember: ?*const fn (userdata: *anyopaque, namespace_object: Value, member: NamespaceMember) Error!void = null,
    /// Define one realm-local global property reference. The host applies the
    /// JavaScript binding's DefineMethodProperty attributes; this package only
    /// supplies the value created by `getInitialObject` in the requested realm.
    defineGlobalProperty: ?*const fn (userdata: *anyopaque, global_object: Value, property: GlobalProperty) Error!void = null,
    /// Resolve an exception constructor/creation policy in a particular realm.
    /// The host remains responsible for current-realm intrinsics and native
    /// Error/DOMException representation.
    createExceptionObject: ?*const fn (userdata: *anyopaque, creation: ExceptionCreation) Error!Value = null,
    /// Run the host's DOMException serialization/deserialization steps. These
    /// hooks are intentionally separate from JavaScript property access: a
    /// structured-clone payload is host-defined and must not be synthesized
    /// by the runtime-neutral layer.
    serializeDomException: ?*const fn (userdata: *anyopaque, value: Value) Error!SerializedDomException = null,
    deserializeDomException: ?*const fn (userdata: *anyopaque, payload: Value, value: Value) Error!void = null,
    /// Read and write the two QuotaExceededError internal slots. Hosts that
    /// expose these capabilities must preserve null versus numeric state and
    /// the exact exception object identity.
    getQuotaExceededErrorState: ?*const fn (userdata: *anyopaque, value: Value) Error!QuotaExceededErrorState = null,
    setQuotaExceededErrorState: ?*const fn (userdata: *anyopaque, value: Value, state: QuotaExceededErrorState) Error!void = null,
    /// Legacy named-property visibility and the ignoreNamedProps branch of
    /// LegacyPlatformObjectGetOwnProperty are distinct host algorithms.
    legacyNamedPropertyVisibility: ?*const fn (userdata: *anyopaque, object: Value, name: PropertyKey, options: LegacyPlatformObjectOptions) Error!bool = null,
    legacyGetOwnPropertyWithVisibility: ?*const fn (userdata: *anyopaque, object: Value, key: OwnPropertyKey, ignore_named_properties: bool) Error!PropertyDescriptorResult = null,
    /// The Receiver argument is observable for legacy [[Set]]. Hosts that do
    /// not implement it must not receive a fabricated receiver or a guessed
    /// success result.
    legacySetWithReceiver: ?*const fn (userdata: *anyopaque, object: Value, receiver: Value, key: LegacyPropertyKey, value: Value) Error!bool = null,
};

/// A borrowed value remains valid only until the adapter operation returns.
/// Code that retains a value must use an engine-specific handle implementation.
pub const BorrowedValue = struct {
    value: Value,
    adapter: *const Adapter,
    lifetime: Lifetime = .borrowed,
};

/// Generated code can depend on this small contract without importing V8,
/// koko-core, Node.js, or a browser object model.
pub fn isObject(adapter: *const Adapter, value: Value) Error!bool {
    return switch (try adapter.typeOf(adapter.userdata, value)) {
        .object, .function => true,
        else => false,
    };
}

/// Require an object-shaped value at an internal-method boundary. JavaScript
/// internal methods are never invoked on primitives; keeping this check in one
/// helper prevents individual legacy/proxy wrappers from accidentally passing
/// malformed handles to a host callback.
fn requireInternalObject(adapter: *const Adapter, value: Value) Error!void {
    if (!(try isObject(adapter, value))) return error.TypeError;
}

/// The ToObject boundary used by the WHATWG implementation-check algorithm.
/// Boxing is an adapter responsibility; this package only accepts an already
/// object-shaped value when the capability is absent.
pub fn toObject(adapter: *const Adapter, value: Value) Error!Value {
    if (adapter.toObject) |box| {
        const object = try box(adapter.userdata, value);
        if (!(try isObject(adapter, object))) return error.TypeError;
        return object;
    }
    if (!(try isObject(adapter, value))) return error.TypeError;
    return value;
}

/// A value is a platform object only when the host can observe its platform
/// identity. This is the direct contract for WHATWG Web IDL #js-platform-objects
/// and does not infer platform status from ValueKind.
pub fn isPlatformObject(adapter: *const Adapter, value: Value) Error!bool {
    if (!(try isObject(adapter, value))) return false;
    const check = adapter.isPlatformObject orelse return error.Unsupported;
    return check(adapter.userdata, value);
}

/// Test inclusive interface membership through the host's primary/inherited
/// interface table. The interface identifier is intentionally a string rather
/// than a compiler-side AST pointer.
pub fn implementsInterface(adapter: *const Adapter, object: Value, interface_identifier: PropertyKey) Error!bool {
    if (!(try isPlatformObject(adapter, object))) return false;
    const implements = adapter.implementsInterface orelse return error.Unsupported;
    return implements(adapter.userdata, object, interface_identifier);
}

/// WHATWG Web IDL #L11904 implementation check: ToObject, security check only
/// for platform objects, then interface membership. Exceptions are propagated
/// as adapter errors and no duck-typing fallback is attempted.
pub fn implementationCheck(
    adapter: *const Adapter,
    js_value: Value,
    interface_identifier: PropertyKey,
    name: PropertyKey,
    operation: SecurityOperation,
) Error!Value {
    const object = try toObject(adapter, js_value);
    // Keep the platform-object observation from the first step. Calling the
    // public membership helper here would ask the host the same question a
    // second time and could make a stateful/proxy-backed adapter observe the
    // binding twice.
    if (!(try isPlatformObject(adapter, object))) return error.TypeError;
    try performSecurityCheck(adapter, object, name, operation);
    const implements = adapter.implementsInterface orelse return error.Unsupported;
    if (!(try implements(adapter.userdata, object, interface_identifier))) return error.TypeError;
    return object;
}

/// Allocate a platform object through the host's internal-creation boundary.
/// The associated realm and interface membership are checked after allocation,
/// which prevents a host from accidentally returning an object from another
/// realm or an object implementing a different primary interface.
pub fn internallyCreatePlatformObject(adapter: *const Adapter, descriptor: PlatformObjectDescriptor) Error!Value {
    if (!(try isObject(adapter, descriptor.realm))) return error.TypeError;
    if (descriptor.new_target) |new_target| {
        if (!(try isObject(adapter, new_target))) return error.TypeError;
        // Web IDL's internal creation algorithm asserts IsCallable(NewTarget)
        // before reading its prototype.  Keep the check optional only for
        // legacy adapters that intentionally delegate the complete operation
        // to createPlatformObject; when supplied, a false host answer is a
        // malformed constructor boundary, never a fallback to the interface
        // prototype.
        if (adapter.isCallable) |is_callable| {
            if (!(try is_callable(adapter.userdata, new_target))) return error.TypeError;
        }
    }
    const create = adapter.createPlatformObject orelse return error.Unsupported;
    const object = try create(adapter.userdata, descriptor);
    if (!(try isObject(adapter, object))) return error.TypeError;
    const associated_realm = try realmOf(adapter, object);
    if (!sameValue(associated_realm, descriptor.realm)) return error.TypeError;
    if (!(try implementsInterface(adapter, object, descriptor.interface_identifier))) return error.TypeError;
    return object;
}

/// WHATWG Web IDL #L802 qualified name. The returned bytes are allocator-owned
/// and use the namespace prefix only when LegacyNamespace is present.
pub fn qualifiedInterfaceName(
    allocator: std.mem.Allocator,
    identifier: PropertyKey,
    legacy_namespace: ?PropertyKey,
) Error![]u8 {
    if (identifier.len == 0) return error.TypeError;
    if (legacy_namespace) |namespace| {
        if (namespace.len == 0) return error.TypeError;
        const result = try allocator.alloc(u8, namespace.len + 1 + identifier.len);
        @memcpy(result[0..namespace.len], namespace);
        result[namespace.len] = '.';
        @memcpy(result[namespace.len + 1 ..], identifier);
        return result;
    }
    return allocator.dupe(u8, identifier);
}

pub fn exposureSetContains(set: ExposureSet, identifier: PropertyKey) bool {
    return switch (set) {
        .all => true,
        .names => |names| for (names) |name| {
            if (std.mem.eql(u8, name, identifier)) break true;
        } else false,
    };
}

/// WHATWG Web IDL #L9989 exposure set intersection. Explicit intersections use
/// caller storage; wildcard results remain borrowed views of their input set.
pub fn intersectExposureSets(
    construct_set: ExposureSet,
    host: ?ExposureSet,
    output: []PropertyKey,
) Error!ExposureSet {
    const other = host orelse return construct_set;
    return switch (construct_set) {
        .all => other,
        .names => |left| switch (other) {
            .all => .{ .names = left },
            .names => |right| blk: {
                if (left.len > output.len) return error.OutOfMemory;
                var count: usize = 0;
                for (left) |name| {
                    if (exposureSetContains(.{ .names = right }, name)) {
                        output[count] = name;
                        count += 1;
                    }
                }
                break :blk .{ .names = output[0..count] };
            },
        },
    };
}

pub fn toNumber(adapter: *const Adapter, value: Value) Error!f64 {
    return adapter.toNumber(adapter.userdata, value);
}

pub fn toStringUtf16(adapter: *const Adapter, value: Value, allocator: std.mem.Allocator) Error![]u16 {
    return adapter.toStringUtf16(adapter.userdata, value, allocator);
}

/// Convert a JavaScript value at a typed Web IDL string boundary. DOMString
/// keeps the host's UTF-16 code units; USVString applies the Web IDL scalar
/// value conversion in-place, replacing every unpaired surrogate with U+FFFD.
/// The returned slice retains the allocator ownership supplied by the host's
/// `toStringUtf16` callback.
pub fn convertString(
    adapter: *const Adapter,
    value: Value,
    allocator: std.mem.Allocator,
    kind: enum { dom_string, usv_string },
    legacy_null_to_empty: bool,
) Error![]u16 {
    if (legacy_null_to_empty and (try adapter.typeOf(adapter.userdata, value)) == .null) {
        return allocator.alloc(u16, 0);
    }

    const units = try toStringUtf16(adapter, value, allocator);
    if (kind == .dom_string) return units;

    const replacement: u16 = 0xFFFD;
    var read: usize = 0;
    var write: usize = 0;
    while (read < units.len) {
        const unit = units[read];
        if (unit >= 0xD800 and unit <= 0xDBFF) {
            if (read + 1 < units.len and units[read + 1] >= 0xDC00 and units[read + 1] <= 0xDFFF) {
                units[write] = unit;
                units[write + 1] = units[read + 1];
                write += 2;
                read += 2;
                continue;
            }
            units[write] = replacement;
        } else if (unit >= 0xDC00 and unit <= 0xDFFF) {
            units[write] = replacement;
        } else {
            units[write] = unit;
        }
        write += 1;
        read += 1;
    }
    return units[0..write];
}

pub fn convertDomString(
    adapter: *const Adapter,
    value: Value,
    allocator: std.mem.Allocator,
    legacy_null_to_empty: bool,
) Error![]u16 {
    return convertString(adapter, value, allocator, .dom_string, legacy_null_to_empty);
}

pub fn convertUsvString(
    adapter: *const Adapter,
    value: Value,
    allocator: std.mem.Allocator,
    legacy_null_to_empty: bool,
) Error![]u16 {
    return convertString(adapter, value, allocator, .usv_string, legacy_null_to_empty);
}

/// Forward the embedding specification's security check. This is intentionally
/// an explicit capability: Web IDL defines the inputs and propagation rule,
/// while the embedding specification defines whether access is permitted.
pub fn performSecurityCheck(
    adapter: *const Adapter,
    object: Value,
    identifier: PropertyKey,
    operation: SecurityOperation,
) Error!void {
    const check = adapter.securityCheck orelse return error.Unsupported;
    return check(adapter.userdata, object, identifier, operation);
}

/// Perform generic property access. New hosts should provide `getProperty` so
/// Symbol keys and host-owned result lifetimes are represented exactly. The
/// legacy string-only `get` callback is a compatibility fallback for string
/// keys; Symbol access remains explicitly Unsupported without the new hook.
pub fn getProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyResult {
    if (adapter.getProperty) |get| return get(adapter.userdata, object, key);
    return switch (key) {
        .string => |name| .{ .value = try adapter.get(adapter.userdata, object, name) },
        .symbol => error.Unsupported,
    };
}

/// Read an attribute through the generic property capability. The returned
/// descriptor is owned by the caller according to its lifetime and must be
/// released with `releasePropertyResult` when it carries a cleanup hook.
pub fn getAttribute(adapter: *const Adapter, object: Value, attribute: AttributeDescriptor) Error!PropertyResult {
    if (attribute.security_identifier) |identifier| try performSecurityCheck(adapter, object, identifier, .getter);
    return getProperty(adapter, object, attribute.key);
}

fn attributeReceiverMatches(adapter: *const Adapter, object: Value, attribute: AttributeDescriptor) Error!bool {
    if (!attribute.legacy_lenient_this) return true;
    if (!(try isObject(adapter, object))) return false;
    const identifier = attribute.interface_identifier orelse return error.TypeError;
    const implements = adapter.implementsInterface orelse return error.Unsupported;
    return implements(adapter.userdata, object, identifier);
}

/// Read a `[LegacyLenientThis]` attribute without manufacturing an undefined
/// host value. `null` means the receiver was intentionally ignored; a present
/// result follows the same ownership and security rules as `getAttribute`.
pub fn getAttributeIfApplicable(
    adapter: *const Adapter,
    object: Value,
    attribute: AttributeDescriptor,
) Error!?PropertyResult {
    if (!(try attributeReceiverMatches(adapter, object, attribute))) return null;
    return try getAttribute(adapter, object, attribute);
}

/// Collect the values used by Web IDL's default `toJSON` operation. The input
/// stack is derived-to-base, so reversing it visits ancestors first. Duplicate
/// identifiers update the existing ordered-map entry without changing its
/// position, and non-JSON attributes are skipped before invoking the host.
/// The caller supplies storage and releases the returned entries with
/// `releaseDefaultToJsonEntries`.
pub fn collectDefaultToJsonAttributes(
    adapter: *const Adapter,
    object: Value,
    inheritance_stack: []const DefaultToJsonInterface,
    output: []DefaultToJsonEntry,
) Error![]DefaultToJsonEntry {
    try requireInternalObject(adapter, object);
    var count: usize = 0;
    errdefer releaseDefaultToJsonEntries(adapter, output[0..count]);

    var stack_index = inheritance_stack.len;
    while (stack_index > 0) {
        stack_index -= 1;
        const definition = inheritance_stack[stack_index];
        if (!definition.has_default_to_json) continue;

        for (definition.attributes) |attribute| {
            if (!attribute.json_type) continue;
            if (attribute.identifier.len == 0) return error.TypeError;

            var property = try getAttribute(adapter, object, .{
                .key = .{ .string = attribute.identifier },
                .security_identifier = attribute.identifier,
            });
            var property_owned = true;
            defer if (property_owned) releasePropertyResult(adapter, &property);

            var existing: ?usize = null;
            for (output[0..count], 0..) |entry, index| {
                if (std.mem.eql(u8, entry.identifier, attribute.identifier)) {
                    existing = index;
                    break;
                }
            }
            if (existing) |index| {
                releasePropertyResult(adapter, &output[index].value);
                output[index].value = property;
                property_owned = false;
            } else {
                if (count == output.len) return error.OutOfMemory;
                output[count] = .{ .identifier = attribute.identifier, .value = property };
                property_owned = false;
                count += 1;
            }
        }
    }
    return output[0..count];
}

pub fn releaseDefaultToJsonEntries(adapter: *const Adapter, entries: []DefaultToJsonEntry) void {
    for (entries) |*entry| releasePropertyResult(adapter, &entry.value);
}

/// Perform an own-property lookup without consulting the prototype chain. A
/// missing capability is explicit Unsupported instead of being approximated
/// with ordinary [[Get]].
pub fn getOwnProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyResult {
    try requireInternalObject(adapter, object);
    const get = adapter.getOwnProperty orelse return error.Unsupported;
    return get(adapter.userdata, object, key);
}

pub fn hasOwnProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    const has = adapter.hasOwnProperty orelse return error.Unsupported;
    return has(adapter.userdata, object, key);
}

/// Read an own-property descriptor without consulting the prototype chain.
/// The host must keep `found` and `descriptor` consistent; accepting an
/// ambiguous result would make a missing non-configurable property
/// indistinguishable from a malformed descriptor.
pub fn getOwnPropertyDescriptor(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult {
    try requireInternalObject(adapter, object);
    const get = adapter.getOwnPropertyDescriptor orelse return error.Unsupported;
    var result = try get(adapter.userdata, object, key);
    errdefer releasePropertyDescriptorResult(adapter, &result);
    if (result.found != (result.descriptor != null)) return error.TypeError;
    if (result.descriptor) |descriptor| try validatePropertyDescriptor(adapter, descriptor);
    return result;
}

/// Release an own-property descriptor result at most once. Clearing the
/// result before calling host code makes re-entrant cleanup deterministic.
pub fn releasePropertyDescriptorResult(adapter: *const Adapter, result: *PropertyDescriptorResult) void {
    const release = result.release;
    const snapshot = result.*;
    result.* = .{};
    if (release) |cleanup| cleanup(adapter.userdata, &snapshot);
}

fn validPropertyDescriptor(descriptor: PropertyDescriptor) bool {
    const has_data = descriptor.value != null or descriptor.writable != null;
    const has_accessor = descriptor.getter != null or descriptor.setter != null;
    return !(has_data and has_accessor);
}

/// Accessor values are part of the JavaScript property-descriptor contract,
/// not arbitrary opaque values. The adapter is the only layer that can answer
/// whether a value is callable, including proxies and cross-realm functions.
/// A missing capability is therefore explicit Unsupported rather than an
/// optimistic acceptance of a malformed engine-only descriptor.
fn validatePropertyDescriptor(adapter: *const Adapter, descriptor: PropertyDescriptor) Error!void {
    if (!validPropertyDescriptor(descriptor)) return error.TypeError;
    if (descriptor.getter) |getter| if (!(try isCallable(adapter, getter))) return error.TypeError;
    if (descriptor.setter) |setter| if (!(try isCallable(adapter, setter))) return error.TypeError;
}

/// Define an own property through the host. Descriptor shape is checked before
/// crossing the adapter boundary; descriptor compatibility, proxy behavior,
/// and exception identity remain host semantics.
pub fn defineOwnProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool {
    try requireInternalObject(adapter, object);
    try validatePropertyDescriptor(adapter, descriptor);
    const define = adapter.defineOwnProperty orelse return error.Unsupported;
    return define(adapter.userdata, object, key, descriptor);
}

pub fn getPrototypeOf(adapter: *const Adapter, object: Value) Error!PrototypeResult {
    try requireInternalObject(adapter, object);
    const get = adapter.getPrototypeOf orelse return error.Unsupported;
    var result = try get(adapter.userdata, object);
    errdefer releasePrototypeResult(adapter, &result);
    if (result.prototype) |prototype| if (!(try isObject(adapter, prototype))) return error.TypeError;
    return result;
}

pub fn releasePrototypeResult(adapter: *const Adapter, result: *PrototypeResult) void {
    const release = result.release;
    var snapshot = result.*;
    snapshot.release = null;
    result.* = .{};
    if (release) |cleanup| cleanup(adapter.userdata, &snapshot);
}

pub fn setPrototypeOf(adapter: *const Adapter, object: Value, prototype: ?Value) Error!bool {
    try requireInternalObject(adapter, object);
    if (prototype) |candidate| if (!(try isObject(adapter, candidate))) return error.TypeError;
    const set = adapter.setPrototypeOf orelse return error.Unsupported;
    return set(adapter.userdata, object, prototype);
}

pub fn isExtensible(adapter: *const Adapter, object: Value) Error!bool {
    try requireInternalObject(adapter, object);
    const check = adapter.isExtensible orelse return error.Unsupported;
    return check(adapter.userdata, object);
}

pub fn preventExtensions(adapter: *const Adapter, object: Value) Error!bool {
    try requireInternalObject(adapter, object);
    const prevent = adapter.preventExtensions orelse return error.Unsupported;
    return prevent(adapter.userdata, object);
}

/// Forward generic [[Set]] without guessing whether a Web IDL attribute uses
/// PutForwards, Replaceable, a proxy trap, or an ordinary data property.
pub fn setProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey, value: Value) Error!void {
    try requireInternalObject(adapter, object);
    const set = adapter.setProperty orelse return error.Unsupported;
    return set(adapter.userdata, object, key, value);
}

/// Forward generic [[Delete]]. A legacy platform object must use its dedicated
/// indexed/named delete hook instead of this generic operation.
pub fn deleteProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    const delete = adapter.deleteProperty orelse return error.Unsupported;
    return delete(adapter.userdata, object, key);
}

/// Write an attribute without emulating Web IDL setters. A readonly member is
/// rejected before any host operation, while writable members require the
/// host's actual [[Set]] capability (including PutForwards/Replaceable and
/// proxy behavior).
pub fn setAttribute(adapter: *const Adapter, object: Value, attribute: AttributeDescriptor, value: Value) Error!void {
    if (!(try attributeReceiverMatches(adapter, object, attribute))) return;
    if (attribute.readonly and attribute.legacy_lenient_setter) return;
    if (attribute.readonly) return error.TypeError;
    if (attribute.security_identifier) |identifier| try performSecurityCheck(adapter, object, identifier, .setter);
    return setProperty(adapter, object, attribute.key, value);
}

/// Constants are read-only IDL properties. Their value is still obtained from
/// the host so realm, exposure, and exception behavior remain observable.
pub fn getConstant(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyResult {
    return getProperty(adapter, object, key);
}

/// Invoke an operation exposed as an object property with the original object
/// as receiver. The property result is released after the call, including
/// when callability or invocation fails.
pub fn invokeProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey, arguments: []const Value) Error!Value {
    try requireInternalObject(adapter, object);
    var property = try getProperty(adapter, object, key);
    defer releasePropertyResult(adapter, &property);
    if (!try isCallable(adapter, property.value)) return error.TypeError;
    return invoke(adapter, property.value, object, arguments);
}

/// Invoke an interface object's `toString` method with the object as its
/// receiver. This is the adapter-level part of the Web IDL algorithm: method
/// lookup, callability, receiver identity, exception propagation, and result
/// cleanup are observable here. String coercion of the returned value remains
/// a host operation and is intentionally not guessed by this layer.
pub fn invokeToString(adapter: *const Adapter, object: Value) Error!Value {
    try requireInternalObject(adapter, object);
    var method = try getProperty(adapter, object, .{ .string = "toString" });
    defer releasePropertyResult(adapter, &method);
    if (!(try isCallable(adapter, method.value))) return error.TypeError;
    return invoke(adapter, method.value, object, &.{});
}

/// Select one semantically validated overload. Arity is checked here and the
/// optional predicate is the only place where host-specific conversion rules
/// enter the selection. Equal best candidates are ambiguous and therefore a
/// TypeError; no candidate is treated as an implicit fallback.
pub fn selectOverload(adapter: *const Adapter, candidates: []const OverloadCandidate, arguments: []const Value) Error!usize {
    // Web IDL resolves against min(the longest declared list, the number of
    // supplied arguments). Extra JavaScript arguments are ignored after the
    // selected overload's declared list; they are not an automatic TypeError.
    var longest_declared: usize = 0;
    var has_bounded_candidate = false;
    for (candidates) |candidate| {
        if (candidate.max_arguments) |maximum| {
            has_bounded_candidate = true;
            longest_declared = @max(longest_declared, maximum);
        }
    }
    const argument_count = if (has_bounded_candidate)
        @min(longest_declared, arguments.len)
    else
        arguments.len;

    var selected: ?usize = null;
    var selected_specificity: u16 = 0;
    for (candidates, 0..) |candidate, index| {
        if (arguments.len < candidate.min_arguments) continue;
        const candidate_arguments = if (candidate.max_arguments) |maximum| blk: {
            if (maximum != argument_count) continue;
            break :blk arguments[0..argument_count];
        } else arguments;
        if (candidate.matches) |matches| if (!(try matches(adapter.userdata, candidate_arguments))) continue;

        if (selected == null or candidate.specificity > selected_specificity) {
            selected = index;
            selected_specificity = candidate.specificity;
        } else if (candidate.specificity == selected_specificity) {
            return error.TypeError;
        }
    }
    return selected orelse error.TypeError;
}

/// Invoke a pre-fetched callable using the selected overload. Keeping this
/// separate from property lookup lets generated bindings preserve a property
/// result until all required host checks have completed.
pub fn invokeOverload(
    adapter: *const Adapter,
    function: Value,
    receiver: Value,
    candidates: []const OverloadCandidate,
    arguments: []const Value,
) Error!Value {
    _ = try selectOverload(adapter, candidates, arguments);
    if (!try isCallable(adapter, function)) return error.TypeError;
    return invoke(adapter, function, receiver, arguments);
}

/// Lookup and invoke an overloaded operation as one cleanup-safe operation.
pub fn invokePropertyOverload(
    adapter: *const Adapter,
    object: Value,
    key: OwnPropertyKey,
    candidates: []const OverloadCandidate,
    arguments: []const Value,
) Error!Value {
    try requireInternalObject(adapter, object);
    var property = try getProperty(adapter, object, key);
    defer releasePropertyResult(adapter, &property);
    return invokeOverload(adapter, property.value, object, candidates, arguments);
}

/// Dispatch a generated JavaScript operation from its stable descriptor. This
/// is intentionally a thin composition of lookup, overload selection, and
/// invocation so every host-observable step is performed exactly once.
pub fn invokeOperation(
    adapter: *const Adapter,
    object: Value,
    operation: OperationDescriptor,
    arguments: []const Value,
) Error!Value {
    try requireInternalObject(adapter, object);
    if (operation.security_identifier) |identifier| try performSecurityCheck(adapter, object, identifier, .method);
    return invokePropertyOverload(adapter, object, operation.key, operation.candidates, arguments);
}

fn bindingOperationName(operation: OperationDescriptor) Error!PropertyKey {
    if (operation.security_identifier) |identifier| {
        if (identifier.len == 0) return error.TypeError;
        return identifier;
    }
    return switch (operation.key) {
        .string => |identifier| if (identifier.len != 0) identifier else error.TypeError,
        .symbol => error.TypeError,
    };
}

/// Execute one generated interface operation, including receiver identity,
/// implementation/security checks, overload dispatch, and optional Promise
/// wrapping.  The operation descriptor is copied before the implementation
/// check so its security check is not performed twice after that check has
/// already validated the receiver.
pub fn invokeBindingOperation(
    adapter: *const Adapter,
    receiver: Value,
    descriptor: BindingOperationDescriptor,
    arguments: []const Value,
) Error!BindingCallResult {
    var operation = descriptor.operation;
    var target = receiver;
    if (descriptor.interface_identifier) |interface_identifier| {
        if (interface_identifier.len == 0) return error.TypeError;
        const operation_name = try bindingOperationName(operation);
        target = try implementationCheck(
            adapter,
            receiver,
            interface_identifier,
            operation_name,
            .method,
        );
        operation.security_identifier = null;
    } else {
        try requireInternalObject(adapter, receiver);
    }

    const value = try invokeOperation(adapter, target, operation, arguments);
    if (descriptor.returns_promise) return .{ .promise = try resolvePromise(adapter, value) };
    return .{ .value = value };
}

/// Execute a generated callback boundary and optionally adopt its result as a
/// host Promise.  Callback functions receive the explicit `this_value`; a
/// callback-interface descriptor defers operation lookup to
/// `invokeCallbackInterface`, so the callback object remains the receiver for
/// non-callable callback-interface objects.
pub fn invokeBindingCallback(
    adapter: *const Adapter,
    callback: Value,
    this_value: Value,
    descriptor: BindingCallbackDescriptor,
    arguments: []const Value,
) Error!BindingCallResult {
    const value = if (descriptor.callback_interface) |callback_interface| blk: {
        break :blk try invokeCallbackInterface(adapter, callback, callback_interface, arguments);
    } else try invokeCallback(adapter, callback, this_value, arguments);
    if (descriptor.returns_promise) return .{ .promise = try resolvePromise(adapter, value) };
    return .{ .value = value };
}

test "runtime adapter generated binding batch preserves receiver descriptors callbacks promises and exceptions" {
    const State = struct {
        object: Value,
        primitive: Value,
        function: Value,
        callback_object: Value,
        callback_method: Value,
        result: Value,
        promise: Value,
        exception: Value,
        get_calls: usize = 0,
        property_releases: usize = 0,
        descriptor_calls: usize = 0,
        descriptor_releases: usize = 0,
        promise_resolves: usize = 0,
        promise_releases: usize = 0,
        calls: usize = 0,
        security_checks: usize = 0,
        platform_checks: usize = 0,
        interface_checks: usize = 0,
        throw_calls: usize = 0,
        last_this: ?Value = null,
        thrown: ?Value = null,
        fail_calls: bool = false,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const current = state(userdata);
            if (sameValue(value, current.primitive)) return .number;
            if (sameValue(value, current.function) or sameValue(value, current.callback_method)) return .function;
            return .object;
        }

        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }

        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }

        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }

        fn getProperty(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyResult {
            const current = state(userdata);
            current.get_calls += 1;
            const name = switch (key) {
                .string => |value| value,
                .symbol => return error.TypeError,
            };
            const value = if (std.mem.eql(u8, name, "run"))
                current.function
            else if (std.mem.eql(u8, name, "handle"))
                current.callback_method
            else
                return error.TypeError;
            return .{ .value = value, .release = releaseProperty };
        }

        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            state(userdata).property_releases += 1;
        }

        fn getOwnPropertyDescriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyDescriptorResult {
            const current = state(userdata);
            current.descriptor_calls += 1;
            return .{
                .found = true,
                .descriptor = .{ .getter = current.function },
                .release = releaseDescriptor,
            };
        }

        fn releaseDescriptor(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            state(userdata).descriptor_releases += 1;
        }

        fn call(userdata: *anyopaque, function: Value, this_value: Value, _: []const Value) Error!Value {
            const current = state(userdata);
            if (!sameValue(function, current.function) and !sameValue(function, current.callback_method)) return error.TypeError;
            current.calls += 1;
            current.last_this = this_value;
            if (current.fail_calls) return error.Exception;
            return current.result;
        }

        fn isCallable(userdata: *anyopaque, value: Value) Error!bool {
            const current = state(userdata);
            return sameValue(value, current.function) or sameValue(value, current.callback_method);
        }

        fn isPlatformObject(userdata: *anyopaque, value: Value) Error!bool {
            const current = state(userdata);
            current.platform_checks += 1;
            return sameValue(value, current.object);
        }

        fn implementsInterface(userdata: *anyopaque, object: Value, identifier: PropertyKey) Error!bool {
            const current = state(userdata);
            current.interface_checks += 1;
            return sameValue(object, current.object) and std.mem.eql(u8, identifier, "Widget");
        }

        fn securityCheck(userdata: *anyopaque, object: Value, identifier: PropertyKey, operation: SecurityOperation) Error!void {
            const current = state(userdata);
            if (!sameValue(object, current.object) or !std.mem.eql(u8, identifier, "run") or operation != .method) return error.TypeError;
            current.security_checks += 1;
        }

        fn promiseResolve(userdata: *anyopaque, value: Value) Error!PromiseResolution {
            const current = state(userdata);
            if (!sameValue(value, current.result)) return error.TypeError;
            current.promise_resolves += 1;
            return .{ .promise = current.promise, .release = releasePromise };
        }

        fn releasePromise(userdata: *anyopaque, _: *const PromiseResolution) void {
            state(userdata).promise_releases += 1;
        }

        fn exceptionValue(userdata: *anyopaque) ?Value {
            return state(userdata).exception;
        }

        fn throwException(userdata: *anyopaque, exception: Value) Error!void {
            const current = state(userdata);
            if (!sameValue(exception, current.exception)) return error.TypeError;
            current.throw_calls += 1;
            current.thrown = exception;
        }
    };

    var markers: [8]u8 = undefined;
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .primitive = .{ .handle = @ptrCast(&markers[1]) },
        .function = .{ .handle = @ptrCast(&markers[2]) },
        .callback_object = .{ .handle = @ptrCast(&markers[3]) },
        .callback_method = .{ .handle = @ptrCast(&markers[4]) },
        .result = .{ .handle = @ptrCast(&markers[5]) },
        .promise = .{ .handle = @ptrCast(&markers[6]) },
        .exception = .{ .handle = @ptrCast(&markers[7]) },
    };
    var adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.getProperty,
        .getOwnPropertyDescriptor = Host.getOwnPropertyDescriptor,
        .call = Host.call,
        .isCallable = Host.isCallable,
        .isPlatformObject = Host.isPlatformObject,
        .implementsInterface = Host.implementsInterface,
        .securityCheck = Host.securityCheck,
        .promiseResolve = Host.promiseResolve,
        .exceptionValue = Host.exceptionValue,
        .throwException = Host.throwException,
    };

    const candidates = [_]OverloadCandidate{.{ .min_arguments = 0, .max_arguments = 0, .specificity = 1 }};
    const operation = BindingOperationDescriptor{
        .interface_identifier = "Widget",
        .operation = .{
            .key = .{ .string = "run" },
            .candidates = &candidates,
            .security_identifier = "run",
        },
        .returns_promise = true,
    };
    var operation_result = try invokeBindingOperation(&adapter, state.object, operation, &.{});
    switch (operation_result) {
        .value => return error.TestUnexpectedResult,
        .promise => |resolution| try std.testing.expect(sameValue(resolution.promise, state.promise)),
    }
    try std.testing.expectEqual(@as(usize, 1), state.platform_checks);
    try std.testing.expectEqual(@as(usize, 1), state.interface_checks);
    try std.testing.expectEqual(@as(usize, 1), state.security_checks);
    try std.testing.expectEqual(@as(usize, 1), state.get_calls);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expect(sameValue(state.last_this.?, state.object));
    try std.testing.expectEqual(@as(usize, 1), state.property_releases);
    try std.testing.expectEqual(@as(usize, 1), state.promise_resolves);
    releaseBindingCallResult(&adapter, &operation_result);
    try std.testing.expectEqual(@as(usize, 1), state.promise_releases);

    const ordinary_operation = OperationDescriptor{
        .key = .{ .string = "run" },
        .candidates = &candidates,
    };
    try std.testing.expectError(error.TypeError, invokeOperation(&adapter, state.primitive, ordinary_operation, &.{}));
    try std.testing.expectEqual(@as(usize, 1), state.get_calls);

    const callback_descriptor = BindingCallbackDescriptor{
        .callback_interface = .{ .operation = .{ .string = "handle" } },
    };
    var callback_result = try invokeBindingCallback(&adapter, state.callback_object, state.object, callback_descriptor, &.{});
    switch (callback_result) {
        .value => |value| try std.testing.expect(sameValue(value, state.result)),
        .promise => return error.TestUnexpectedResult,
    }
    try std.testing.expect(sameValue(state.last_this.?, state.callback_object));
    try std.testing.expectEqual(@as(usize, 2), state.property_releases);
    releaseBindingCallResult(&adapter, &callback_result);

    var descriptor = try getOwnPropertyDescriptor(&adapter, state.object, .{ .string = "run" });
    try std.testing.expect(descriptor.found);
    try std.testing.expect(descriptor.descriptor != null);
    releasePropertyDescriptorResult(&adapter, &descriptor);
    try std.testing.expectEqual(@as(usize, 1), state.descriptor_calls);
    try std.testing.expectEqual(@as(usize, 1), state.descriptor_releases);

    state.fail_calls = true;
    try std.testing.expectError(error.Exception, invokeBindingOperation(&adapter, state.object, .{ .operation = ordinary_operation }, &.{}));
    const observed = observeException(&adapter, error.Exception);
    try std.testing.expect(sameValue(observed.value.?, state.exception));
    try std.testing.expect(sameValue(try exceptionObject(&adapter, error.Exception), state.exception));
    try throwException(&adapter, state.exception);
    try std.testing.expectEqual(@as(usize, 1), state.throw_calls);
    try std.testing.expect(sameValue(state.thrown.?, state.exception));
}

/// Invoke a Web IDL operation whose declaration carries a special generated
/// contract, such as `[Default]`, the default `toJSON` operation, or a
/// stringifier. These operations still use ordinary host property lookup,
/// callability, overload selection, and exception propagation; the explicit
/// kind gate prevents generated dispatch tables from silently treating a
/// regular operation as a synthesized one.
pub fn invokeSpecialOperation(
    adapter: *const Adapter,
    object: Value,
    operation: OperationDescriptor,
    arguments: []const Value,
) Error!Value {
    if (operation.kind == .ordinary) return error.TypeError;
    return invokeOperation(adapter, object, operation, arguments);
}

/// Invoke a callback after an explicit host callability check. Generated
/// callback-interface and callback-function bindings should use this helper
/// instead of inferring callability from a failed call operation.
pub fn invokeCallback(
    adapter: *const Adapter,
    callback: Value,
    this_value: Value,
    arguments: []const Value,
) Error!Value {
    if (!(try isCallable(adapter, callback))) return error.TypeError;
    return invoke(adapter, callback, this_value, arguments);
}

/// Invoke a callback with the legacy `[LegacyTreatNonObjectAsNull]` boundary.
/// The caller supplies the host's canonical null value; no engine-specific
/// null singleton is invented here. A callable value follows the ordinary
/// callback path and preserves its receiver and exception identity.
pub fn invokeCallbackWithLegacyNull(
    adapter: *const Adapter,
    callback: Value,
    this_value: Value,
    arguments: []const Value,
    null_value: Value,
) Error!Value {
    if (!(try isCallable(adapter, callback))) return null_value;
    return invoke(adapter, callback, this_value, arguments);
}

/// Call the function object created for a legacy callback interface. Web IDL
/// specifies that its builtin body always throws TypeError; the adapter is
/// consulted only for the callable boundary and no host callback is invoked.
pub fn invokeLegacyCallbackInterfaceObject(
    adapter: *const Adapter,
    callback_interface_object: Value,
    _: Value,
    _: []const Value,
) Error!Value {
    if (!(try isCallable(adapter, callback_interface_object))) return error.TypeError;
    return error.TypeError;
}

/// Convert a value to a callback interface without probing its operation. Web
/// IDL callback-interface conversion is an object conversion; operation lookup
/// belongs to invocation and must not reject an ordinary object or trigger a
/// getter during conversion.
pub fn convertCallbackInterface(
    adapter: *const Adapter,
    value: Value,
    descriptor: CallbackInterfaceDescriptor,
) Error!Value {
    if (!(try isObject(adapter, value))) return error.TypeError;
    _ = descriptor;
    return value;
}

/// Invoke a callback interface. Callable callback-interface objects are called
/// directly with `undefined` as their receiver. Ordinary objects resolve the
/// declared operation at call time and use the callback-interface object as
/// its receiver; this preserves replacement, getter, proxy, and exception
/// observability.
pub fn invokeCallbackInterface(
    adapter: *const Adapter,
    callback_interface: Value,
    descriptor: CallbackInterfaceDescriptor,
    arguments: []const Value,
) Error!Value {
    if (!(try isObject(adapter, callback_interface))) return error.TypeError;
    if (try isCallable(adapter, callback_interface)) {
        return invoke(adapter, callback_interface, try undefinedValue(adapter), arguments);
    }
    var operation = try getProperty(adapter, callback_interface, descriptor.operation);
    defer releasePropertyResult(adapter, &operation);
    if (!(try isCallable(adapter, operation.value))) return error.TypeError;
    return invoke(adapter, operation.value, callback_interface, arguments);
}

/// Apply Web IDL's legacy-platform "is an array index" algorithm to an opaque
/// property key. CanonicalNumericIndexString accepts only the exact decimal
/// spelling that JavaScript would produce for a non-negative integer; this
/// deliberately rejects `-0`, leading zeroes, exponent/decimal spellings, and
/// the array-length sentinel 2^32-1 without allocating or coercing through a
/// host Number conversion.
fn legacyArrayIndexValue(key: OwnPropertyKey) ?u32 {
    const name = switch (key) {
        .string => |value| value,
        .symbol => return null,
    };
    if (name.len == 0 or std.mem.eql(u8, name, "-0")) return null;
    if (name.len > 1 and name[0] == '0') return null;
    var index: u64 = 0;
    for (name) |character| {
        if (character < '0' or character > '9') return null;
        const digit = @as(u64, character - '0');
        if (index > 0xFFFF_FFFE / 10) return null;
        index = index * 10 + digit;
        if (index >= 0xFFFF_FFFF) return null;
    }
    return @intCast(index);
}

pub fn isLegacyArrayIndex(key: OwnPropertyKey) bool {
    return legacyArrayIndexValue(key) != null;
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L14205-L14221 canonical legacy array-index names preserve boundaries" {
    try std.testing.expect(isLegacyArrayIndex(.{ .string = "0" }));
    try std.testing.expect(isLegacyArrayIndex(.{ .string = "4294967294" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "-0" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "00" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "1.0" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "1e0" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "4294967295" }));
    try std.testing.expect(!isLegacyArrayIndex(.{ .string = "999999999999999999999999" }));
    var symbol_marker: u8 = 0;
    try std.testing.expect(!isLegacyArrayIndex(.{ .symbol = .{ .handle = @ptrCast(&symbol_marker) } }));
}

/// Forward [[HasProperty]] to the host. This cannot be implemented by reading
/// a property and comparing it with undefined, because presence and value are
/// observably different and prototype/Symbol semantics belong to the host.
pub fn hasProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    const has = adapter.hasProperty orelse return error.Unsupported;
    return has(adapter.userdata, object, key);
}

/// Dispatch a legacy platform-object operation without converting indexed
/// keys to strings. This preserves the distinction required by legacy
/// indexed/named property algorithms and keeps unsupported hooks explicit.
pub fn legacyGet(adapter: *const Adapter, object: Value, key: LegacyPropertyKey) Error!PropertyResult {
    try requireInternalObject(adapter, object);
    return switch (key) {
        .indexed => |index| legacyIndexedGet(adapter, object, index),
        .named => |name| legacyNamedGet(adapter, object, name),
    };
}

/// Forward legacy indexed/named presence checks without coercing an index to
/// a string or falling back to ordinary [[HasProperty]].
pub fn legacyHas(adapter: *const Adapter, object: Value, key: LegacyPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    return switch (key) {
        .indexed => |index| legacyIndexedHas(adapter, object, index),
        .named => |name| legacyNamedHas(adapter, object, name),
    };
}

pub fn legacySet(adapter: *const Adapter, object: Value, key: LegacyPropertyKey, value: Value) Error!void {
    try requireInternalObject(adapter, object);
    return switch (key) {
        .indexed => |index| legacyIndexedSet(adapter, object, index, value),
        .named => |name| legacyNamedSet(adapter, object, name, value),
    };
}

fn legacyPropertyKeyAsOwnPropertyKey(key: LegacyPropertyKey, buffer: *[10]u8) OwnPropertyKey {
    return switch (key) {
        .indexed => |index| .{ .string = std.fmt.bufPrint(buffer, "{d}", .{index}) catch unreachable },
        .named => |name| .{ .string = name },
    };
}

/// WHATWG Web IDL #L14065 legacy [[Set]] with its observable Receiver. The
/// typed compatibility callbacks are used only for the exact-object case;
/// different receivers require a host implementation of the full algorithm.
pub fn legacySetWithReceiver(
    adapter: *const Adapter,
    object: Value,
    receiver: Value,
    key: LegacyPropertyKey,
    value: Value,
) Error!bool {
    try requireInternalObject(adapter, object);
    try requireInternalObject(adapter, receiver);
    if (adapter.legacySetWithReceiver) |set| {
        return set(adapter.userdata, object, receiver, key, value);
    }
    if (!sameValue(object, receiver)) return error.Unsupported;
    const typed_set_available = switch (key) {
        .indexed => adapter.legacyIndexedSet != null,
        .named => adapter.legacyNamedSet != null,
    };
    if (typed_set_available) {
        try legacySet(adapter, object, key, value);
        return true;
    }
    var key_buffer: [10]u8 = undefined;
    try setProperty(adapter, object, legacyPropertyKeyAsOwnPropertyKey(key, &key_buffer), value);
    return true;
}

test "runtime WHATWG #L14065 legacy Set preserves Receiver and canonical generic fallback" {
    const State = struct {
        object: Value,
        value: Value,
        generic_sets: usize = 0,
        typed_sets: usize = 0,
        key_bytes: [10]u8 = undefined,
        key_len: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn setProperty(userdata: *anyopaque, _: Value, key: OwnPropertyKey, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.generic_sets += 1;
            switch (key) {
                .string => |name| {
                    state.key_len = name.len;
                    std.mem.copyForwards(u8, state.key_bytes[0..name.len], name);
                },
                .symbol => return error.TypeError,
            }
        }
        fn namedSet(userdata: *anyopaque, _: Value, name: PropertyKey, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (!std.mem.eql(u8, name, "title")) return error.TypeError;
            state.typed_sets += 1;
        }
    };

    var object_marker: u8 = 0;
    var other_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const other = Value{ .handle = @ptrCast(&other_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    var state = State{ .object = object, .value = value };
    var adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .setProperty = Mock.setProperty,
    };

    try std.testing.expect(try legacySetWithReceiver(&adapter, object, object, .{ .indexed = 7 }, value));
    try std.testing.expectEqualStrings("7", state.key_bytes[0..state.key_len]);
    try std.testing.expect(try legacySetWithReceiver(&adapter, object, object, .{ .named = "title" }, value));
    try std.testing.expectEqual(@as(usize, 2), state.generic_sets);
    try std.testing.expectError(error.Unsupported, legacySetWithReceiver(&adapter, object, other, .{ .named = "title" }, value));

    adapter.legacyNamedSet = Mock.namedSet;
    try std.testing.expect(try legacySetWithReceiver(&adapter, object, object, .{ .named = "title" }, value));
    try std.testing.expectEqual(@as(usize, 1), state.typed_sets);
    try std.testing.expectEqual(@as(usize, 2), state.generic_sets);
}

pub fn legacyDelete(adapter: *const Adapter, object: Value, key: LegacyPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    return switch (key) {
        .indexed => |index| legacyIndexedDelete(adapter, object, index),
        .named => |name| legacyNamedDelete(adapter, object, name),
    };
}

/// Release a result returned by unified legacy-property dispatch. Clearing the
/// union before host cleanup makes repeated or re-entrant cleanup harmless.
pub fn releaseLegacyPropertyResult(adapter: *const Adapter, result: *LegacyPropertyResult) void {
    switch (result.*) {
        .property => |*property| releasePropertyResult(adapter, property),
        else => {},
    }
    result.* = .undefined;
}

fn legacyPropertyArgumentsValid(operation: LegacyPropertyOperation, arguments: LegacyPropertyArguments) bool {
    return switch (operation) {
        .get, .has, .delete => arguments.value == null,
        .set => arguments.value != null,
    };
}

fn dispatchTypedLegacyProperty(
    adapter: *const Adapter,
    object: Value,
    key: LegacyPropertyKey,
    operation: LegacyPropertyOperation,
    arguments: LegacyPropertyArguments,
) Error!LegacyPropertyResult {
    return switch (operation) {
        .get => .{ .property = try legacyGet(adapter, object, key) },
        .has => .{ .boolean = try legacyHas(adapter, object, key) },
        .set => blk: {
            try legacySet(adapter, object, key, arguments.value.?);
            break :blk .undefined;
        },
        .delete => .{ .boolean = try legacyDelete(adapter, object, key) },
    };
}

/// Dispatch indexed/named legacy platform-property operations through one
/// stable surface. If a host has not adopted the unified callback, the
/// existing typed hooks are composed without coercing indexed keys to strings.
pub fn legacyPropertyDispatch(
    adapter: *const Adapter,
    object: Value,
    key: LegacyPropertyKey,
    operation: LegacyPropertyOperation,
    arguments: LegacyPropertyArguments,
) Error!LegacyPropertyResult {
    try requireInternalObject(adapter, object);
    if (!legacyPropertyArgumentsValid(operation, arguments)) return error.TypeError;
    var result: LegacyPropertyResult = if (adapter.legacyPropertyDispatch) |dispatch| blk: {
        // Like keyed collections, a host may implement only part of the
        // unified table. Unsupported is capability negotiation; an exception
        // must not be hidden by a fallback to a different hook.
        break :blk dispatch(adapter.userdata, object, key, operation, arguments) catch |err| switch (err) {
            error.Unsupported => try dispatchTypedLegacyProperty(adapter, object, key, operation, arguments),
            else => return err,
        };
    } else try dispatchTypedLegacyProperty(adapter, object, key, operation, arguments);
    errdefer releaseLegacyPropertyResult(adapter, &result);

    switch (operation) {
        .get => switch (result) {
            .property => {},
            else => return error.TypeError,
        },
        .has, .delete => switch (result) {
            .boolean => {},
            else => return error.TypeError,
        },
        .set => switch (result) {
            .undefined => {},
            else => return error.TypeError,
        },
    }
    return result;
}

/// Forward a legacy platform object's indexed getter. This does not fall back
/// to a string property such as "0", because the host may implement indexed
/// exotic behavior with different bounds and enumerability.
pub fn legacyIndexedGet(adapter: *const Adapter, object: Value, index: u32) Error!PropertyResult {
    try requireInternalObject(adapter, object);
    const get = adapter.legacyIndexedGet orelse return error.Unsupported;
    return get(adapter.userdata, object, index);
}

/// Forward a legacy platform object's named getter without changing the name
/// or routing it through ordinary [[Get]].
pub fn legacyNamedGet(adapter: *const Adapter, object: Value, name: PropertyKey) Error!PropertyResult {
    try requireInternalObject(adapter, object);
    const get = adapter.legacyNamedGet orelse return error.Unsupported;
    return get(adapter.userdata, object, name);
}

pub fn legacyIndexedHas(adapter: *const Adapter, object: Value, index: u32) Error!bool {
    try requireInternalObject(adapter, object);
    const has = adapter.legacyIndexedHas orelse return error.Unsupported;
    return has(adapter.userdata, object, index);
}

pub fn legacyNamedHas(adapter: *const Adapter, object: Value, name: PropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    const has = adapter.legacyNamedHas orelse return error.Unsupported;
    return has(adapter.userdata, object, name);
}

pub fn legacyIndexedSet(adapter: *const Adapter, object: Value, index: u32, value: Value) Error!void {
    try requireInternalObject(adapter, object);
    const set = adapter.legacyIndexedSet orelse return error.Unsupported;
    return set(adapter.userdata, object, index, value);
}

pub fn legacyNamedSet(adapter: *const Adapter, object: Value, name: PropertyKey, value: Value) Error!void {
    try requireInternalObject(adapter, object);
    const set = adapter.legacyNamedSet orelse return error.Unsupported;
    return set(adapter.userdata, object, name, value);
}

pub fn legacyIndexedDelete(adapter: *const Adapter, object: Value, index: u32) Error!bool {
    try requireInternalObject(adapter, object);
    const delete = adapter.legacyIndexedDelete orelse return error.Unsupported;
    return delete(adapter.userdata, object, index);
}

pub fn legacyNamedDelete(adapter: *const Adapter, object: Value, name: PropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    const delete = adapter.legacyNamedDelete orelse return error.Unsupported;
    return delete(adapter.userdata, object, name);
}

/// Forward a legacy platform object's [[GetOwnProperty]] algorithm without
/// falling back to ordinary [[GetOwnProperty]]. The descriptor contract is
/// validated and malformed host results are released before the error escapes.
pub fn legacyGetOwnProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult {
    try requireInternalObject(adapter, object);
    var result = if (adapter.legacyGetOwnPropertyWithVisibility) |get| blk: {
        break :blk try get(adapter.userdata, object, key, false);
    } else if (adapter.legacyGetOwnProperty) |get| blk: {
        break :blk try get(adapter.userdata, object, key);
    } else {
        return error.Unsupported;
    };
    errdefer releasePropertyDescriptorResult(adapter, &result);
    if (result.found != (result.descriptor != null)) return error.TypeError;
    if (result.descriptor) |descriptor| try validatePropertyDescriptor(adapter, descriptor);
    return result;
}

/// The `ignoreNamedProps` branch of LegacyPlatformObjectGetOwnProperty
/// (#L14306) must not be approximated by the ordinary descriptor hook.
pub fn legacyGetOwnPropertyIgnoringNamed(
    adapter: *const Adapter,
    object: Value,
    key: OwnPropertyKey,
    ignore_named_properties: bool,
) Error!PropertyDescriptorResult {
    try requireInternalObject(adapter, object);
    var result = if (adapter.legacyGetOwnPropertyWithVisibility) |get| blk: {
        break :blk try get(adapter.userdata, object, key, ignore_named_properties);
    } else if (ignore_named_properties) {
        return error.Unsupported;
    } else if (adapter.legacyGetOwnProperty) |get| blk: {
        break :blk try get(adapter.userdata, object, key);
    } else {
        return error.Unsupported;
    };
    errdefer releasePropertyDescriptorResult(adapter, &result);
    if (result.found != (result.descriptor != null)) return error.TypeError;
    if (result.descriptor) |descriptor| try validatePropertyDescriptor(adapter, descriptor);
    return result;
}

/// Forward the named-property visibility algorithm used by legacy platform
/// objects (#L14225). The host observes own properties and the prototype chain;
/// the runtime-neutral layer carries only the OverrideBuiltIns policy bit.
pub fn legacyNamedPropertyVisible(
    adapter: *const Adapter,
    object: Value,
    name: PropertyKey,
    options: LegacyPlatformObjectOptions,
) Error!bool {
    try requireInternalObject(adapter, object);
    if (!options.supports_named) return false;
    const visible = adapter.legacyNamedPropertyVisibility orelse return error.Unsupported;
    return visible(adapter.userdata, object, name, options);
}

/// Forward a legacy platform object's [[DefineOwnProperty]] algorithm. The
/// descriptor is checked before crossing the host boundary, but the host keeps
/// legacy indexed/named visibility and replacement rules.
pub fn legacyDefineOwnProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool {
    try requireInternalObject(adapter, object);
    try validatePropertyDescriptor(adapter, descriptor);
    const define = adapter.legacyDefineOwnProperty orelse return error.Unsupported;
    return define(adapter.userdata, object, key, descriptor);
}

fn namedPropertyArgumentsValid(operation: NamedPropertyOperation, arguments: NamedPropertyArguments) bool {
    return switch (operation) {
        .get_own, .delete, .prevent_extensions => arguments.descriptor == null,
        .define_own => arguments.descriptor != null,
    };
}

/// Dispatch the named-property internal-method cluster through the legacy
/// platform-object hooks. This preserves string-name identity and keeps
/// descriptor cleanup in the same validated path as the individual methods.
pub fn namedPropertyDispatch(
    adapter: *const Adapter,
    object: Value,
    operation: NamedPropertyOperation,
    arguments: NamedPropertyArguments,
) Error!NamedPropertyResult {
    try requireInternalObject(adapter, object);
    if (!namedPropertyArgumentsValid(operation, arguments)) return error.TypeError;
    var result: NamedPropertyResult = switch (operation) {
        .get_own => .{ .descriptor = try legacyGetOwnProperty(adapter, object, .{ .string = arguments.name }) },
        .define_own => .{ .boolean = try legacyDefineOwnProperty(adapter, object, .{ .string = arguments.name }, arguments.descriptor.?) },
        .delete => .{ .boolean = try legacyNamedDelete(adapter, object, arguments.name) },
        .prevent_extensions => .{ .boolean = try legacyPreventExtensions(adapter, object) },
    };
    errdefer releaseNamedPropertyResult(adapter, &result);
    return result;
}

/// Release a named-property dispatch result at most once. Descriptor results
/// may own temporary accessor/value handles; boolean results have no cleanup.
pub fn releaseNamedPropertyResult(adapter: *const Adapter, result: *NamedPropertyResult) void {
    switch (result.*) {
        .descriptor => |*descriptor| releasePropertyDescriptorResult(adapter, descriptor),
        .boolean => {},
    }
    result.* = .{ .boolean = false };
}

/// Forward a legacy platform object's [[GetPrototypeOf]] algorithm. The
/// result is validated with the same object/null rule as ordinary prototype
/// access and is released on malformed host data.
pub fn legacyGetPrototypeOf(adapter: *const Adapter, object: Value) Error!PrototypeResult {
    try requireInternalObject(adapter, object);
    const get = adapter.legacyGetPrototypeOf orelse return error.Unsupported;
    var result = try get(adapter.userdata, object);
    errdefer releasePrototypeResult(adapter, &result);
    if (result.prototype) |prototype| if (!(try isObject(adapter, prototype))) return error.TypeError;
    return result;
}

/// Forward a legacy platform object's [[SetPrototypeOf]] algorithm without
/// falling back to the ordinary-object hook. JavaScript permits null or an
/// object prototype only; validating that shape here prevents a malformed
/// host handle from escaping to the generated binding.
pub fn legacySetPrototypeOf(adapter: *const Adapter, object: Value, prototype: ?Value) Error!bool {
    try requireInternalObject(adapter, object);
    if (prototype) |candidate| if (!(try isObject(adapter, candidate))) return error.TypeError;
    const set = adapter.legacySetPrototypeOf orelse return error.Unsupported;
    return set(adapter.userdata, object, prototype);
}

/// Forward the legacy platform object's extensibility query. This must remain
/// distinct from ordinary [[IsExtensible]] because named-property objects may
/// apply their own invariant checks.
pub fn legacyIsExtensible(adapter: *const Adapter, object: Value) Error!bool {
    try requireInternalObject(adapter, object);
    const check = adapter.legacyIsExtensible orelse return error.Unsupported;
    return check(adapter.userdata, object);
}

/// Run a legacy platform object's [[PreventExtensions]] algorithm. WHATWG
/// requires this operation to return false without consulting host state, so
/// legacy platform objects remain extensible and a missing or failing legacy
/// hook cannot leak an engine-specific exception through this boundary.
pub fn legacyPreventExtensions(adapter: *const Adapter, object: Value) Error!bool {
    try requireInternalObject(adapter, object);
    return false;
}

/// Forward a legacy platform object's [[OwnPropertyKeys]] algorithm. The host
/// supplies the indexed/name order, while this layer enforces the invariant
/// that all string keys precede all symbols and rejects duplicates.
pub fn legacyOwnPropertyKeys(adapter: *const Adapter, object: Value) Error!OwnPropertyKeys {
    try requireInternalObject(adapter, object);
    const enumerate = adapter.legacyOwnPropertyKeys orelse return error.Unsupported;
    var result = try enumerate(adapter.userdata, object);
    errdefer releaseOwnPropertyKeys(adapter, &result);
    if (!validLegacyOwnPropertyKeys(result.keys)) return error.TypeError;
    return result;
}

test "runtime WHATWG legacy OwnPropertyKeys keeps strings before symbols and releases malformed results" {
    const State = struct {
        object: Value,
        valid: []const OwnPropertyKey,
        malformed: []const OwnPropertyKey,
        malformed_after_named: []const OwnPropertyKey,
        use_malformed: bool = false,
        malformed_mode: u8 = 0,
        releases: usize = 0,
    };
    const Mock = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn keys(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const current = state(userdata);
            return .{
                .keys = if (!current.use_malformed) current.valid else if (current.malformed_mode == 0) current.malformed else current.malformed_after_named,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            state(userdata).releases += 1;
        }
    };

    var object_marker: u8 = 0;
    var symbol_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const symbol = Value{ .handle = @ptrCast(&symbol_marker) };
    const valid = [_]OwnPropertyKey{
        .{ .string = "1" },
        .{ .string = "7" },
        .{ .string = "named" },
        .{ .symbol = symbol },
    };
    const malformed = [_]OwnPropertyKey{
        .{ .string = "7" },
        .{ .string = "1" },
    };
    const malformed_after_named = [_]OwnPropertyKey{
        .{ .string = "1" },
        .{ .string = "named" },
        .{ .string = "7" },
    };
    var state = State{
        .object = object,
        .valid = &valid,
        .malformed = &malformed,
        .malformed_after_named = &malformed_after_named,
    };
    var adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .legacyOwnPropertyKeys = Mock.keys,
    };

    var keys = try legacyOwnPropertyKeys(&adapter, object);
    defer releaseOwnPropertyKeys(&adapter, &keys);
    try std.testing.expectEqual(@as(usize, 4), keys.keys.len);
    state.use_malformed = true;
    try std.testing.expectError(error.TypeError, legacyOwnPropertyKeys(&adapter, object));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    state.malformed_mode = 1;
    try std.testing.expectError(error.TypeError, legacyOwnPropertyKeys(&adapter, object));
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

/// Release a generic property result at most once. Clearing the release hook
/// before invoking host cleanup makes a re-entrant or repeated defer path safe.
pub fn releasePropertyResult(adapter: *const Adapter, result: *PropertyResult) void {
    const release = result.release;
    var snapshot = result.*;
    snapshot.release = null;
    result.release = null;
    if (release) |cleanup| cleanup(adapter.userdata, &snapshot);
}

/// Ask the host whether an opaque value is callable. This is deliberately a
/// separate capability from `call`, since a host may need to apply proxy or
/// cross-realm callability rules before invocation.
pub fn isCallable(adapter: *const Adapter, value: Value) Error!bool {
    const check = adapter.isCallable orelse return error.Unsupported;
    return check(adapter.userdata, value);
}

/// Obtain the host's canonical undefined value for algorithms whose receiver
/// is specified as JavaScript `undefined`. A missing capability is explicit
/// Unsupported; no runtime-neutral sentinel is invented.
pub fn undefinedValue(adapter: *const Adapter) Error!Value {
    const get = adapter.undefinedValue orelse return error.Unsupported;
    return get(adapter.userdata);
}

/// Invoke an opaque callable with an explicit receiver. This named helper
/// makes the operation cluster symmetric with `construct` while preserving the
/// existing required `call` ABI.
pub fn invoke(adapter: *const Adapter, function: Value, this_value: Value, arguments: []const Value) Error!Value {
    return adapter.call(adapter.userdata, function, this_value, arguments);
}

/// Construct through the host's [[Construct]] operation. The runtime-neutral
/// layer does not synthesize a prototype, allocate an object, or retry a host
/// exception when the capability is absent or fails.
pub fn construct(adapter: *const Adapter, constructor: Value, arguments: []const Value) Error!Value {
    if (!(try isObject(adapter, constructor))) return error.TypeError;
    if (adapter.isConstructor) |check| if (!(try check(adapter.userdata, constructor))) return error.TypeError;
    const create = adapter.construct orelse return error.Unsupported;
    const result = try create(adapter.userdata, constructor, arguments);
    if (!(try isObject(adapter, result))) return error.TypeError;
    return result;
}

/// Construct through an explicit environment/newTarget boundary. The host is
/// responsible for constructor semantics and realm allocation; this layer
/// validates only the object-shaped handles and the returned constructed
/// object, never retrying or substituting a different constructor.
pub fn constructInEnvironment(
    adapter: *const Adapter,
    constructor: Value,
    new_target: Value,
    arguments: []const Value,
) Error!Value {
    if (!(try isObject(adapter, constructor))) return error.TypeError;
    if (!(try isObject(adapter, new_target))) return error.TypeError;
    if (adapter.isConstructor) |check| {
        // [[Construct]] is required for the constructor itself.  NewTarget,
        // however, is checked by the Web IDL algorithm with IsCallable; it is
        // not required to pass the stronger IsConstructor predicate here.
        if (!(try check(adapter.userdata, constructor))) return error.TypeError;
    }
    if (adapter.isCallable) |check| {
        if (!(try check(adapter.userdata, new_target))) return error.TypeError;
    }
    const create = adapter.constructWithNewTarget orelse return error.Unsupported;
    const result = try create(adapter.userdata, constructor, new_target, arguments);
    if (!(try isObject(adapter, result))) return error.TypeError;
    return result;
}

test "runtime WHATWG #L14809 callback constructor validates constructor and result boundaries" {
    const State = struct {
        primitive: Value,
        result: Value,
        constructor_allowed: bool = true,
        return_primitive: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (sameValue(value, state.primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn isConstructor(userdata: *anyopaque, _: Value) Error!bool {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).constructor_allowed;
        }
        fn construct(userdata: *anyopaque, _: Value, _: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (state.return_primitive) state.primitive else state.result;
        }
    };

    var primitive_marker: u8 = 0;
    var result_marker: u8 = 0;
    var state = State{
        .primitive = .{ .handle = @ptrCast(&primitive_marker) },
        .result = .{ .handle = @ptrCast(&result_marker) },
    };
    var adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isConstructor = Mock.isConstructor,
        .construct = Mock.construct,
    };

    try std.testing.expectError(error.TypeError, construct(&adapter, state.primitive, &.{}));
    state.constructor_allowed = false;
    try std.testing.expectError(error.TypeError, construct(&adapter, state.result, &.{}));
    state.constructor_allowed = true;
    try std.testing.expect(sameValue(try construct(&adapter, state.result, &.{}), state.result));
    state.return_primitive = true;
    try std.testing.expectError(error.TypeError, construct(&adapter, state.result, &.{}));
}

test "runtime WHATWG #L12617-L12629 constructor environment checks callable NewTarget separately" {
    const State = struct {
        constructor: Value,
        new_target: Value,
        result: Value,
        new_target_callable: bool = true,
        constructor_constructible: bool = true,
        calls: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn isConstructor(userdata: *anyopaque, value: Value) Error!bool {
            const current = state(userdata);
            return sameValue(value, current.constructor) and current.constructor_constructible;
        }
        fn isCallable(userdata: *anyopaque, value: Value) Error!bool {
            const current = state(userdata);
            return sameValue(value, current.new_target) and current.new_target_callable;
        }
        fn construct(userdata: *anyopaque, constructor: Value, new_target: Value, _: []const Value) Error!Value {
            const current = state(userdata);
            if (!sameValue(constructor, current.constructor) or !sameValue(new_target, current.new_target)) return error.TypeError;
            current.calls += 1;
            return current.result;
        }
    };

    var markers: [3]u8 = undefined;
    var state = State{
        .constructor = .{ .handle = @ptrCast(&markers[0]) },
        .new_target = .{ .handle = @ptrCast(&markers[1]) },
        .result = .{ .handle = @ptrCast(&markers[2]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isConstructor = Host.isConstructor,
        .isCallable = Host.isCallable,
        .constructWithNewTarget = Host.construct,
    };

    try std.testing.expect(sameValue(state.result, try constructInEnvironment(&adapter, state.constructor, state.new_target, &.{})));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    state.new_target_callable = false;
    try std.testing.expectError(error.TypeError, constructInEnvironment(&adapter, state.constructor, state.new_target, &.{}));
    state.new_target_callable = true;
    state.constructor_constructible = false;
    try std.testing.expectError(error.TypeError, constructInEnvironment(&adapter, state.constructor, state.new_target, &.{}));
}

/// Construct through a `[LegacyFactoryFunction]` while retaining the factory
/// function as NewTarget. The host remains responsible for overload selection,
/// constructor steps, and the interface prototype in the current realm.
pub fn constructLegacyFactory(
    adapter: *const Adapter,
    factory: Value,
    arguments: []const Value,
) Error!Value {
    return constructInEnvironment(adapter, factory, factory, arguments);
}

/// Read the global object of the active binding environment. A primitive
/// result is malformed host data, not an implicit boxed global.
pub fn globalObject(adapter: *const Adapter) Error!Value {
    const get = adapter.getGlobalObject orelse return error.Unsupported;
    const global = try get(adapter.userdata);
    if (!(try isObject(adapter, global))) return error.TypeError;
    return global;
}

/// Read the realm/environment associated with an object while keeping realm
/// identity opaque to the compiler runtime.
pub fn realmOf(adapter: *const Adapter, value: Value) Error!Value {
    const get = adapter.getRealm orelse return error.Unsupported;
    if (!(try isObject(adapter, value))) return error.TypeError;
    const realm = try get(adapter.userdata, value);
    if (!(try isObject(adapter, realm))) return error.TypeError;
    return realm;
}

/// Obtain a realm-local initial object without allowing the runtime-neutral
/// layer to synthesize an engine object. Requiring the associated realm check
/// keeps cross-realm prototypes and constructor identity from being silently
/// mixed by a host adapter.
pub fn initialObject(
    adapter: *const Adapter,
    realm: Value,
    descriptor: InitialObjectDescriptor,
) Error!Value {
    if (!(try isObject(adapter, realm))) return error.TypeError;
    const get = adapter.getInitialObject orelse return error.Unsupported;
    const object = try get(adapter.userdata, realm, descriptor);
    if (!(try isObject(adapter, object))) return error.TypeError;
    const associated_realm = try realmOf(adapter, object);
    if (!sameValue(associated_realm, realm)) return error.TypeError;
    return object;
}

/// Request the namespace object exposed by a realm's global object. Definition
/// of members, constants, and LegacyNamespace aliases remains host-owned.
pub fn namespaceObject(adapter: *const Adapter, realm: Value, identifier: PropertyKey) Error!Value {
    if (identifier.len == 0) return error.TypeError;
    return initialObject(adapter, realm, .{ .kind = .namespace_object, .identifier = identifier });
}

/// Create and populate a namespace object according to WHATWG Web IDL
/// #js-namespaces/#namespace-object. The host performs the actual ordinary
/// object creation and member-definition operations, including class-string,
/// enumerability, and LegacyNamespace interface aliases.
pub fn createNamespaceObject(
    adapter: *const Adapter,
    realm: Value,
    definition: NamespaceDefinition,
) Error!Value {
    if (definition.identifier.len == 0) return error.TypeError;
    // Namespace member definitions are a single binding operation.  Reject
    // duplicate identifiers before obtaining the host object or defining any
    // member, so a malformed partial definition cannot leave observable state
    // behind after the first member was installed.
    for (definition.members, 0..) |member, index| {
        if (member.identifier.len == 0) return error.TypeError;
        for (definition.members[0..index]) |previous| {
            if (std.mem.eql(u8, previous.identifier, member.identifier)) return error.TypeError;
        }
    }
    const object = try namespaceObject(adapter, realm, definition.identifier);
    if (definition.members.len == 0) return object;
    const define = adapter.defineNamespaceMember orelse return error.Unsupported;
    for (definition.members) |member| {
        try define(adapter.userdata, object, member);
    }
    return object;
}

fn initialObjectKind(kind: GlobalPropertyReferenceKind) InitialObjectKind {
    return switch (kind) {
        .interface_object => .interface_object,
        .legacy_factory_function => .legacy_factory_function,
        .legacy_callback_interface_object => .legacy_callback_interface_object,
        .namespace_object => .namespace_object,
    };
}

/// Define the realm's global property references from the JavaScript binding
/// algorithm. The list is intentionally supplied in binding order: sorting
/// requires the compiler's complete interface inheritance graph, while this
/// runtime-neutral package must not invent one from opaque identifiers.
///
/// Each value is obtained through `initialObject`, so a host cannot accidentally
/// install a constructor, callback-interface object, or namespace from another
/// realm. The host callback remains responsible for DefineMethodProperty's
/// attributes, including non-enumerability and replacement behavior.
pub fn defineGlobalPropertyReferences(
    adapter: *const Adapter,
    realm: Value,
    references: []const GlobalPropertyReference,
) Error!void {
    if (!(try isObject(adapter, realm))) return error.TypeError;
    const global = try globalObject(adapter);
    const global_realm = try realmOf(adapter, global);
    if (!sameValue(global_realm, realm)) return error.TypeError;
    const define = adapter.defineGlobalProperty orelse return error.Unsupported;

    for (references, 0..) |reference, index| {
        if (reference.identifier.len == 0) return error.TypeError;
        for (references[0..index]) |previous| {
            if (std.mem.eql(u8, previous.identifier, reference.identifier)) return error.TypeError;
        }
    }

    for (references) |reference| {
        const value = try initialObject(adapter, realm, .{
            .kind = initialObjectKind(reference.kind),
            .identifier = reference.identifier,
        });
        try define(adapter.userdata, global, .{
            .identifier = reference.identifier,
            .kind = reference.kind,
            .value = value,
        });
    }
}

/// Define only the global references exposed in `environment`. The effective
/// exposure is the intersection of the generated construct set and the
/// optional host set; `null` host exposure means that the host imposes no
/// additional restriction. Initial objects are materialized into caller-owned
/// scratch storage before the first global definition, so an under-sized
/// scratch buffer or a hidden reference cannot cause a host definition call.
///
/// This remains an engine-neutral boundary: the host still owns object
/// creation, property attributes, replacement policy, and observable global
/// object behavior.
pub fn defineExposedGlobalPropertyReferences(
    adapter: *const Adapter,
    realm: Value,
    environment: PropertyKey,
    construct_exposure: ExposureSet,
    host_exposure: ?ExposureSet,
    references: []const ExposedGlobalPropertyReference,
    scratch: []GlobalProperty,
) Error!usize {
    if (environment.len == 0) return error.TypeError;
    if (!(try isObject(adapter, realm))) return error.TypeError;
    const global = try globalObject(adapter);
    const global_realm = try realmOf(adapter, global);
    if (!sameValue(global_realm, realm)) return error.TypeError;
    const define = adapter.defineGlobalProperty orelse return error.Unsupported;

    for (references, 0..) |reference, index| {
        if (reference.reference.identifier.len == 0) return error.TypeError;
        for (references[0..index]) |previous| {
            if (std.mem.eql(u8, previous.reference.identifier, reference.reference.identifier)) return error.TypeError;
        }
    }

    var count: usize = 0;
    for (references) |reference| {
        if (!exposureSetContains(construct_exposure, environment)) continue;
        if (host_exposure) |host| if (!exposureSetContains(host, environment)) continue;
        if (!exposureSetContains(reference.exposure, environment)) continue;
        if (count == scratch.len) return error.OutOfMemory;
        const value = try initialObject(adapter, realm, .{
            .kind = initialObjectKind(reference.reference.kind),
            .identifier = reference.reference.identifier,
        });
        scratch[count] = .{
            .identifier = reference.reference.identifier,
            .kind = reference.reference.kind,
            .value = value,
        };
        count += 1;
    }

    for (scratch[0..count]) |property| {
        try define(adapter.userdata, global, property);
    }
    return count;
}

/// Install the interface object for `[LegacyNamespace=Namespace]` on the
/// namespace object in the same realm.  LegacyNamespace explicitly suppresses
/// the global interface property; this helper therefore never calls
/// defineGlobalProperty and always uses the namespace-member contract.
pub fn defineLegacyNamespaceInterface(
    adapter: *const Adapter,
    realm: Value,
    definition: LegacyNamespaceInterface,
) Error!Value {
    if (definition.namespace_identifier.len == 0 or definition.interface_identifier.len == 0) return error.TypeError;
    const kind = switch (definition.interface_kind) {
        .interface_object, .legacy_factory_function => definition.interface_kind,
        .legacy_callback_interface_object, .namespace_object => return error.TypeError,
    };
    const namespace = try namespaceObject(adapter, realm, definition.namespace_identifier);
    const interface_object = try initialObject(adapter, realm, .{
        .kind = initialObjectKind(kind),
        .identifier = definition.interface_identifier,
    });
    const define = adapter.defineNamespaceMember orelse return error.Unsupported;
    try define(adapter.userdata, namespace, .{
        .identifier = definition.interface_identifier,
        .kind = .legacy_interface,
        .value = interface_object,
    });
    return interface_object;
}

test "runtime WHATWG #L10054-L10089 LegacyNamespace installs a realm-local interface member" {
    const State = struct {
        realm: Value,
        namespace: Value,
        interface_object: Value,
        factory: Value,
        defines: usize = 0,
        last_member: ?NamespaceMember = null,
        last_kind: ?InitialObjectKind = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn realm(userdata: *anyopaque, _: Value) Error!Value {
            return state(userdata).realm;
        }
        fn initial(userdata: *anyopaque, _: Value, descriptor: InitialObjectDescriptor) Error!Value {
            const current = state(userdata);
            current.last_kind = descriptor.kind;
            return switch (descriptor.kind) {
                .namespace_object => current.namespace,
                .interface_object => current.interface_object,
                .legacy_factory_function => current.factory,
                .interface_prototype_object => current.interface_object,
                else => error.TypeError,
            };
        }
        fn define(userdata: *anyopaque, object: Value, member: NamespaceMember) Error!void {
            const current = state(userdata);
            if (!sameValue(object, current.namespace)) return error.TypeError;
            current.defines += 1;
            current.last_member = member;
        }
    };

    var markers: [4]u8 = undefined;
    var state = State{
        .realm = .{ .handle = @ptrCast(&markers[0]) },
        .namespace = .{ .handle = @ptrCast(&markers[1]) },
        .interface_object = .{ .handle = @ptrCast(&markers[2]) },
        .factory = .{ .handle = @ptrCast(&markers[3]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .getInitialObject = Host.initial,
        .getRealm = Host.realm,
        .defineNamespaceMember = Host.define,
    };

    const interface_object = try defineLegacyNamespaceInterface(&adapter, state.realm, .{
        .namespace_identifier = "Foo",
        .interface_identifier = "Bar",
    });
    try std.testing.expect(sameValue(state.interface_object, interface_object));
    try std.testing.expectEqual(@as(usize, 1), state.defines);
    try std.testing.expectEqual(InitialObjectKind.interface_object, state.last_kind.?);
    try std.testing.expectEqual(NamespaceMemberKind.legacy_interface, state.last_member.?.kind);
    try std.testing.expectEqualStrings("Bar", state.last_member.?.identifier);
    try std.testing.expect(sameValue(state.interface_object, state.last_member.?.value));

    _ = try defineLegacyNamespaceInterface(&adapter, state.realm, .{
        .namespace_identifier = "Foo",
        .interface_identifier = "LegacyBar",
        .interface_kind = .legacy_factory_function,
    });
    try std.testing.expectEqual(@as(usize, 2), state.defines);
    try std.testing.expectEqual(InitialObjectKind.legacy_factory_function, state.last_kind.?);
    try std.testing.expectError(error.TypeError, defineLegacyNamespaceInterface(&adapter, state.realm, .{
        .namespace_identifier = "Foo",
        .interface_identifier = "CallbackLike",
        .interface_kind = .legacy_callback_interface_object,
    }));

    const members = [_]NamespaceMember{
        .{ .identifier = "first", .kind = .operation, .value = state.interface_object },
        .{ .identifier = "first", .kind = .constant, .value = state.interface_object },
    };
    try std.testing.expectError(error.TypeError, createNamespaceObject(&adapter, state.realm, .{
        .identifier = "Foo",
        .members = &members,
    }));
    try std.testing.expectEqual(@as(usize, 2), state.defines);
    try std.testing.expect(sameValue(state.interface_object, try interfacePrototypeObject(&adapter, state.realm, "Query")));
    try std.testing.expectEqual(InitialObjectKind.interface_prototype_object, state.last_kind.?);
}

test "runtime WHATWG #L12033 #L12676 #L12692 realm-local global references preserve creation order and identity" {
    const State = struct {
        realm: Value,
        other_realm: Value,
        global: Value,
        interface_object: Value,
        factory_function: Value,
        callback_interface: Value,
        namespace_object: Value,
        initial_calls: usize = 0,
        definitions: usize = 0,
        wrong_global_realm: bool = false,
        wrong_initial_realm: bool = false,
        primitive_initial: bool = false,
        seen: [8]GlobalProperty = undefined,
        seen_initial_kinds: [8]InitialObjectKind = undefined,
    };
    const Mock = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const current = state(userdata);
            if (current.primitive_initial and sameValue(value, current.namespace_object)) return .number;
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn global(userdata: *anyopaque) Error!Value {
            return state(userdata).global;
        }
        fn realm(userdata: *anyopaque, value: Value) Error!Value {
            const current = state(userdata);
            if (sameValue(value, current.global) and current.wrong_global_realm) return current.other_realm;
            if (current.wrong_initial_realm and !sameValue(value, current.global)) return current.other_realm;
            return current.realm;
        }
        fn initial(userdata: *anyopaque, _: Value, descriptor: InitialObjectDescriptor) Error!Value {
            const current = state(userdata);
            current.seen_initial_kinds[current.initial_calls] = descriptor.kind;
            current.initial_calls += 1;
            return switch (descriptor.kind) {
                .interface_object => current.interface_object,
                .legacy_factory_function => current.factory_function,
                .legacy_callback_interface_object => current.callback_interface,
                .namespace_object => current.namespace_object,
                else => error.TypeError,
            };
        }
        fn define(userdata: *anyopaque, global_object: Value, property: GlobalProperty) Error!void {
            const current = state(userdata);
            if (!sameValue(global_object, current.global)) return error.TypeError;
            current.seen[current.definitions] = property;
            current.definitions += 1;
        }
    };

    var realm_marker: u8 = 0;
    var other_realm_marker: u8 = 0;
    var global_marker: u8 = 0;
    var interface_marker: u8 = 0;
    var factory_marker: u8 = 0;
    var callback_marker: u8 = 0;
    var namespace_marker: u8 = 0;
    const realm = Value{ .handle = @ptrCast(&realm_marker) };
    const other_realm = Value{ .handle = @ptrCast(&other_realm_marker) };
    var state = State{
        .realm = realm,
        .other_realm = other_realm,
        .global = .{ .handle = @ptrCast(&global_marker) },
        .interface_object = .{ .handle = @ptrCast(&interface_marker) },
        .factory_function = .{ .handle = @ptrCast(&factory_marker) },
        .callback_interface = .{ .handle = @ptrCast(&callback_marker) },
        .namespace_object = .{ .handle = @ptrCast(&namespace_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getGlobalObject = Mock.global,
        .getRealm = Mock.realm,
        .getInitialObject = Mock.initial,
        .defineGlobalProperty = Mock.define,
    };
    const references = [_]GlobalPropertyReference{
        .{ .identifier = "Base", .kind = .interface_object },
        .{ .identifier = "Legacy", .kind = .legacy_factory_function },
        .{ .identifier = "Callbacks", .kind = .legacy_callback_interface_object },
        .{ .identifier = "Namespace", .kind = .namespace_object },
    };

    try defineGlobalPropertyReferences(&adapter, realm, &references);
    try std.testing.expectEqual(@as(usize, 4), state.initial_calls);
    try std.testing.expectEqual(@as(usize, 4), state.definitions);
    try std.testing.expectEqual(InitialObjectKind.interface_object, state.seen_initial_kinds[0]);
    try std.testing.expectEqual(InitialObjectKind.legacy_factory_function, state.seen_initial_kinds[1]);
    try std.testing.expectEqual(InitialObjectKind.legacy_callback_interface_object, state.seen_initial_kinds[2]);
    try std.testing.expectEqual(InitialObjectKind.namespace_object, state.seen_initial_kinds[3]);
    try std.testing.expectEqual(GlobalPropertyReferenceKind.interface_object, state.seen[0].kind);
    try std.testing.expect(sameValue(state.seen[1].value, state.factory_function));
    try std.testing.expectEqualStrings("Namespace", state.seen[3].identifier);

    state.initial_calls = 0;
    state.definitions = 0;
    const exposed_references = [_]ExposedGlobalPropertyReference{
        .{ .reference = .{ .identifier = "Base", .kind = .interface_object }, .exposure = .{ .names = &.{"Window"} } },
        .{ .reference = .{ .identifier = "Legacy", .kind = .legacy_factory_function }, .exposure = .{ .names = &.{"Worker"} } },
        .{ .reference = .{ .identifier = "Callbacks", .kind = .legacy_callback_interface_object }, .exposure = .all },
        .{ .reference = .{ .identifier = "Namespace", .kind = .namespace_object }, .exposure = .{ .names = &.{"Window"} } },
    };
    var exposed_values: [4]GlobalProperty = undefined;
    const exposed_count = try defineExposedGlobalPropertyReferences(
        &adapter,
        realm,
        "Window",
        .all,
        .{ .names = &.{"Window"} },
        &exposed_references,
        exposed_values[0..],
    );
    try std.testing.expectEqual(@as(usize, 3), exposed_count);
    try std.testing.expectEqual(@as(usize, 3), state.initial_calls);
    try std.testing.expectEqual(@as(usize, 3), state.definitions);
    try std.testing.expectEqualStrings("Base", state.seen[0].identifier);
    try std.testing.expectEqualStrings("Callbacks", state.seen[1].identifier);
    try std.testing.expectEqualStrings("Namespace", state.seen[2].identifier);

    state.initial_calls = 0;
    state.definitions = 0;
    var undersized_values: [2]GlobalProperty = undefined;
    try std.testing.expectError(error.OutOfMemory, defineExposedGlobalPropertyReferences(
        &adapter,
        realm,
        "Window",
        .all,
        .{ .names = &.{"Window"} },
        &exposed_references,
        undersized_values[0..],
    ));
    try std.testing.expectEqual(@as(usize, 2), state.initial_calls);
    try std.testing.expectEqual(@as(usize, 0), state.definitions);

    state.initial_calls = 4;
    state.definitions = 4;

    const duplicate_references = [_]GlobalPropertyReference{
        .{ .identifier = "Base", .kind = .interface_object },
        .{ .identifier = "Base", .kind = .namespace_object },
    };
    try std.testing.expectError(error.TypeError, defineGlobalPropertyReferences(&adapter, realm, &duplicate_references));
    try std.testing.expectEqual(@as(usize, 4), state.initial_calls);
    try std.testing.expectEqual(@as(usize, 4), state.definitions);

    state.wrong_global_realm = true;
    try std.testing.expectError(error.TypeError, defineGlobalPropertyReferences(&adapter, realm, &references));
    try std.testing.expectEqual(@as(usize, 4), state.definitions);
    state.wrong_global_realm = false;
    state.wrong_initial_realm = true;
    try std.testing.expectError(error.TypeError, defineGlobalPropertyReferences(&adapter, realm, &references));
    try std.testing.expectEqual(@as(usize, 5), state.initial_calls);
    try std.testing.expectEqual(@as(usize, 4), state.definitions);
    try std.testing.expectError(error.TypeError, defineGlobalPropertyReferences(&adapter, realm, &[_]GlobalPropertyReference{.{ .identifier = "", .kind = .interface_object }}));
    try std.testing.expectError(error.TypeError, namespaceObject(&adapter, realm, ""));
}

/// Request the host-created DOMException prototype. Its Error.prototype parent,
/// ErrorData, and Stack slots are intentionally not represented as fake
/// runtime state in this adapter-neutral package.
pub fn domExceptionPrototype(adapter: *const Adapter, realm: Value) Error!Value {
    return initialObject(adapter, realm, .{ .kind = .dom_exception_prototype, .identifier = "DOMException" });
}

/// Request an interface prototype without requesting an interface object.
/// This is the runtime-neutral path used by `[LegacyNoInterfaceObject]`:
/// callers may expose the prototype to platform objects while deliberately
/// omitting a global constructor/property reference.
pub fn interfacePrototypeObject(adapter: *const Adapter, realm: Value, identifier: PropertyKey) Error!Value {
    if (identifier.len == 0) return error.TypeError;
    return initialObject(adapter, realm, .{ .kind = .interface_prototype_object, .identifier = identifier });
}

/// The default iterator object is obtained through the host's @@iterator
/// protocol. This helper only enforces the object boundary; it does not create
/// an iterator or emulate JavaScript prototype methods.
pub fn defaultIteratorObject(adapter: *const Adapter, value: Value) Error!Value {
    return getIterator(adapter, value);
}

/// Request the shared iterator prototype object for a realm. Its `next`
/// method and intrinsic prototype chain are created by the host.
pub fn iteratorPrototypeObject(adapter: *const Adapter, realm: Value) Error!Value {
    return initialObject(adapter, realm, .{ .kind = .iterator_prototype_object });
}

pub fn toBoolean(adapter: *const Adapter, value: Value) Error!bool {
    const convert = adapter.toBoolean orelse return error.Unsupported;
    return convert(adapter.userdata, value);
}

/// Enumerate own keys through the host's [[OwnPropertyKeys]] operation. The
/// adapter owns JavaScript observability; this helper only forwards the
/// ordered, opaque result and never attempts to emulate a JavaScript object.
pub fn ownPropertyKeys(adapter: *const Adapter, object: Value) Error!OwnPropertyKeys {
    try requireInternalObject(adapter, object);
    const enumerate = adapter.ownPropertyKeys orelse return error.Unsupported;
    var result = try enumerate(adapter.userdata, object);
    errdefer releaseOwnPropertyKeys(adapter, &result);
    if (!validOwnPropertyKeys(result.keys)) return error.TypeError;
    return result;
}

/// Release an own-key result supplied with a host cleanup hook. Clearing the
/// result makes repeated cleanup harmless and prevents a defer path from
/// releasing the same engine-owned storage twice.
pub fn releaseOwnPropertyKeys(adapter: *const Adapter, keys: *OwnPropertyKeys) void {
    const release = keys.release;
    const borrowed_keys = keys.keys;
    keys.* = .{ .keys = &.{} };
    if (release) |cleanup| cleanup(adapter.userdata, borrowed_keys);
}

/// Release a host-owned maplike lookup result at most once. The value remains
/// opaque and is cleared after the host has observed the original descriptor.
pub fn releaseKeyedCollectionLookup(adapter: *const Adapter, lookup: *KeyedCollectionLookup) void {
    const release = lookup.release;
    lookup.release = null;
    if (release) |cleanup| cleanup(adapter.userdata, lookup);
    lookup.* = .{};
}

/// Release an ordered map/set result at most once. The host's order and entry
/// representation are otherwise passed through unchanged.
pub fn releaseKeyedCollectionItems(adapter: *const Adapter, items: *KeyedCollectionItems) void {
    const release = items.release;
    items.release = null;
    if (release) |cleanup| cleanup(adapter.userdata, items.entries);
    items.* = .{
        .kind = .maplike,
        .iteration = .keys,
        .entries = &.{},
        .lifetime = .borrowed,
        .release = null,
    };
}

/// Forward the maplike/setlike size getter. The host supplies the backing
/// store's current size, matching the Web IDL `size` algorithm at the instant
/// of the call.
pub fn keyedCollectionSize(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!usize {
    try requireInternalObject(adapter, object);
    const size = adapter.keyedCollectionSize orelse return error.Unsupported;
    return size(adapter.userdata, kind, object);
}

/// Forward a maplike `get` operation. A setlike lookup is not a map lookup and
/// is therefore explicitly Unsupported rather than silently returning a key.
pub fn keyedCollectionGet(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, key: Value) Error!KeyedCollectionLookup {
    try requireInternalObject(adapter, object);
    if (kind != .maplike) return error.Unsupported;
    const get = adapter.keyedCollectionGet orelse return error.Unsupported;
    var result = try get(adapter.userdata, object, key);
    errdefer releaseKeyedCollectionLookup(adapter, &result);
    if (result.found != (result.value != null)) return error.TypeError;
    return result;
}

/// Forward maplike/setlike membership without applying host equality rules in
/// this layer.
pub fn keyedCollectionHas(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool {
    try requireInternalObject(adapter, object);
    const has = adapter.keyedCollectionHas orelse return error.Unsupported;
    return has(adapter.userdata, kind, object, key);
}

/// Apply the Web IDL maplike `set` operation and return the original opaque
/// receiver, as the generated binding contract requires. Conversion and map
/// insertion semantics remain host responsibilities.
pub fn keyedCollectionSet(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, key: Value, value: Value) Error!Value {
    try requireInternalObject(adapter, object);
    if (kind != .maplike) return error.Unsupported;
    const set = adapter.keyedCollectionSet orelse return error.Unsupported;
    try set(adapter.userdata, object, key, value);
    return object;
}

/// Apply the Web IDL setlike `add` operation and return the original opaque
/// receiver. A maplike collection has no implicit `add` operation.
pub fn keyedCollectionAdd(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, value: Value) Error!Value {
    try requireInternalObject(adapter, object);
    if (kind != .setlike) return error.Unsupported;
    const add = adapter.keyedCollectionAdd orelse return error.Unsupported;
    try add(adapter.userdata, object, value);
    return object;
}

pub fn keyedCollectionDelete(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool {
    try requireInternalObject(adapter, object);
    const delete = adapter.keyedCollectionDelete orelse return error.Unsupported;
    return delete(adapter.userdata, kind, object, key);
}

pub fn keyedCollectionClear(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!void {
    try requireInternalObject(adapter, object);
    const clear = adapter.keyedCollectionClear orelse return error.Unsupported;
    return clear(adapter.userdata, kind, object);
}

/// Return host-owned entries in the requested Web IDL iteration kind. The
/// host must preserve insertion order and the requested key/value shape; a
/// malformed descriptor is cleaned up before TypeError is reported.
pub fn keyedCollectionItems(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
    try requireInternalObject(adapter, object);
    const items = adapter.keyedCollectionItems orelse return error.Unsupported;
    var result = try items(adapter.userdata, kind, object, iteration);
    errdefer releaseKeyedCollectionItems(adapter, &result);
    if (result.kind != kind or result.iteration != iteration or !(try validCollectionItems(adapter, result.kind, result.iteration, result.entries))) return error.TypeError;
    return result;
}

/// Typed helpers for the methods synthesized by Web IDL maplike/setlike
/// declarations. Keeping these wrappers separate from the host callback makes
/// generated bindings unable to accidentally request the wrong iteration
/// shape while retaining host-owned ordering and lifetime.
pub fn keyedCollectionKeys(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!KeyedCollectionItems {
    return keyedCollectionItemsMethod(adapter, kind, object, .keys, .keys);
}

pub fn keyedCollectionValues(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!KeyedCollectionItems {
    return keyedCollectionItemsMethod(adapter, kind, object, .values, .values);
}

pub fn keyedCollectionEntries(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!KeyedCollectionItems {
    return keyedCollectionItemsMethod(adapter, kind, object, .entries, .entries);
}

/// Web IDL's synthesized `@@iterator` is an entries iterator for maplike
/// collections and a values iterator for setlike collections.
pub fn keyedCollectionIterator(adapter: *const Adapter, kind: KeyedCollectionKind, object: Value) Error!KeyedCollectionItems {
    const iteration: KeyedCollectionIteration = if (kind == .maplike) .entries else .values;
    return keyedCollectionItemsMethod(adapter, kind, object, .iterator, iteration);
}

fn keyedCollectionItemsMethod(
    adapter: *const Adapter,
    kind: KeyedCollectionKind,
    object: Value,
    method: KeyedCollectionMethod,
    iteration: KeyedCollectionIteration,
) Error!KeyedCollectionItems {
    if (adapter.keyedCollectionItems != null) return keyedCollectionItems(adapter, kind, object, iteration);

    var result = try keyedCollectionDispatch(adapter, kind, object, method, .{});
    switch (result) {
        .items => |items| {
            if (items.kind != kind or items.iteration != iteration or !(try validCollectionItems(adapter, items.kind, items.iteration, items.entries))) {
                releaseKeyedCollectionMethodResult(adapter, &result);
                return error.TypeError;
            }
            result = .undefined;
            return items;
        },
        else => {
            releaseKeyedCollectionMethodResult(adapter, &result);
            return error.TypeError;
        },
    }
}

/// Invoke the host-owned maplike/setlike `forEach` algorithm with its exact
/// callback and this-value. Callback invocation, mutation visibility and
/// exception propagation remain host semantics; only the declared undefined
/// result shape is accepted here.
pub fn keyedCollectionForEach(
    adapter: *const Adapter,
    kind: KeyedCollectionKind,
    object: Value,
    callback: Value,
    this_value: ?Value,
) Error!void {
    try requireInternalObject(adapter, object);
    if (adapter.keyedCollectionForEach) |for_each| {
        if (!(try isCallable(adapter, callback))) return error.TypeError;
        try for_each(adapter.userdata, kind, object, callback, this_value);
        return;
    }
    var result = try keyedCollectionDispatch(adapter, kind, object, .for_each, .{
        .callback = callback,
        .this_value = this_value,
    });
    defer releaseKeyedCollectionMethodResult(adapter, &result);
}

fn sameValue(left: Value, right: Value) bool {
    return @intFromPtr(left.handle) == @intFromPtr(right.handle);
}

fn samePropertyKey(left: OwnPropertyKey, right: OwnPropertyKey) bool {
    return switch (left) {
        .string => |left_name| switch (right) {
            .string => |right_name| std.mem.eql(u8, left_name, right_name),
            .symbol => false,
        },
        .symbol => |left_symbol| switch (right) {
            .string => false,
            .symbol => |right_symbol| sameValue(left_symbol, right_symbol),
        },
    };
}

/// ECMAScript's [[OwnPropertyKeys]] result is an ordered list, but duplicate
/// keys are never valid. The host remains responsible for the order and for
/// symbol identity; rejecting duplicates here prevents malformed host data
/// from escaping into generated binding code without inventing a key table.
fn validOwnPropertyKeys(keys: []const OwnPropertyKey) bool {
    for (keys, 0..) |key, index| {
        for (keys[0..index]) |previous| if (samePropertyKey(previous, key)) return false;
    }
    return true;
}

fn validLegacyOwnPropertyKeys(keys: []const OwnPropertyKey) bool {
    if (!validOwnPropertyKeys(keys)) return false;
    var saw_symbol = false;
    var saw_non_index_string = false;
    var previous_index: u32 = 0;
    var have_previous_index = false;
    for (keys) |key| {
        switch (key) {
            .string => {
                if (saw_symbol) return false;
                if (legacyArrayIndexValue(key)) |index| {
                    // Legacy indexed properties are emitted before named
                    // properties and in ascending order. Sparse indices are
                    // valid; only their relative order is constrained here.
                    if (saw_non_index_string) return false;
                    if (have_previous_index and index <= previous_index) return false;
                    previous_index = index;
                    have_previous_index = true;
                } else {
                    saw_non_index_string = true;
                }
            },
            .symbol => saw_symbol = true,
        }
    }
    return true;
}

/// Observable-array `ownKeys` must expose the dense backing-list indices first
/// and in ascending order. The host still owns the backing list and any
/// ordinary target keys; this check only enforces the invariant that is
/// observable at the proxy boundary. Once a non-index key is present, a later
/// index would violate the array target's own-key ordering.
fn validObservableArrayOwnPropertyKeys(keys: []const OwnPropertyKey) bool {
    var expected_index: u32 = 0;
    var saw_non_index = false;
    for (keys) |key| {
        if (legacyArrayIndexValue(key)) |index| {
            if (saw_non_index or index != expected_index) return false;
            expected_index += 1;
        } else {
            saw_non_index = true;
        }
    }
    return true;
}

/// Validate the fixed descriptor shapes exposed by an observable array's
/// target. The host still supplies the value and backing-list length; this
/// layer enforces only the non-configurable `length` descriptor and the
/// writable/enumerable/configurable data descriptors for dense indices.
fn validateObservableArrayDescriptor(key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!void {
    const kind = switch (key) {
        .string => |name| if (std.mem.eql(u8, name, "length")) @as(u8, 1) else if (isLegacyArrayIndex(key)) @as(u8, 2) else @as(u8, 0),
        .symbol => @as(u8, 0),
    };
    if (kind == 0) return;
    if (descriptor.getter != null or descriptor.setter != null or descriptor.value == null) return error.TypeError;
    if (kind == 1) {
        if (descriptor.configurable != false or descriptor.enumerable != false or descriptor.writable != true) return error.TypeError;
    } else if (descriptor.configurable != true or descriptor.enumerable != true or descriptor.writable != true) {
        return error.TypeError;
    }
}

fn validCollectionItems(adapter: *const Adapter, kind: KeyedCollectionKind, iteration: KeyedCollectionIteration, entries: []const KeyedCollectionEntry) Error!bool {
    _ = iteration;
    if (kind == .setlike) {
        // KeyedCollectionItems carries both fields for every iteration shape.
        // A setlike collection has no distinct key/value pair: its entries
        // algorithm yields [value, value], and keys/values are projections of
        // that same host value. Prefer the host's SameValueZero operation so
        // opaque handles are not mistaken for JavaScript value identity.
        for (entries) |entry| {
            const equal = if (adapter.keyedCollectionSameValueZero) |same_value_zero|
                try same_value_zero(adapter.userdata, entry.key, entry.value)
            else
                sameValue(entry.key, entry.value);
            if (!equal) return false;
        }
    }
    return true;
}

fn collectionMethodAllowed(kind: KeyedCollectionKind, method: KeyedCollectionMethod) bool {
    return switch (method) {
        .size, .keys, .values, .entries, .iterator, .for_each => true,
        .get, .set => kind == .maplike,
        .add => kind == .setlike,
        .has, .delete, .clear => true,
    };
}

fn collectionMethodArgumentsValid(method: KeyedCollectionMethod, arguments: KeyedCollectionMethodArguments) bool {
    return switch (method) {
        .size, .clear, .keys, .values, .entries, .iterator => arguments.key == null and arguments.value == null and arguments.callback == null and arguments.this_value == null,
        .get, .has, .delete => arguments.key != null and arguments.value == null and arguments.callback == null and arguments.this_value == null,
        .set => arguments.key != null and arguments.value != null and arguments.callback == null and arguments.this_value == null,
        .add => arguments.key == null and arguments.value != null and arguments.callback == null and arguments.this_value == null,
        .for_each => arguments.key == null and arguments.value == null and arguments.callback != null,
    };
}

/// Release nested host-owned results returned by unified collection dispatch.
/// Scalar dispatch results are opaque and need no cleanup in this layer.
pub fn releaseKeyedCollectionMethodResult(adapter: *const Adapter, result: *KeyedCollectionMethodResult) void {
    switch (result.*) {
        .lookup => |*lookup| releaseKeyedCollectionLookup(adapter, lookup),
        .items => |*items| releaseKeyedCollectionItems(adapter, items),
        else => {},
    }
    result.* = .undefined;
}

/// Adapt the individual typed collection capabilities to the unified method
/// table. This keeps hosts that expose the precise callbacks from having to
/// implement a second, semantically equivalent dispatcher. `forEach` remains
/// explicitly unsupported here because callback invocation and mutation
/// visibility are host operations, not a safe composition of the other hooks.
fn dispatchTypedCollection(
    adapter: *const Adapter,
    kind: KeyedCollectionKind,
    object: Value,
    method: KeyedCollectionMethod,
    arguments: KeyedCollectionMethodArguments,
) Error!KeyedCollectionMethodResult {
    return switch (method) {
        .size => .{ .size = try keyedCollectionSize(adapter, kind, object) },
        .get => .{ .lookup = try keyedCollectionGet(adapter, kind, object, arguments.key.?) },
        .has => .{ .boolean = try keyedCollectionHas(adapter, kind, object, arguments.key.?) },
        .set => .{ .receiver = try keyedCollectionSet(adapter, kind, object, arguments.key.?, arguments.value.?) },
        .add => .{ .receiver = try keyedCollectionAdd(adapter, kind, object, arguments.value.?) },
        .delete => .{ .boolean = try keyedCollectionDelete(adapter, kind, object, arguments.key.?) },
        .clear => blk: {
            try keyedCollectionClear(adapter, kind, object);
            break :blk .undefined;
        },
        .keys => .{ .items = try keyedCollectionItems(adapter, kind, object, .keys) },
        .values => .{ .items = try keyedCollectionItems(adapter, kind, object, .values) },
        .entries => .{ .items = try keyedCollectionItems(adapter, kind, object, .entries) },
        .iterator => .{ .items = try keyedCollectionItems(adapter, kind, object, if (kind == .maplike) .entries else .values) },
        .for_each => blk: {
            const for_each = adapter.keyedCollectionForEach orelse return error.Unsupported;
            try for_each(adapter.userdata, kind, object, arguments.callback.?, arguments.this_value);
            break :blk .undefined;
        },
    };
}

/// Dispatch one synthesized maplike/setlike method. The adapter owns all
/// conversion, callback invocation, iteration and exception behavior. This
/// layer validates method/kind/argument/result shape and cleans malformed
/// host-owned results before returning TypeError.
pub fn keyedCollectionDispatch(
    adapter: *const Adapter,
    kind: KeyedCollectionKind,
    object: Value,
    method: KeyedCollectionMethod,
    arguments: KeyedCollectionMethodArguments,
) Error!KeyedCollectionMethodResult {
    try requireInternalObject(adapter, object);
    if (!collectionMethodAllowed(kind, method)) return error.Unsupported;
    if (!collectionMethodArgumentsValid(method, arguments)) return error.TypeError;
    if (method == .for_each) {
        if (!(try isCallable(adapter, arguments.callback.?))) return error.TypeError;
    }
    var result = if (adapter.keyedCollectionDispatch) |dispatch| blk: {
        // A host may expose a dispatcher for a subset of generated methods
        // while retaining the typed callbacks for the rest.  Unsupported is
        // the capability-negotiation result, so fall back only for that
        // result; exceptions raised by the host must remain observable.
        break :blk dispatch(adapter.userdata, kind, object, method, arguments) catch |err| switch (err) {
            error.Unsupported => try dispatchTypedCollection(adapter, kind, object, method, arguments),
            else => return err,
        };
    } else try dispatchTypedCollection(adapter, kind, object, method, arguments);
    errdefer releaseKeyedCollectionMethodResult(adapter, &result);

    switch (method) {
        .size => switch (result) {
            .size => {},
            else => return error.TypeError,
        },
        .get => switch (result) {
            .lookup => |lookup| if (lookup.found != (lookup.value != null)) return error.TypeError,
            else => return error.TypeError,
        },
        .has, .delete => switch (result) {
            .boolean => {},
            else => return error.TypeError,
        },
        .set, .add => switch (result) {
            .receiver => |receiver| if (!sameValue(receiver, object)) return error.TypeError,
            else => return error.TypeError,
        },
        .clear, .for_each => switch (result) {
            .undefined => {},
            else => return error.TypeError,
        },
        .keys, .values, .entries, .iterator => switch (result) {
            .items => |items| {
                const expected = switch (method) {
                    .keys => KeyedCollectionIteration.keys,
                    .values => KeyedCollectionIteration.values,
                    .entries => KeyedCollectionIteration.entries,
                    .iterator => if (kind == .maplike) KeyedCollectionIteration.entries else KeyedCollectionIteration.values,
                    else => unreachable,
                };
                if (items.kind != kind or items.iteration != expected or !(try validCollectionItems(adapter, items.kind, items.iteration, items.entries))) return error.TypeError;
            },
            else => return error.TypeError,
        },
    }
    return result;
}

/// Release nested host-owned values returned by an observable-array trap.
pub fn releaseObservableArrayTrapResult(adapter: *const Adapter, result: *ObservableArrayTrapResult) void {
    switch (result.*) {
        .property => |*property| releasePropertyResult(adapter, property),
        .descriptor => |*descriptor| releasePropertyDescriptorResult(adapter, descriptor),
        .keys => |*keys| releaseOwnPropertyKeys(adapter, keys),
        .boolean => {},
    }
    result.* = .{ .boolean = false };
}

fn observableArrayTrapArgumentsValid(trap: ObservableArrayTrap, arguments: ObservableArrayTrapArguments) bool {
    return switch (trap) {
        .get, .delete_property, .get_own_property_descriptor, .has => arguments.key != null and arguments.value == null and arguments.descriptor == null,
        .set => arguments.key != null and arguments.value != null and arguments.descriptor == null,
        .define_property => arguments.key != null and arguments.value == null and arguments.descriptor != null,
        .own_keys, .prevent_extensions => arguments.key == null and arguments.value == null and arguments.descriptor == null,
    };
}

/// Dispatch an observable-array proxy trap while validating the result shape
/// and releasing malformed host-owned values. The host remains responsible
/// for running the underlying ordinary/proxy algorithm and for any exception.
pub fn observableArrayDispatch(
    adapter: *const Adapter,
    object: Value,
    trap: ObservableArrayTrap,
    arguments: ObservableArrayTrapArguments,
) Error!ObservableArrayTrapResult {
    try requireInternalObject(adapter, object);
    if (!observableArrayTrapArgumentsValid(trap, arguments)) return error.TypeError;
    const dispatch = adapter.observableArrayDispatch orelse return error.Unsupported;
    var result = try dispatch(adapter.userdata, object, trap, arguments);
    errdefer releaseObservableArrayTrapResult(adapter, &result);

    switch (trap) {
        .get => switch (result) {
            .property => {},
            else => return error.TypeError,
        },
        .set, .delete_property, .define_property, .has => switch (result) {
            .boolean => {},
            else => return error.TypeError,
        },
        .prevent_extensions => switch (result) {
            .boolean => result = .{ .boolean = false },
            else => return error.TypeError,
        },
        .get_own_property_descriptor => switch (result) {
            .descriptor => |descriptor| {
                if (descriptor.found != (descriptor.descriptor != null)) return error.TypeError;
                if (descriptor.descriptor) |value| {
                    try validatePropertyDescriptor(adapter, value);
                    try validateObservableArrayDescriptor(arguments.key.?, value);
                }
            },
            else => return error.TypeError,
        },
        .own_keys => switch (result) {
            .keys => |keys| if (!validOwnPropertyKeys(keys.keys) or !validObservableArrayOwnPropertyKeys(keys.keys)) return error.TypeError,
            else => return error.TypeError,
        },
    }
    return result;
}

fn observableArrayBooleanTrap(
    adapter: *const Adapter,
    object: Value,
    trap: ObservableArrayTrap,
    arguments: ObservableArrayTrapArguments,
) Error!bool {
    var result = try observableArrayDispatch(adapter, object, trap, arguments);
    switch (result) {
        .boolean => |value| {
            result = .{ .boolean = false };
            return value;
        },
        else => {
            releaseObservableArrayTrapResult(adapter, &result);
            return error.TypeError;
        },
    }
}

pub fn observableArrayGet(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyResult {
    var result = try observableArrayDispatch(adapter, object, .get, .{ .key = key });
    switch (result) {
        .property => |property| {
            result = .{ .boolean = false };
            return property;
        },
        else => {
            releaseObservableArrayTrapResult(adapter, &result);
            return error.TypeError;
        },
    }
}

pub fn observableArraySet(adapter: *const Adapter, object: Value, key: OwnPropertyKey, value: Value) Error!bool {
    return observableArrayBooleanTrap(adapter, object, .set, .{ .key = key, .value = value });
}

pub fn observableArrayDeleteProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!bool {
    try requireInternalObject(adapter, object);
    // The proxy target's length property is non-configurable. The observable
    // array algorithm therefore rejects deletion before consulting host code.
    if (switch (key) {
        .string => |name| std.mem.eql(u8, name, "length"),
        .symbol => false,
    }) return false;
    return observableArrayBooleanTrap(adapter, object, .delete_property, .{ .key = key });
}

pub fn observableArrayDefineProperty(adapter: *const Adapter, object: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool {
    try requireInternalObject(adapter, object);
    // Indexed and `length` properties have fixed data-descriptor invariants
    // in the observable-array exotic object. These checks are deliberately
    // local: the host still performs conversion and backing-list mutation.
    const special = switch (key) {
        .string => |name| if (std.mem.eql(u8, name, "length")) @as(u8, 1) else if (isLegacyArrayIndex(key)) @as(u8, 2) else @as(u8, 0),
        .symbol => @as(u8, 0),
    };
    if (special != 0) {
        // IsAccessorDescriptor returns true when either accessor field is
        // present; the Web IDL trap returns false without invoking the host.
        if (descriptor.getter != null or descriptor.setter != null) return false;
        if (special == 1) {
            if (descriptor.configurable == true or descriptor.enumerable == true or descriptor.writable == false) return false;
        } else {
            if (descriptor.configurable == false or descriptor.enumerable == false or descriptor.writable == false) return false;
        }
        // A descriptor with no value leaves the backing list unchanged and is
        // accepted by the observable-array trap without a host mutation call.
        if (descriptor.value == null) return true;
    }
    try validatePropertyDescriptor(adapter, descriptor);
    return observableArrayBooleanTrap(adapter, object, .define_property, .{ .key = key, .descriptor = descriptor });
}

pub fn observableArrayGetOwnPropertyDescriptor(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult {
    var result = try observableArrayDispatch(adapter, object, .get_own_property_descriptor, .{ .key = key });
    switch (result) {
        .descriptor => |descriptor| {
            result = .{ .boolean = false };
            return descriptor;
        },
        else => {
            releaseObservableArrayTrapResult(adapter, &result);
            return error.TypeError;
        },
    }
}

pub fn observableArrayHas(adapter: *const Adapter, object: Value, key: OwnPropertyKey) Error!bool {
    return observableArrayBooleanTrap(adapter, object, .has, .{ .key = key });
}

pub fn observableArrayOwnPropertyKeys(adapter: *const Adapter, object: Value) Error!OwnPropertyKeys {
    var result = try observableArrayDispatch(adapter, object, .own_keys, .{});
    switch (result) {
        .keys => |keys| {
            result = .{ .boolean = false };
            return keys;
        },
        else => {
            releaseObservableArrayTrapResult(adapter, &result);
            return error.TypeError;
        },
    }
}

pub fn observableArrayPreventExtensions(adapter: *const Adapter, object: Value) Error!bool {
    // WHATWG's observable-array exotic object deliberately remains
    // extensible: the preventExtensions trap must fail unconditionally.
    // Keep the host call for trap observation/exception propagation, but do
    // not let its boolean result violate that invariant.
    var result = try observableArrayDispatch(adapter, object, .prevent_extensions, .{});
    switch (result) {
        .boolean => {
            result = .{ .boolean = false };
            return false;
        },
        else => {
            releaseObservableArrayTrapResult(adapter, &result);
            return error.TypeError;
        },
    }
}

/// Check the bounded invariants of a host-provided byte range. Detached
/// sources intentionally remain representable, but cannot expose bytes. An
/// ArrayBuffer has no view offset; an ArrayBufferView may have one even when
/// its current byte length is zero.
pub fn validateBufferSource(source: BufferSource) Error!void {
    if (source.detached) {
        if (source.bytes.len != 0 or source.byte_length != 0) return error.TypeError;
        return;
    }
    if (source.bytes.len != source.byte_length) return error.TypeError;
    if (source.kind == .array_buffer and source.byte_offset != 0) return error.TypeError;
    if (source.byte_offset > std.math.maxInt(usize) - source.byte_length) return error.TypeError;
}

/// Convert through the host's bounded BufferSource capability without
/// guessing whether an opaque value is an ArrayBuffer or a view. A malformed
/// result is released before its error is returned; a valid result remains
/// owned by the caller until `releaseBufferSource` is called.
pub fn toBufferSource(adapter: *const Adapter, value: Value) Error!BufferSource {
    const convert = adapter.bufferSource orelse return error.Unsupported;
    var source = try convert(adapter.userdata, value);
    errdefer releaseBufferSource(adapter, &source);
    try validateBufferSource(source);
    return source;
}

/// Release a host-provided BufferSource at most once and clear the descriptor
/// so deferred cleanup cannot release the same backing store twice.
pub fn releaseBufferSource(adapter: *const Adapter, source: *BufferSource) void {
    const release = source.release;
    source.release = null;
    if (release) |cleanup| cleanup(adapter.userdata, source);
    source.* = .{
        .kind = .array_buffer,
        .bytes = &.{},
        .byte_offset = 0,
        .byte_length = 0,
        .lifetime = .borrowed,
        .detached = true,
        .shared = false,
        .resizable = false,
        .release = null,
    };
}

/// Release a host-provided Promise resolution at most once. The descriptor is
/// invalidated before host cleanup, while the callback receives an immutable
/// snapshot of the original promise and lifetime.
pub fn releasePromiseResolution(adapter: *const Adapter, resolution: *PromiseResolution) void {
    const release = resolution.release;
    var snapshot = resolution.*;
    snapshot.release = null;
    resolution.* = .{ .promise = undefined, .lifetime = .borrowed, .release = null };
    if (release) |cleanup| cleanup(adapter.userdata, &snapshot);
}

/// Release the host-owned portion of a generated binding result.  Immediate
/// values are opaque handles and have no runtime-neutral cleanup; Promise
/// results retain the ordinary one-shot PromiseResolution cleanup contract.
pub fn releaseBindingCallResult(adapter: *const Adapter, result: *BindingCallResult) void {
    switch (result.*) {
        .value => {},
        .promise => |*resolution| releasePromiseResolution(adapter, resolution),
    }
    result.* = .{ .value = undefined };
}

/// Resolve an arbitrary value through the host's native Promise capability.
/// In particular, thenable property access and reaction scheduling belong to
/// the host, not to this runtime-neutral layer.
pub fn resolvePromise(adapter: *const Adapter, value: Value) Error!PromiseResolution {
    const resolve = adapter.promiseResolve orelse return error.Unsupported;
    var resolution = try resolve(adapter.userdata, value);
    errdefer releasePromiseResolution(adapter, &resolution);
    try validatePromiseResolution(adapter, resolution);
    return resolution;
}

/// Create an initially unsettled Promise capability in a realm. This is the
/// engine-neutral counterpart of Web IDL's NewPromiseCapability(%Promise%).
/// No task, reaction, or implicit settlement is created here.
pub fn createPromise(adapter: *const Adapter, realm: Value) Error!PromiseCapability {
    const create = adapter.promiseCreate orelse return error.Unsupported;
    if (!(try isObject(adapter, realm))) return error.TypeError;
    var resolution = try create(adapter.userdata, realm);
    errdefer releasePromiseResolution(adapter, &resolution);
    try validatePromiseResolution(adapter, resolution);
    return .{ .adapter = adapter, .resolution = resolution };
}

/// Settle a Promise created by `createPromise`. The host owns PromiseResolve /
/// PromiseReject semantics and reaction scheduling; this function only checks
/// that the target is an object and forwards the exact value or reason.
pub fn settlePromise(
    adapter: *const Adapter,
    promise: Value,
    state: PromiseState,
    value: Value,
) Error!void {
    if (!(try isObject(adapter, promise))) return error.TypeError;
    const settle = adapter.promiseSettle orelse return error.Unsupported;
    return settle(adapter.userdata, promise, state, value);
}

/// Promise capabilities are object-valued by definition. Keeping this check
/// at the adapter boundary prevents malformed host handles from escaping into
/// generated code while thenable adoption and scheduling remain host-owned.
fn validatePromiseResolution(adapter: *const Adapter, resolution: PromiseResolution) Error!void {
    if (!(try isObject(adapter, resolution.promise))) return error.TypeError;
}

/// Release a Promise reaction registration at most once and close its observer
/// before the host registration is dropped.
pub fn releasePromiseObservation(adapter: *const Adapter, registration: *PromiseObservationRegistration) void {
    const observer = registration.observer;
    const release = registration.release;
    const token = registration.token;
    registration.observer = null;
    registration.release = null;
    registration.token = null;
    registration.lifetime = .borrowed;
    if (observer) |pending| pending.cancel();
    if (release) |cleanup| cleanup(adapter.userdata, token);
}

/// Register a one-shot reaction on a host-resolved Promise. The host controls
/// whether delivery is immediate or queued, and any host exception returned by
/// registration can be paired with `observeException` without retrying it.
pub fn observePromise(adapter: *const Adapter, promise: Value, observer: *PromiseObserver) Error!PromiseObservationRegistration {
    const observe = adapter.promiseObserve orelse return error.Unsupported;
    if (!(try isObject(adapter, promise))) return error.TypeError;
    if (observer.adapter != adapter or !observer.active or observer.registered or observer.delivered) return error.TypeError;
    observer.registered = true;
    var registration = observe(adapter.userdata, promise, observer) catch |err| {
        if (!observer.delivered) observer.registered = false;
        return err;
    };
    if (registration.observer) |registered_observer| {
        if (registered_observer != observer) {
            // The host returned a registration for a different observer. Do
            // release its token, but never cancel the foreign observer: it is
            // not owned by this registration and may still be live elsewhere.
            const release = registration.release;
            const token = registration.token;
            registration.release = null;
            registration.token = null;
            registration.observer = null;
            if (release) |cleanup| cleanup(adapter.userdata, token);
            if (!observer.delivered) observer.registered = false;
            return error.TypeError;
        }
    }
    if (registration.observer == null) registration.observer = observer;
    return registration;
}

/// Release a delivered settlement. `PromiseObserver.deliver` calls this after
/// its callback returns, so a callback can only retain the opaque value when
/// the host declares a lifetime that supports retention. The live descriptor
/// is invalidated before host cleanup to make re-entrant release harmless.
pub fn releasePromiseSettlement(adapter: *const Adapter, settlement: *PromiseSettlement) void {
    const release = settlement.release;
    var snapshot = settlement.*;
    snapshot.release = null;
    settlement.* = .{ .state = .fulfilled, .value = undefined, .lifetime = .borrowed, .release = null };
    if (release) |cleanup| cleanup(adapter.userdata, &snapshot);
}

pub fn getIterator(adapter: *const Adapter, value: Value) Error!Value {
    const get = adapter.getIterator orelse return error.Unsupported;
    const iterator = try get(adapter.userdata, value);
    if (!(try isObject(adapter, iterator))) return error.TypeError;
    return iterator;
}

pub fn iteratorNext(adapter: *const Adapter, iterator: Value) Error!IteratorStep {
    try requireInternalObject(adapter, iterator);
    const next = adapter.iteratorNext orelse return error.Unsupported;
    return next(adapter.userdata, iterator);
}

/// Invoke an iterator's `next` property through ordinary property semantics.
/// The host decodes the returned object into an engine-neutral step only after
/// this layer has enforced the object result boundary. Missing property,
/// callability, decoding, and engine-owned object behavior are not emulated;
/// absent adapter capabilities remain explicit `Unsupported` errors.
pub fn iteratorNextProperty(adapter: *const Adapter, iterator: Value) Error!IteratorStep {
    try requireInternalObject(adapter, iterator);
    var method = try getProperty(adapter, iterator, .{ .string = "next" });
    defer releasePropertyResult(adapter, &method);
    if (!(try isCallable(adapter, method.value))) return error.TypeError;
    const result = try invoke(adapter, method.value, iterator, &.{});
    if (!(try isObject(adapter, result))) return error.TypeError;
    const decode = adapter.decodeIteratorStep orelse return error.Unsupported;
    return decode(adapter.userdata, result);
}

/// Invoke an iterator's `return` property for IteratorClose. An absent
/// `return` method is the successful `no_return` case; a present non-callable
/// method is a TypeError, and a non-object return result is malformed host
/// data. Abrupt completion is carried for the host's observable policy while
/// any host exception is returned unchanged to the caller.
pub fn iteratorCloseProperty(
    adapter: *const Adapter,
    iterator: Value,
    completion: IteratorCompletion,
) Error!IteratorCloseResult {
    try requireInternalObject(adapter, iterator);
    _ = completion;
    var method = try getProperty(adapter, iterator, .{ .string = "return" });
    defer releasePropertyResult(adapter, &method);
    const method_kind = try adapter.typeOf(adapter.userdata, method.value);
    if (method_kind == .undefined or method_kind == .null) return .no_return;
    if (!(try isCallable(adapter, method.value))) return error.TypeError;
    const result = try invoke(adapter, method.value, iterator, &.{});
    if (!(try isObject(adapter, result))) return error.TypeError;
    return .closed;
}

pub fn iteratorClose(adapter: *const Adapter, iterator: Value) Error!void {
    _ = try iteratorCloseResult(adapter, iterator, .normal);
}

/// Close an iterator while preserving the distinction between a missing
/// `return` method and an unavailable adapter operation. This mirrors the
/// engine-neutral part of Web IDL's IteratorClose contract: a missing return
/// method is success, while an adapter that cannot perform close is explicit
/// `Unsupported`.
pub fn iteratorCloseResult(adapter: *const Adapter, iterator: Value, completion: IteratorCompletion) Error!IteratorCloseResult {
    try requireInternalObject(adapter, iterator);
    if (adapter.iteratorCloseResult) |close| {
        return close(adapter.userdata, iterator, completion);
    }
    if (adapter.iteratorClose) |close| {
        try close(adapter.userdata, iterator);
        return .closed;
    }
    return error.Unsupported;
}

/// Run close for a completion and preserve the original abrupt error. A close
/// error replaces a normal completion, but does not replace an already
/// abrupt completion. Missing adapter support remains visible as
/// `Unsupported`, because it is not equivalent to a JavaScript iterator with
/// no `return` method.
pub fn iteratorClosePreserving(comptime T: type, adapter: *const Adapter, iterator: Value, completion: Error!T) Error!T {
    const value = completion catch |original| {
        _ = iteratorCloseResult(adapter, iterator, .abrupt) catch |close_error| {
            if (close_error == error.Unsupported) return error.Unsupported;
            return original;
        };
        return original;
    };
    _ = try iteratorCloseResult(adapter, iterator, .normal);
    return value;
}

/// Acquire an async iterator through the host's async-iteration protocol.
/// Returning an opaque iterator handle keeps @@asyncIterator lookup and
/// method-call semantics in the host, where JavaScript observability belongs.
pub fn getAsyncIterator(adapter: *const Adapter, value: Value) Error!Value {
    const get = adapter.getAsyncIterator orelse return error.Unsupported;
    const iterator = try get(adapter.userdata, value);
    if (!(try isObject(adapter, iterator))) return error.TypeError;
    return iterator;
}

/// Create the runtime-neutral state carried by a default asynchronous
/// iterator. The host still creates the actual JavaScript iterator object and
/// promises; this state records only the Web IDL internal values.
pub fn createDefaultAsyncIteratorState(
    adapter: *const Adapter,
    target: Value,
    kind: AsyncIteratorKind,
) Error!DefaultAsyncIteratorState {
    try requireInternalObject(adapter, target);
    return .{ .target = target, .kind = kind };
}

/// Execute the shared preflight portion of a generated asynchronous iterable
/// method and return the state used by the host-created default iterator.
/// WHATWG's method steps perform ToObject, a security check for platform
/// objects, and an interface-membership check before argument conversion and
/// iterator initialization. This helper makes those ordering constraints
/// explicit without inventing a JavaScript object or job queue.
pub fn prepareDefaultAsyncIteratorMethod(
    adapter: *const Adapter,
    js_value: Value,
    descriptor: AsyncIteratorMethodDescriptor,
) Error!DefaultAsyncIteratorState {
    if (descriptor.interface_identifier.len == 0 or descriptor.method_identifier.len == 0) return error.TypeError;
    const target = try implementationCheck(
        adapter,
        js_value,
        descriptor.interface_identifier,
        descriptor.method_identifier,
        .method,
    );
    return createDefaultAsyncIteratorState(adapter, target, descriptor.kind);
}

/// Run the shared generated-method preflight and ask the host to materialize
/// the default async iterator object. This is the narrow integration point
/// between the engine-neutral Web IDL algorithm and an engine's object
/// creation machinery: no object is requested until ToObject, security, and
/// interface-membership checks have all succeeded.
///
/// If the host exposes realm inspection, the returned iterator must belong to
/// the same realm as the target. Hosts without that capability still receive
/// the explicit same-realm requirement in the callback contract, but cannot
/// have it checked by this standalone package.
pub fn createDefaultAsyncIterator(
    adapter: *const Adapter,
    js_value: Value,
    descriptor: AsyncIteratorMethodDescriptor,
) Error!DefaultAsyncIterator {
    const state = try prepareDefaultAsyncIteratorMethod(adapter, js_value, descriptor);
    const create = adapter.createDefaultAsyncIterator orelse return error.Unsupported;
    const object = try create(adapter.userdata, state.target, state.kind);
    if (!(try isObject(adapter, object))) return error.TypeError;

    if (adapter.getRealm) |get_realm| {
        const target_realm = try get_realm(adapter.userdata, state.target);
        const iterator_realm = try get_realm(adapter.userdata, object);
        if (!(try isObject(adapter, target_realm)) or !(try isObject(adapter, iterator_realm))) return error.TypeError;
        if (!sameValue(target_realm, iterator_realm)) return error.TypeError;
    }

    return .{ .object = object, .state = state };
}

/// Start or chain an asynchronous iterator operation. A second operation is
/// reported as `queued`; the host must chain it after the current ongoing
/// promise, as required by the Web IDL algorithm, before delivering completion.
/// A finished iterator takes the immediate-done path and does not retain the
/// supplied promise.
pub fn beginDefaultAsyncIteratorOperation(
    adapter: *const Adapter,
    state: *DefaultAsyncIteratorState,
    promise: Value,
) Error!AsyncIteratorStepDisposition {
    if (!(try isObject(adapter, promise))) return error.TypeError;
    if (state.is_finished) return .finished;
    if (state.ongoing_promise != null) {
        state.ongoing_promise = promise;
        return .queued;
    }
    state.ongoing_promise = promise;
    return .started;
}

/// Fulfil the current asynchronous iterator operation. Completion is accepted
/// only for the current ongoing promise; stale callbacks cannot clear a newer
/// chained operation. An end result clears the promise and marks the iterator
/// finished.
pub fn completeDefaultAsyncIteratorOperation(
    state: *DefaultAsyncIteratorState,
    promise: Value,
    end_of_iteration: bool,
) Error!void {
    const ongoing = state.ongoing_promise orelse return error.TypeError;
    if (!sameValue(ongoing, promise)) return error.TypeError;
    state.ongoing_promise = null;
    if (end_of_iteration) state.is_finished = true;
}

/// Reject the current asynchronous iterator operation. Web IDL marks the
/// iterator finished after a rejected next operation and clears the ongoing
/// promise before propagating the host's rejection reason.
pub fn rejectDefaultAsyncIteratorOperation(
    state: *DefaultAsyncIteratorState,
    promise: Value,
) Error!void {
    const ongoing = state.ongoing_promise orelse return error.TypeError;
    if (!sameValue(ongoing, promise)) return error.TypeError;
    state.ongoing_promise = null;
    state.is_finished = true;
}

/// Request one async iterator step. The returned PromiseResolution remains
/// owned by the caller until `releasePromiseResolution` is called; no attempt
/// is made here to turn a promise into a synchronous IteratorStep.
pub fn asyncIteratorNext(adapter: *const Adapter, iterator: Value) Error!PromiseResolution {
    try requireInternalObject(adapter, iterator);
    const next = adapter.asyncIteratorNext orelse return error.Unsupported;
    var resolution = try next(adapter.userdata, iterator);
    errdefer releasePromiseResolution(adapter, &resolution);
    try validatePromiseResolution(adapter, resolution);
    return resolution;
}

/// Invoke an async iterator's `next` property and adopt its returned value as
/// a host Promise. The host owns thenable adoption and scheduling through
/// `promiseResolve`; this layer only performs the receiver/callability and
/// property-result cleanup required by the JavaScript binding algorithm.
pub fn asyncIteratorNextProperty(adapter: *const Adapter, iterator: Value) Error!PromiseResolution {
    try requireInternalObject(adapter, iterator);
    var method = try getProperty(adapter, iterator, .{ .string = "next" });
    defer releasePropertyResult(adapter, &method);
    if (!(try isCallable(adapter, method.value))) return error.TypeError;
    const result = try invoke(adapter, method.value, iterator, &.{});
    return resolvePromise(adapter, result);
}

/// Request async IteratorClose with the supplied completion. A normal close
/// failure is returned by the host as an adapter error; the promise returned
/// for a successful request remains available to the caller. For an abrupt
/// completion, callers can preserve the original exception while retaining
/// and observing the returned close promise through the normal Promise API.
pub fn asyncIteratorClose(adapter: *const Adapter, iterator: Value, completion: IteratorCompletion) Error!AsyncIteratorCloseResult {
    try requireInternalObject(adapter, iterator);
    const close = adapter.asyncIteratorClose orelse return error.Unsupported;
    var result = try close(adapter.userdata, iterator, completion);
    errdefer releaseAsyncIteratorClose(adapter, &result);
    // A host may report no callable `return()` and still expose an explicit
    // asynchronous completion capability. A reported close, however, must
    // carry the Promise produced by the callable return operation.
    if (result.status == .closed and result.resolution == null) return error.TypeError;
    if (result.resolution) |resolution| try validatePromiseResolution(adapter, resolution);
    return result;
}

/// Invoke an async iterator's `return` property and adopt its result as a
/// Promise. A missing/nullish property is the successful `no_return` case;
/// present non-callable values and host failures remain observable errors.
/// Promise settlement is deliberately not awaited here, because this package
/// has no JavaScript job queue and must not invent one.
pub fn asyncIteratorCloseProperty(
    adapter: *const Adapter,
    iterator: Value,
    completion: IteratorCompletion,
) Error!AsyncIteratorCloseResult {
    try requireInternalObject(adapter, iterator);
    _ = completion;
    var method = try getProperty(adapter, iterator, .{ .string = "return" });
    defer releasePropertyResult(adapter, &method);
    const method_kind = try adapter.typeOf(adapter.userdata, method.value);
    if (method_kind == .undefined or method_kind == .null) return .{ .status = .no_return };
    if (!(try isCallable(adapter, method.value))) return error.TypeError;
    const result = try invoke(adapter, method.value, iterator, &.{});
    var resolution = try resolvePromise(adapter, result);
    errdefer releasePromiseResolution(adapter, &resolution);
    return .{ .status = .closed, .resolution = resolution };
}

/// Close an async iterator and register a one-shot observer for the returned
/// close promise. The close capability is released immediately after the host
/// accepts the observer, while the observer registration keeps the reaction
/// alive until delivery or explicit cancellation. A no-return iterator is a
/// successful close with no registration.
pub fn observeAsyncIteratorClose(
    adapter: *const Adapter,
    iterator: Value,
    completion: IteratorCompletion,
    observer: *PromiseObserver,
) Error!AsyncIteratorCloseObservation {
    var close = try asyncIteratorClose(adapter, iterator, completion);
    defer releaseAsyncIteratorClose(adapter, &close);

    if (close.resolution) |resolution| {
        const registration = try observePromise(adapter, resolution.promise, observer);
        return .{ .status = close.status, .registration = registration };
    }
    return .{ .status = close.status };
}

/// Release an async-close observation registration without touching a
/// no-return close. This is idempotent and closes the observer before the host
/// token is released, preventing late settlement from reaching user code.
pub fn releaseAsyncIteratorCloseObservation(adapter: *const Adapter, observation: *AsyncIteratorCloseObservation) void {
    if (observation.registration) |*registration| releasePromiseObservation(adapter, registration);
    observation.* = .{ .status = .no_return };
}

/// Release the optional async-close promise at most once and clear the
/// descriptor. This is deliberately separate from close invocation so a
/// caller can observe rejection/fulfillment before dropping the host handle.
pub fn releaseAsyncIteratorClose(adapter: *const Adapter, result: *AsyncIteratorCloseResult) void {
    if (result.resolution) |*resolution| releasePromiseResolution(adapter, resolution);
    result.* = .{ .status = .no_return };
}

/// Read the adapter's current exception identity without introducing an
/// engine-specific exception type into the compiler runtime.
pub fn exceptionValue(adapter: *const Adapter) ?Value {
    const observe = adapter.exceptionValue orelse return null;
    return observe(adapter.userdata);
}

/// Pair an adapter operation error with the exception identity exposed by the
/// host. The callback is sampled exactly once, after the operation has
/// failed, so callers can preserve identity without re-running the operation.
pub fn observeException(adapter: *const Adapter, code: Error) ExceptionObservation {
    return .{ .code = code, .value = exceptionValue(adapter) };
}

/// Return the host's thrown object after an operation failure. This helper is
/// intentionally stricter than `observeException`: exception identity may be
/// absent or primitive at a generic host boundary, but a Web IDL exception
/// object boundary must not silently box either case.
pub fn exceptionObject(adapter: *const Adapter, code: Error) Error!Value {
    const observed = observeException(adapter, code);
    const value = observed.value orelse return code;
    if (!(try isObject(adapter, value))) return error.TypeError;
    return value;
}

/// Throw an exception object through the host boundary. The object check keeps
/// a malformed primitive from being reported as a Web IDL exception, while
/// the host hook performs the actual engine-specific throw/abrupt-completion
/// operation and preserves exception identity.
pub fn throwException(adapter: *const Adapter, exception: Value) Error!void {
    if (!(try isObject(adapter, exception))) return error.TypeError;
    const raise = adapter.throwException orelse return error.Unsupported;
    return raise(adapter.userdata, exception);
}

/// Create a simple Web IDL exception through the current realm's constructor.
/// The constructor and message are already host values, so this helper adds no
/// engine-specific boxing or message policy.
pub fn createException(
    adapter: *const Adapter,
    kind: ExceptionKind,
    constructor: Value,
    message: Value,
    name: ?Value,
) Error!Value {
    var arguments: [2]Value = undefined;
    const argument_slice: []const Value = switch (kind) {
        .simple => blk: {
            arguments[0] = message;
            break :blk arguments[0..1];
        },
        .dom_exception => blk: {
            arguments[0] = message;
            arguments[1] = name orelse return error.TypeError;
            break :blk arguments[0..2];
        },
    };
    const exception = try construct(adapter, constructor, argument_slice);
    if (!(try isObject(adapter, exception))) return error.TypeError;
    return exception;
}

/// Create a Web IDL exception through a realm-qualified host capability. This
/// is the production path for DOMException and derived exception interfaces:
/// the host resolves the constructor and initializes realm-bound ErrorData,
/// Stack, prototype, name, and message state in `creation.realm`. The generic
/// constructor helper above remains available for legacy hosts, but cannot
/// claim this realm guarantee.
pub fn createExceptionInRealm(
    adapter: *const Adapter,
    kind: ExceptionKind,
    realm: Value,
    type_identifier: PropertyKey,
    message: Value,
    name: ?PropertyKey,
) Error!Value {
    if (!(try isObject(adapter, realm))) return error.TypeError;
    if (type_identifier.len == 0) return error.TypeError;
    if (kind == .dom_exception and name == null) return error.TypeError;
    const create = adapter.createExceptionObject orelse return error.Unsupported;
    const exception = try create(adapter.userdata, .{
        .kind = kind,
        .realm = realm,
        .type_identifier = type_identifier,
        .message = message,
        .name = name,
    });
    if (!(try isObject(adapter, exception))) return error.TypeError;
    // Realm-qualified exception construction must not let a host return an
    // object allocated in a different realm.  The exception object remains
    // opaque; only its associated realm is observed and compared here.
    const associated_realm = try realmOf(adapter, exception);
    if (!sameValue(associated_realm, realm)) return error.TypeError;
    return exception;
}

/// Validate the cross-field invariant required by the QuotaExceededError
/// constructor and serialization format. The comparison intentionally uses
/// Web IDL's ordinary numeric ordering: NaN is not less than zero and does
/// not make the two-slot ordering check fire.
pub fn validateQuotaExceededErrorState(state: QuotaExceededErrorState) Error!void {
    if (state.quota) |quota| if (quota < 0) return error.RangeError;
    if (state.requested) |requested| if (requested < 0) return error.RangeError;
    if (state.quota) |quota| if (state.requested) |requested| if (requested < quota) return error.RangeError;
}

/// Run the pinned QuotaExceededError serialization steps. The base
/// DOMException payload is produced first; only then are the nullable quota
/// and requested slots read, so a failed base serialization cannot leak a
/// partially assembled result.
pub fn serializeQuotaExceededError(
    adapter: *const Adapter,
    value: Value,
) Error!QuotaExceededErrorSerialization {
    try requireInternalObject(adapter, value);
    const serialize = adapter.serializeDomException orelse return error.Unsupported;
    const get_state = adapter.getQuotaExceededErrorState orelse return error.Unsupported;
    const base = try serialize(adapter.userdata, value);
    errdefer if (base.release) |release| release(adapter.userdata, &base);
    const state = try get_state(adapter.userdata, value);
    try validateQuotaExceededErrorState(state);
    return .{
        .dom_exception = base,
        .quota = state.quota,
        .requested = state.requested,
    };
}

/// Release a serialized QuotaExceededError payload at most once. Numeric
/// slots are copied values and need no host cleanup; only the base
/// DOMException serialization can carry host-owned storage.
pub fn releaseQuotaExceededSerialization(
    adapter: *const Adapter,
    serialization: *QuotaExceededErrorSerialization,
) void {
    if (serialization.dom_exception.release) |release| {
        release(adapter.userdata, &serialization.dom_exception);
    }
    serialization.* = .{ .dom_exception = .{ .payload = undefined } };
}

/// Run the pinned QuotaExceededError deserialization steps. The base
/// DOMException payload is applied before the two internal slots, matching the
/// specification and making the host's object identity explicit.
pub fn deserializeQuotaExceededError(
    adapter: *const Adapter,
    serialization: *const QuotaExceededErrorSerialization,
    value: Value,
) Error!void {
    try requireInternalObject(adapter, value);
    const deserialize = adapter.deserializeDomException orelse return error.Unsupported;
    const set_state = adapter.setQuotaExceededErrorState orelse return error.Unsupported;
    const state = QuotaExceededErrorState{
        .quota = serialization.quota,
        .requested = serialization.requested,
    };
    try validateQuotaExceededErrorState(state);
    try deserialize(adapter.userdata, serialization.dom_exception.payload, value);
    try set_state(adapter.userdata, value, state);
}

test "adapter contract keeps object inspection runtime-neutral" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
    };
    var state: u8 = 0;
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expect(try isObject(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectError(error.Unsupported, toBoolean(&adapter, .{ .handle = @ptrCast(&state) }));
    const borrowed: BorrowedValue = .{ .value = .{ .handle = @ptrCast(&state) }, .adapter = &adapter };
    try std.testing.expectEqual(Lifetime.borrowed, borrowed.lifetime);
}

test "generic property and callable cluster preserves keys, identity, Unsupported, and cleanup" {
    const State = struct {
        property_calls: usize = 0,
        has_calls: usize = 0,
        callable_calls: usize = 0,
        call_calls: usize = 0,
        construct_calls: usize = 0,
        property_releases: usize = 0,
        fail_construct: bool = false,
        property_value: Value,
        result_value: Value,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn legacyGet(userdata: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.property_value;
        }
        fn property(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.property_calls += 1;
            switch (key) {
                .string => |name| if (!std.mem.eql(u8, name, "answer")) return error.TypeError,
                .symbol => {},
            }
            return .{ .value = state.property_value, .lifetime = .owned, .release = releaseProperty };
        }
        fn has(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.has_calls += 1;
            return switch (key) {
                .string => |name| std.mem.eql(u8, name, "answer"),
                .symbol => true,
            };
        }
        fn callable(userdata: *anyopaque, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.callable_calls += 1;
            return true;
        }
        fn call(userdata: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.call_calls += 1;
            return state.result_value;
        }
        fn construct(userdata: *anyopaque, _: Value, _: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.construct_calls += 1;
            if (state.fail_construct) return error.Exception;
            return state.result_value;
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.property_releases += 1;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.exception;
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 0;
    var result_marker: u8 = 0;
    var exception_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    var state = State{
        .property_value = .{ .handle = @ptrCast(&property_marker) },
        .result_value = .{ .handle = @ptrCast(&result_marker) },
        .exception = .{ .handle = @ptrCast(&exception_marker) },
    };
    const symbol = OwnPropertyKey{ .symbol = .{ .handle = @ptrCast(&property_marker) } };
    const arguments = [_]Value{object};
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.legacyGet,
        .getProperty = Mock.property,
        .hasProperty = Mock.has,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .construct = Mock.construct,
        .exceptionValue = Mock.exception,
    };

    var property = try getProperty(&adapter, object, .{ .symbol = symbol.symbol });
    try std.testing.expectEqual(Lifetime.owned, property.lifetime);
    try std.testing.expectEqual(@intFromPtr(state.property_value.handle), @intFromPtr(property.value.handle));
    releasePropertyResult(&adapter, &property);
    releasePropertyResult(&adapter, &property);
    try std.testing.expectEqual(@as(usize, 1), state.property_releases);
    try std.testing.expect(try hasProperty(&adapter, object, .{ .string = "answer" }));
    try std.testing.expect(try hasProperty(&adapter, object, symbol));
    try std.testing.expect(try isCallable(&adapter, object));
    try std.testing.expectEqual(@intFromPtr(state.result_value.handle), @intFromPtr((try invoke(&adapter, object, object, &arguments)).handle));
    try std.testing.expectEqual(@intFromPtr(state.result_value.handle), @intFromPtr((try construct(&adapter, object, &arguments)).handle));
    try std.testing.expectEqual(@as(usize, 1), state.property_calls);
    try std.testing.expectEqual(@as(usize, 2), state.has_calls);
    try std.testing.expectEqual(@as(usize, 1), state.callable_calls);
    try std.testing.expectEqual(@as(usize, 1), state.call_calls);
    try std.testing.expectEqual(@as(usize, 1), state.construct_calls);

    state.fail_construct = true;
    const failure = construct(&adapter, object, &.{});
    try std.testing.expectError(error.Exception, failure);
    const observation = observeException(&adapter, error.Exception);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));

    const legacy = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.legacyGet,
        .call = Mock.call,
    };
    const legacy_result = try getProperty(&legacy, object, .{ .string = "legacy" });
    try std.testing.expectEqual(@intFromPtr(state.property_value.handle), @intFromPtr(legacy_result.value.handle));
    try std.testing.expectError(error.Unsupported, getProperty(&legacy, object, symbol));
    try std.testing.expectError(error.Unsupported, hasProperty(&legacy, object, symbol));
    try std.testing.expectError(error.Unsupported, isCallable(&legacy, object));
    try std.testing.expectError(error.Unsupported, construct(&legacy, object, &.{}));
}

test "member dispatch overloads attributes constants and legacy platform hooks" {
    const State = struct {
        property_releases: usize = 0,
        set_calls: usize = 0,
        indexed_gets: usize = 0,
        named_gets: usize = 0,
        indexed_sets: usize = 0,
        named_sets: usize = 0,
        generic_deletes: usize = 0,
        indexed_deletes: usize = 0,
        named_deletes: usize = 0,
        calls: usize = 0,
        selected_argument_count: usize = 0,
        property_value: Value,
        result_value: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .value = state.property_value, .lifetime = .owned, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.property_releases += 1;
        }
        fn set(userdata: *anyopaque, _: Value, key: OwnPropertyKey, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.set_calls += 1;
            switch (key) {
                .string => |name| if (!std.mem.eql(u8, name, "title")) return error.TypeError,
                .symbol => return error.TypeError,
            }
        }
        fn delete(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.generic_deletes += 1;
            return switch (key) {
                .string => |name| std.mem.eql(u8, name, "title"),
                .symbol => false,
            };
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn call(userdata: *anyopaque, _: Value, _: Value, arguments: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            state.selected_argument_count = arguments.len;
            return state.result_value;
        }
        fn matchOne(_: *anyopaque, arguments: []const Value) Error!bool {
            return arguments.len == 1;
        }
        fn matchTwo(_: *anyopaque, arguments: []const Value) Error!bool {
            return arguments.len == 2;
        }
        fn indexedGet(userdata: *anyopaque, _: Value, index: u32) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (index != 3) return error.TypeError;
            state.indexed_gets += 1;
            return .{ .value = state.property_value, .release = releaseProperty };
        }
        fn namedGet(userdata: *anyopaque, _: Value, name: PropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (!std.mem.eql(u8, name, "legacyName")) return error.TypeError;
            state.named_gets += 1;
            return .{ .value = state.property_value, .release = releaseProperty };
        }
        fn indexedSet(userdata: *anyopaque, _: Value, index: u32, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (index != 3) return error.TypeError;
            state.indexed_sets += 1;
        }
        fn namedSet(userdata: *anyopaque, _: Value, name: PropertyKey, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (!std.mem.eql(u8, name, "legacyName")) return error.TypeError;
            state.named_sets += 1;
        }
        fn indexedDelete(userdata: *anyopaque, _: Value, index: u32) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (index != 3) return error.TypeError;
            state.indexed_deletes += 1;
            return true;
        }
        fn namedDelete(userdata: *anyopaque, _: Value, name: PropertyKey) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (!std.mem.eql(u8, name, "legacyName")) return error.TypeError;
            state.named_deletes += 1;
            return false;
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 1;
    var result_marker: u8 = 2;
    var state = State{
        .property_value = .{ .handle = @ptrCast(&property_marker) },
        .result_value = .{ .handle = @ptrCast(&result_marker) },
    };
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const value = Value{ .handle = @ptrCast(&property_marker) };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.property,
        .setProperty = Mock.set,
        .deleteProperty = Mock.delete,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .legacyIndexedGet = Mock.indexedGet,
        .legacyNamedGet = Mock.namedGet,
        .legacyIndexedSet = Mock.indexedSet,
        .legacyNamedSet = Mock.namedSet,
        .legacyIndexedDelete = Mock.indexedDelete,
        .legacyNamedDelete = Mock.namedDelete,
    };

    const writable: AttributeDescriptor = .{ .key = .{ .string = "title" } };
    var title = try getAttribute(&adapter, object, writable);
    releasePropertyResult(&adapter, &title);
    try setAttribute(&adapter, object, writable, value);
    try std.testing.expect(try deleteProperty(&adapter, object, writable.key));
    try std.testing.expectEqual(@as(usize, 1), state.set_calls);

    const readonly: AttributeDescriptor = .{ .key = .{ .string = "title" }, .readonly = true };
    try std.testing.expectError(error.TypeError, setAttribute(&adapter, object, readonly, value));
    var constant = try getConstant(&adapter, object, .{ .string = "answer" });
    releasePropertyResult(&adapter, &constant);

    const candidates = [_]OverloadCandidate{
        .{ .min_arguments = 1, .max_arguments = 1, .specificity = 1, .matches = Mock.matchOne },
        .{ .min_arguments = 2, .max_arguments = 2, .specificity = 1, .matches = Mock.matchTwo },
    };
    const one = [_]Value{value};
    const two = [_]Value{ value, object };
    _ = try invokePropertyOverload(&adapter, object, .{ .string = "operation" }, &candidates, &one);
    _ = try invokePropertyOverload(&adapter, object, .{ .string = "operation" }, &candidates, &two);
    try std.testing.expectError(error.TypeError, selectOverload(&adapter, &candidates, &.{}));
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expectEqual(@as(usize, 2), state.selected_argument_count);

    var indexed = try legacyIndexedGet(&adapter, object, 3);
    releasePropertyResult(&adapter, &indexed);
    var named = try legacyNamedGet(&adapter, object, "legacyName");
    releasePropertyResult(&adapter, &named);
    try legacyIndexedSet(&adapter, object, 3, value);
    try legacyNamedSet(&adapter, object, "legacyName", value);
    try std.testing.expect(try legacyIndexedDelete(&adapter, object, 3));
    try std.testing.expect(!(try legacyNamedDelete(&adapter, object, "legacyName")));
    try std.testing.expectEqual(@as(usize, 1), state.indexed_gets);
    try std.testing.expectEqual(@as(usize, 1), state.named_gets);
    try std.testing.expectEqual(@as(usize, 1), state.indexed_sets);
    try std.testing.expectEqual(@as(usize, 1), state.named_sets);
    try std.testing.expectEqual(@as(usize, 1), state.indexed_deletes);
    try std.testing.expectEqual(@as(usize, 1), state.named_deletes);
    try std.testing.expectEqual(@as(usize, 1), state.generic_deletes);
    try std.testing.expectEqual(@as(usize, 6), state.property_releases);

    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, setAttribute(&unsupported, object, writable, value));
    try std.testing.expectError(error.Unsupported, deleteProperty(&unsupported, object, writable.key));
    try std.testing.expectError(error.Unsupported, legacyNamedGet(&unsupported, object, "legacyName"));
}

test "runtime WHATWG #L9989 #L10006 lenient attribute policies preserve no-op setters and receiver checks" {
    const State = struct {
        set_calls: usize = 0,
        interface_calls: usize = 0,
        implements: bool = false,
        property: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .value = state.property };
        }
        fn set(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: Value) Error!void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).set_calls += 1;
        }
        fn implements(userdata: *anyopaque, _: Value, _: PropertyKey) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.interface_calls += 1;
            return state.implements;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 1;
    var value_marker: u8 = 2;
    var state = State{ .property = .{ .handle = @ptrCast(&property_marker) } };
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.property,
        .setProperty = Mock.set,
        .implementsInterface = Mock.implements,
        .call = Mock.call,
    };
    const lenient = AttributeDescriptor{
        .key = .{ .string = "x" },
        .legacy_lenient_this = true,
        .interface_identifier = "Example",
    };

    try std.testing.expect((try getAttributeIfApplicable(&adapter, object, lenient)) == null);
    try setAttribute(&adapter, object, lenient, value);
    try std.testing.expectEqual(@as(usize, 2), state.interface_calls);
    try std.testing.expectEqual(@as(usize, 0), state.set_calls);

    state.implements = true;
    var result = (try getAttributeIfApplicable(&adapter, object, lenient)).?;
    try std.testing.expect(sameValue(result.value, state.property));
    releasePropertyResult(&adapter, &result);
    try setAttribute(&adapter, object, lenient, value);
    try std.testing.expectEqual(@as(usize, 1), state.set_calls);

    const lenient_setter = AttributeDescriptor{
        .key = .{ .string = "readonly" },
        .readonly = true,
        .legacy_lenient_setter = true,
    };
    try setAttribute(&adapter, object, lenient_setter, value);
    try std.testing.expectEqual(@as(usize, 1), state.set_calls);
    const strict_readonly = AttributeDescriptor{ .key = .{ .string = "readonly" }, .readonly = true };
    try std.testing.expectError(error.TypeError, setAttribute(&adapter, object, strict_readonly, value));
}

test "own property keys preserve ordered strings and opaque symbols" {
    const State = struct {
        calls: usize = 0,
        keys: []const OwnPropertyKey,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn own(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return .{ .keys = state.keys };
        }
    };

    var symbol_marker: u8 = 0;
    const symbol = Value{ .handle = @ptrCast(&symbol_marker) };
    const ordered = [_]OwnPropertyKey{
        .{ .string = "2" },
        .{ .string = "name" },
        .{ .symbol = symbol },
    };
    var state = State{ .keys = &ordered };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.own,
    };

    const result = try ownPropertyKeys(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 3), result.keys.len);
    try std.testing.expectEqualStrings("2", result.keys[0].string);
    try std.testing.expectEqualStrings("name", result.keys[1].string);
    try std.testing.expectEqual(@intFromPtr(symbol.handle), @intFromPtr(result.keys[2].symbol.handle));
    try std.testing.expectEqual(Lifetime.borrowed, result.lifetime);
}

test "own property keys report unsupported capability and release once" {
    const State = struct {
        released: usize = 0,
        released_len: usize = 0,
        exception_calls: usize = 0,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn own(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return error.Unsupported;
        }
        fn ownError(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return error.Exception;
        }
        fn ownOwned(_: *anyopaque, _: Value) Error!OwnPropertyKeys {
            return .{
                .keys = &[_]OwnPropertyKey{.{ .string = "owned" }},
                .lifetime = .owned,
                .release = release,
            };
        }
        fn release(userdata: *anyopaque, keys: []const OwnPropertyKey) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.released += 1;
            state.released_len = keys.len;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var exception_marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&exception_marker) } };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, ownPropertyKeys(&base, .{ .handle = @ptrCast(&state) }));

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.ownError,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, ownPropertyKeys(&failing, .{ .handle = @ptrCast(&state) }));
    const observation = observeException(&failing, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);

    const owning = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.ownOwned,
    };
    var result = try ownPropertyKeys(&owning, .{ .handle = @ptrCast(&state) });
    releaseOwnPropertyKeys(&owning, &result);
    releaseOwnPropertyKeys(&owning, &result);
    try std.testing.expectEqual(@as(usize, 1), state.released);
    try std.testing.expectEqual(@as(usize, 1), state.released_len);
    try std.testing.expectEqual(@as(usize, 0), result.keys.len);
}

test "runtime whatwg.algorithm_blocks.js-to-buffer-source preserves view metadata, lifetime, sharing, and one-shot cleanup" {
    const State = struct {
        calls: usize = 0,
        releases: usize = 0,
        released_length: usize = 0,
        source: BufferSource,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return state.source;
        }
        fn release(userdata: *anyopaque, source: *const BufferSource) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
            state.released_length = source.byte_length;
        }
    };

    var bytes = [_]u8{ 1, 2, 3, 4 };
    var state = State{ .source = .{
        .kind = .array_buffer_view,
        .bytes = &bytes,
        .byte_offset = 8,
        .byte_length = bytes.len,
        .lifetime = .shared,
        .shared = true,
        .release = Mock.release,
    } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
    };

    var result = try toBufferSource(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(BufferSourceKind.array_buffer_view, result.kind);
    try std.testing.expectEqualSlices(u8, &bytes, result.bytes);
    try std.testing.expectEqual(@as(usize, 8), result.byte_offset);
    try std.testing.expectEqual(@as(usize, 4), result.byte_length);
    try std.testing.expectEqual(Lifetime.shared, result.lifetime);
    try std.testing.expect(result.shared);
    try std.testing.expect(!result.detached);

    releaseBufferSource(&adapter, &result);
    releaseBufferSource(&adapter, &result);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 4), state.released_length);
    try std.testing.expect(result.detached);
    try std.testing.expectEqual(@as(usize, 0), result.bytes.len);
    try std.testing.expectEqual(@as(usize, 0), result.byte_length);
}

test "buffer source keeps detached state representable and cleans malformed results" {
    const State = struct {
        releases: usize = 0,
        source: BufferSource,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.source;
        }
        fn release(userdata: *anyopaque, _: *const BufferSource) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
    };

    var bytes = [_]u8{ 9, 8 };
    var state = State{ .source = .{
        .kind = .array_buffer_view,
        .bytes = &bytes,
        .byte_length = bytes.len,
        .detached = true,
        .release = Mock.release,
    } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
    };

    try std.testing.expectError(error.TypeError, toBufferSource(&adapter, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.source = .{
        .kind = .array_buffer_view,
        .bytes = &.{},
        .byte_offset = 12,
        .byte_length = 0,
        .lifetime = .engine_managed,
        .detached = true,
        .shared = true,
        .release = Mock.release,
    };
    var detached = try toBufferSource(&adapter, .{ .handle = @ptrCast(&state) });
    try std.testing.expect(detached.detached);
    try std.testing.expect(detached.shared);
    try std.testing.expectEqual(Lifetime.engine_managed, detached.lifetime);
    try std.testing.expectEqual(@as(usize, 12), detached.byte_offset);
    releaseBufferSource(&adapter, &detached);
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "buffer source reports unsupported capability and preserves exception identity" {
    const State = struct {
        calls: usize = 0,
        exception_calls: usize = 0,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&marker) } };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, toBufferSource(&base, .{ .handle = @ptrCast(&state) }));
    try std.testing.expectEqual(@as(usize, 0), state.calls);

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .bufferSource = Mock.buffer,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, toBufferSource(&failing, .{ .handle = @ptrCast(&state) }));
    const observation = observeException(&failing, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);
}

test "iterator close reports missing return without treating it as adapter failure" {
    const State = struct {
        calls: usize = 0,
        completion: IteratorCompletion = .normal,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: Value, completion: IteratorCompletion) Error!IteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            state.completion = completion;
            return .no_return;
        }
    };

    var state = State{};
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .iteratorCloseResult = Mock.close,
    };
    const iterator = Value{ .handle = @ptrCast(&state) };

    try std.testing.expectEqual(IteratorCloseResult.no_return, try iteratorCloseResult(&adapter, iterator, .normal));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(IteratorCompletion.normal, state.completion);
    try iteratorClose(&adapter, iterator);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
}

test "iterator close preserves abrupt completion but reports normal close failures" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(_: *anyopaque, _: Value) Error!void {
            return error.Exception;
        }
    };

    var state: u8 = 0;
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .iteratorClose = Mock.close,
    };
    const iterator = Value{ .handle = @ptrCast(&state) };
    try std.testing.expectError(error.Exception, iteratorClosePreserving(u8, &adapter, iterator, @as(Error!u8, 7)));
    try std.testing.expectError(error.TypeError, iteratorClosePreserving(u8, &adapter, iterator, @as(Error!u8, error.TypeError)));

    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, iteratorClosePreserving(u8, &unsupported, iterator, @as(Error!u8, error.TypeError)));
}

test "exception observation preserves adapter identity and samples once" {
    const State = struct {
        calls: usize = 0,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Exception;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return state.exception;
        }
    };

    var marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&marker) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .exceptionValue = Mock.exception,
    };
    const observation = observeException(&adapter, error.Exception);
    try std.testing.expectEqual(error.Exception, observation.code);
    try std.testing.expect(observation.value != null);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.calls);

    const no_exception = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expect(observeException(&no_exception, error.Exception).value == null);
}

test "runtime whatwg.js_type_mapping_sections.js-promise delegates thenable adoption and releases once" {
    const State = struct {
        calls: usize = 0,
        releases: usize = 0,
        exception_calls: usize = 0,
        expected_input: Value,
        resolved_input: ?Value = null,
        promise: Value,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn resolve(userdata: *anyopaque, value: Value) Error!PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            state.resolved_input = value;
            return .{ .promise = state.promise, .lifetime = .engine_managed, .release = releaseResolution };
        }
        fn releaseResolution(userdata: *anyopaque, _: *const PromiseResolution) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn failingResolve(_: *anyopaque, _: Value) Error!PromiseResolution {
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var input_marker: u8 = 0;
    var promise_marker: u8 = 0;
    var exception_marker: u8 = 0;
    var state = State{
        .expected_input = .{ .handle = @ptrCast(&input_marker) },
        .promise = .{ .handle = @ptrCast(&promise_marker) },
        .exception = .{ .handle = @ptrCast(&exception_marker) },
    };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, resolvePromise(&base, state.expected_input));
    try std.testing.expectEqual(@as(usize, 0), state.calls);

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseResolve = Mock.failingResolve,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, resolvePromise(&failing, state.expected_input));
    const observed = observeException(&failing, error.Exception);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observed.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);

    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseResolve = Mock.resolve,
    };
    var resolution = try resolvePromise(&adapter, state.expected_input);
    try std.testing.expectEqual(@intFromPtr(state.expected_input.handle), @intFromPtr(state.resolved_input.?.handle));
    try std.testing.expectEqual(@intFromPtr(state.promise.handle), @intFromPtr(resolution.promise.handle));
    try std.testing.expectEqual(Lifetime.engine_managed, resolution.lifetime);
    releasePromiseResolution(&adapter, &resolution);
    releasePromiseResolution(&adapter, &resolution);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "runtime whatwg.js_type_mapping_sections.js-promise-examples creates and settles capabilities exactly once" {
    const State = struct {
        create_calls: usize = 0,
        settle_calls: usize = 0,
        releases: usize = 0,
        settled_state: ?PromiseState = null,
        settled_value: ?Value = null,
        promise: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn create(userdata: *anyopaque, _: Value) Error!PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.create_calls += 1;
            return .{ .promise = state.promise, .release = release };
        }
        fn settle(userdata: *anyopaque, promise: Value, state: PromiseState, value: Value) Error!void {
            const state_data: *State = @ptrCast(@alignCast(userdata));
            state_data.settle_calls += 1;
            state_data.settled_state = state;
            state_data.settled_value = value;
            if (!sameValue(promise, state_data.promise)) return error.TypeError;
        }
        fn release(userdata: *anyopaque, _: *const PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };

    var realm_marker: u8 = 0;
    var promise_marker: u8 = 0;
    var value_marker: u8 = 0;
    var reason_marker: u8 = 0;
    var state = State{ .promise = .{ .handle = @ptrCast(&promise_marker) } };
    const realm = Value{ .handle = @ptrCast(&realm_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const reason = Value{ .handle = @ptrCast(&reason_marker) };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseCreate = Mock.create,
        .promiseSettle = Mock.settle,
    };

    var capability = try createPromise(&adapter, realm);
    try std.testing.expectEqual(@as(usize, 1), state.create_calls);
    try capability.resolve(value);
    try std.testing.expectEqual(PromiseState.fulfilled, state.settled_state.?);
    try std.testing.expect(sameValue(value, state.settled_value.?));
    try std.testing.expectError(error.TypeError, capability.reject(reason));
    try std.testing.expectEqual(@as(usize, 1), state.settle_calls);
    capability.deinit();
    capability.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "promise capability rejects synchronous reentrancy and clears a failed settlement guard" {
    const State = struct {
        promise: Value,
        capability: ?*PromiseCapability = null,
        settle_calls: usize = 0,
        releases: usize = 0,
        fail_first: bool = true,
        reentered: bool = false,
        reentrant_result: Error = error.Unsupported,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn create(userdata: *anyopaque, _: Value) Error!PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .promise = state.promise, .release = release };
        }
        fn settle(userdata: *anyopaque, _: Value, _: PromiseState, value: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.settle_calls += 1;
            if (state.fail_first) {
                state.fail_first = false;
                return error.Exception;
            }
            if (!state.reentered) {
                state.reentered = true;
                state.capability.?.resolve(value) catch |err| {
                    state.reentrant_result = err;
                };
            }
        }
        fn release(userdata: *anyopaque, _: *const PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };

    var realm_marker: u8 = 0;
    var promise_marker: u8 = 0;
    var value_marker: u8 = 0;
    var state = State{ .promise = .{ .handle = @ptrCast(&promise_marker) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseCreate = Mock.create,
        .promiseSettle = Mock.settle,
    };
    var capability = try createPromise(&adapter, .{ .handle = @ptrCast(&realm_marker) });
    state.capability = &capability;
    const value = Value{ .handle = @ptrCast(&value_marker) };

    try std.testing.expectError(error.Exception, capability.resolve(value));
    try std.testing.expect(!capability.settled);
    try std.testing.expect(!capability.settling);
    try capability.resolve(value);
    try std.testing.expectEqual(error.TypeError, state.reentrant_result);
    try std.testing.expectEqual(@as(usize, 2), state.settle_calls);
    try std.testing.expectError(error.TypeError, capability.reject(value));
    capability.deinit();
    capability.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "promise observation preserves rejection identity and is one-shot" {
    const State = struct {
        observe_calls: usize = 0,
        callback_calls: usize = 0,
        settlement_releases: usize = 0,
        registration_releases: usize = 0,
        observed_state: PromiseState = .fulfilled,
        observed_value: ?Value = null,
        reason: Value,
        token: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn observe(userdata: *anyopaque, _: Value, observer: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.observe_calls += 1;
            try observer.deliver(.{
                .state = .rejected,
                .value = state.reason,
                .lifetime = .engine_managed,
                .release = releaseSettlement,
            });
            const duplicate = observer.deliver(.{
                .state = .fulfilled,
                .value = state.token,
                .release = releaseSettlement,
            });
            if (duplicate != error.TypeError) return error.TypeError;
            return .{ .token = state.token, .lifetime = .context_bound, .release = releaseRegistration };
        }
        fn releaseSettlement(userdata: *anyopaque, _: *const PromiseSettlement) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.settlement_releases += 1;
        }
        fn releaseRegistration(userdata: *anyopaque, _: ?Value) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.registration_releases += 1;
        }
        fn onSettlement(userdata: *anyopaque, settlement: PromiseSettlement) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.callback_calls += 1;
            state.observed_state = settlement.state;
            state.observed_value = settlement.value;
        }
    };

    var reason_marker: u8 = 0;
    var token_marker: u8 = 0;
    var state = State{
        .reason = .{ .handle = @ptrCast(&reason_marker) },
        .token = .{ .handle = @ptrCast(&token_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseObserve = Mock.observe,
    };
    var observer = PromiseObserver{
        .adapter = &adapter,
        .userdata = @ptrCast(&state),
        .onSettlement = Mock.onSettlement,
    };
    var registration = try observePromise(&adapter, state.token, &observer);
    try std.testing.expectEqual(@as(usize, 1), state.observe_calls);
    try std.testing.expectEqual(@as(usize, 1), state.callback_calls);
    try std.testing.expectEqual(PromiseState.rejected, state.observed_state);
    try std.testing.expectEqual(@intFromPtr(state.reason.handle), @intFromPtr(state.observed_value.?.handle));
    try std.testing.expectEqual(@as(usize, 2), state.settlement_releases);
    try std.testing.expect(observer.delivered);
    try std.testing.expectError(error.TypeError, observePromise(&adapter, state.token, &observer));

    releasePromiseObservation(&adapter, &registration);
    releasePromiseObservation(&adapter, &registration);
    try std.testing.expectEqual(@as(usize, 1), state.registration_releases);
    try std.testing.expectError(error.TypeError, observer.deliver(.{ .state = .fulfilled, .value = state.token, .release = Mock.releaseSettlement }));
    try std.testing.expectEqual(@as(usize, 3), state.settlement_releases);
}

test "runtime whatwg.sections.js-maplike whatwg.sections.js-setlike keyed collection contract preserves order, lifetime, identity, and Unsupported" {
    const State = struct {
        size_calls: usize = 0,
        get_calls: usize = 0,
        has_calls: usize = 0,
        set_calls: usize = 0,
        add_calls: usize = 0,
        delete_calls: usize = 0,
        clear_calls: usize = 0,
        items_calls: usize = 0,
        lookup_releases: usize = 0,
        items_releases: usize = 0,
        released_items_len: usize = 0,
        exception_calls: usize = 0,
        target: Value,
        value: Value,
        entries: []const KeyedCollectionEntry,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn size(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value) Error!usize {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.size_calls += 1;
            return if (kind == .maplike) 2 else 3;
        }
        fn collectionGet(userdata: *anyopaque, _: Value, _: Value) Error!KeyedCollectionLookup {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.get_calls += 1;
            return .{ .found = true, .value = state.value, .lifetime = .owned, .release = releaseLookup };
        }
        fn has(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.has_calls += 1;
            return true;
        }
        fn set(userdata: *anyopaque, _: Value, _: Value, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.set_calls += 1;
        }
        fn add(userdata: *anyopaque, _: Value, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.add_calls += 1;
        }
        fn delete(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.delete_calls += 1;
            return true;
        }
        fn clear(userdata: *anyopaque, _: KeyedCollectionKind, _: Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.clear_calls += 1;
        }
        fn collectionItems(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.items_calls += 1;
            return .{
                .kind = kind,
                .iteration = iteration,
                .entries = state.entries,
                .lifetime = .shared,
                .release = releaseItems,
            };
        }
        fn wrongItems(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{
                .kind = .setlike,
                .iteration = iteration,
                .entries = state.entries,
                .release = releaseItems,
            };
        }
        fn failingItems(_: *anyopaque, _: KeyedCollectionKind, _: Value, _: KeyedCollectionIteration) Error!KeyedCollectionItems {
            return error.Exception;
        }
        fn releaseLookup(userdata: *anyopaque, _: *const KeyedCollectionLookup) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.lookup_releases += 1;
        }
        fn releaseItems(userdata: *anyopaque, entries: []const KeyedCollectionEntry) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.items_releases += 1;
            state.released_items_len = entries.len;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.exception_calls += 1;
            return state.exception;
        }
    };

    var target_marker: u8 = 0;
    var key_marker: u8 = 0;
    var value_marker: u8 = 0;
    var second_key_marker: u8 = 0;
    var second_value_marker: u8 = 0;
    var exception_marker: u8 = 0;
    const target = Value{ .handle = @ptrCast(&target_marker) };
    const key = Value{ .handle = @ptrCast(&key_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const entries = [_]KeyedCollectionEntry{
        .{ .key = key, .value = value },
        .{ .key = .{ .handle = @ptrCast(&second_key_marker) }, .value = .{ .handle = @ptrCast(&second_value_marker) } },
    };
    var state = State{
        .target = target,
        .value = value,
        .entries = &entries,
        .exception = .{ .handle = @ptrCast(&exception_marker) },
    };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, keyedCollectionSize(&base, .maplike, target));
    try std.testing.expectError(error.Unsupported, keyedCollectionGet(&base, .setlike, target, key));
    try std.testing.expectError(error.Unsupported, keyedCollectionSet(&base, .setlike, target, key, value));
    try std.testing.expectError(error.Unsupported, keyedCollectionItems(&base, .maplike, target, .entries));

    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionSize = Mock.size,
        .keyedCollectionGet = Mock.collectionGet,
        .keyedCollectionHas = Mock.has,
        .keyedCollectionSet = Mock.set,
        .keyedCollectionAdd = Mock.add,
        .keyedCollectionDelete = Mock.delete,
        .keyedCollectionClear = Mock.clear,
        .keyedCollectionItems = Mock.collectionItems,
    };
    try std.testing.expectEqual(@as(usize, 2), try keyedCollectionSize(&adapter, .maplike, target));
    try std.testing.expectEqual(@as(usize, 3), try keyedCollectionSize(&adapter, .setlike, target));
    var lookup = try keyedCollectionGet(&adapter, .maplike, target, key);
    try std.testing.expect(lookup.found);
    try std.testing.expectEqual(@intFromPtr(value.handle), @intFromPtr(lookup.value.?.handle));
    try std.testing.expectEqual(Lifetime.owned, lookup.lifetime);
    releaseKeyedCollectionLookup(&adapter, &lookup);
    releaseKeyedCollectionLookup(&adapter, &lookup);
    try std.testing.expectEqual(@as(usize, 1), state.lookup_releases);
    try std.testing.expect(try keyedCollectionHas(&adapter, .setlike, target, key));
    try std.testing.expectEqual(@intFromPtr(target.handle), @intFromPtr((try keyedCollectionSet(&adapter, .maplike, target, key, value)).handle));
    try std.testing.expectEqual(@intFromPtr(target.handle), @intFromPtr((try keyedCollectionAdd(&adapter, .setlike, target, value)).handle));
    try std.testing.expect(try keyedCollectionDelete(&adapter, .maplike, target, key));
    try keyedCollectionClear(&adapter, .setlike, target);

    var items = try keyedCollectionItems(&adapter, .maplike, target, .entries);
    try std.testing.expectEqual(KeyedCollectionKind.maplike, items.kind);
    try std.testing.expectEqual(KeyedCollectionIteration.entries, items.iteration);
    try std.testing.expectEqual(@as(usize, 2), items.entries.len);
    try std.testing.expectEqual(@intFromPtr(key.handle), @intFromPtr(items.entries[0].key.handle));
    try std.testing.expectEqual(@intFromPtr(value.handle), @intFromPtr(items.entries[0].value.handle));
    releaseKeyedCollectionItems(&adapter, &items);
    releaseKeyedCollectionItems(&adapter, &items);
    try std.testing.expectEqual(@as(usize, 1), state.items_releases);
    try std.testing.expectEqual(@as(usize, 2), state.released_items_len);

    const malformed = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionItems = Mock.wrongItems,
    };
    try std.testing.expectError(error.TypeError, keyedCollectionItems(&malformed, .maplike, target, .keys));
    try std.testing.expectEqual(@as(usize, 2), state.items_releases);

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionItems = Mock.failingItems,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, keyedCollectionItems(&failing, .maplike, target, .values));
    const observation = observeException(&failing, error.Exception);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observation.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.exception_calls);
}

test "runtime whatwg.sections.js-asynchronous-iterable forwards opaque promises and closes with one-shot cleanup" {
    const State = struct {
        get_calls: usize = 0,
        next_calls: usize = 0,
        close_calls: usize = 0,
        releases: usize = 0,
        last_completion: IteratorCompletion = .normal,
        iterator: Value,
        promise: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn getAsync(userdata: *anyopaque, _: Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.get_calls += 1;
            return state.iterator;
        }
        fn next(userdata: *anyopaque, _: Value) Error!PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.next_calls += 1;
            return .{ .promise = state.promise, .lifetime = .context_bound, .release = release };
        }
        fn close(userdata: *anyopaque, _: Value, completion: IteratorCompletion) Error!AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.close_calls += 1;
            state.last_completion = completion;
            return .{
                .status = .closed,
                .resolution = .{ .promise = state.promise, .lifetime = .context_bound, .release = release },
            };
        }
        fn release(userdata: *anyopaque, _: *const PromiseResolution) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
    };

    var input_marker: u8 = 0;
    var iterator_marker: u8 = 0;
    var promise_marker: u8 = 0;
    var state = State{
        .iterator = .{ .handle = @ptrCast(&iterator_marker) },
        .promise = .{ .handle = @ptrCast(&promise_marker) },
    };
    const input = Value{ .handle = @ptrCast(&input_marker) };
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, getAsyncIterator(&base, input));
    try std.testing.expectError(error.Unsupported, asyncIteratorNext(&base, state.iterator));
    try std.testing.expectError(error.Unsupported, asyncIteratorClose(&base, state.iterator, .normal));

    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getAsyncIterator = Mock.getAsync,
        .asyncIteratorNext = Mock.next,
        .asyncIteratorClose = Mock.close,
    };
    const iterator = try getAsyncIterator(&adapter, input);
    try std.testing.expectEqual(@intFromPtr(state.iterator.handle), @intFromPtr(iterator.handle));
    var next_promise = try asyncIteratorNext(&adapter, iterator);
    try std.testing.expectEqual(@intFromPtr(state.promise.handle), @intFromPtr(next_promise.promise.handle));
    releasePromiseResolution(&adapter, &next_promise);
    releasePromiseResolution(&adapter, &next_promise);

    var close_result = try asyncIteratorClose(&adapter, iterator, .normal);
    try std.testing.expectEqual(IteratorCloseResult.closed, close_result.status);
    try std.testing.expect(close_result.resolution != null);
    releaseAsyncIteratorClose(&adapter, &close_result);
    releaseAsyncIteratorClose(&adapter, &close_result);
    try std.testing.expectEqual(@as(usize, 2), state.releases);
    try std.testing.expectEqual(@as(usize, 1), state.get_calls);
    try std.testing.expectEqual(@as(usize, 1), state.next_calls);
    try std.testing.expectEqual(@as(usize, 1), state.close_calls);
    try std.testing.expectEqual(IteratorCompletion.normal, state.last_completion);
}

test "async iterator close preserves abrupt completion identity and Unsupported" {
    const State = struct {
        close_calls: usize = 0,
        completion: IteratorCompletion = .normal,
        exception: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: Value, completion: IteratorCompletion) Error!AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.close_calls += 1;
            state.completion = completion;
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.exception;
        }
    };

    var exception_marker: u8 = 0;
    var iterator_marker: u8 = 0;
    var state = State{ .exception = .{ .handle = @ptrCast(&exception_marker) } };
    const iterator = Value{ .handle = @ptrCast(&iterator_marker) };
    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, asyncIteratorClose(&unsupported, iterator, .abrupt));

    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .asyncIteratorClose = Mock.close,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, asyncIteratorClose(&adapter, iterator, .abrupt));
    try std.testing.expectEqual(IteratorCompletion.abrupt, state.completion);
    const observed = observeException(&adapter, error.Exception);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observed.value.?.handle));
    try std.testing.expectEqual(@as(usize, 1), state.close_calls);
}

test "own property and prototype capabilities stay host-defined" {
    const State = struct {
        own_gets: usize = 0,
        own_releases: usize = 0,
        prototype_releases: usize = 0,
        define_calls: usize = 0,
        set_prototype_calls: usize = 0,
        prevent_calls: usize = 0,
        last_prototype: ?Value = null,
        object: Value,
        property: Value,
        prototype: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn own(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.own_gets += 1;
            return .{ .value = state.property, .lifetime = .owned, .release = releaseOwn };
        }
        fn releaseOwn(userdata: *anyopaque, _: *const PropertyResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.own_releases += 1;
        }
        fn hasOwn(_: *anyopaque, _: Value, _: OwnPropertyKey) Error!bool {
            return true;
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.define_calls += 1;
            return descriptor.value != null and descriptor.writable == true;
        }
        fn prototype(userdata: *anyopaque, _: Value) Error!PrototypeResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .prototype = state.prototype, .lifetime = .owned, .release = releasePrototype };
        }
        fn releasePrototype(userdata: *anyopaque, _: *const PrototypeResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.prototype_releases += 1;
        }
        fn setPrototype(userdata: *anyopaque, _: Value, next_prototype: ?Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.set_prototype_calls += 1;
            state.last_prototype = next_prototype;
            return true;
        }
        fn extensible(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn prevent(userdata: *anyopaque, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.prevent_calls += 1;
            return true;
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 0;
    var prototype_marker: u8 = 0;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .property = .{ .handle = @ptrCast(&property_marker) },
        .prototype = .{ .handle = @ptrCast(&prototype_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getOwnProperty = Mock.own,
        .hasOwnProperty = Mock.hasOwn,
        .defineOwnProperty = Mock.define,
        .getPrototypeOf = Mock.prototype,
        .setPrototypeOf = Mock.setPrototype,
        .isExtensible = Mock.extensible,
        .preventExtensions = Mock.prevent,
    };

    var own = try getOwnProperty(&adapter, state.object, .{ .string = "own" });
    try std.testing.expectEqual(@intFromPtr(state.property.handle), @intFromPtr(own.value.handle));
    releasePropertyResult(&adapter, &own);
    try std.testing.expectEqual(@as(usize, 1), state.own_gets);
    try std.testing.expectEqual(@as(usize, 1), state.own_releases);
    try std.testing.expect(try hasOwnProperty(&adapter, state.object, .{ .string = "own" }));

    const descriptor = PropertyDescriptor{ .value = state.property, .writable = true, .enumerable = true };
    try std.testing.expect(try defineOwnProperty(&adapter, state.object, .{ .string = "own" }, descriptor));
    try std.testing.expectError(error.TypeError, defineOwnProperty(&adapter, state.object, .{ .string = "bad" }, .{
        .value = state.property,
        .getter = state.property,
    }));
    try std.testing.expectEqual(@as(usize, 1), state.define_calls);

    var prototype = try getPrototypeOf(&adapter, state.object);
    try std.testing.expectEqual(@intFromPtr(state.prototype.handle), @intFromPtr(prototype.prototype.?.handle));
    releasePrototypeResult(&adapter, &prototype);
    releasePrototypeResult(&adapter, &prototype);
    try std.testing.expectEqual(@as(usize, 1), state.prototype_releases);
    try std.testing.expect(try setPrototypeOf(&adapter, state.object, null));
    try std.testing.expect(state.last_prototype == null);
    try std.testing.expect(try isExtensible(&adapter, state.object));
    try std.testing.expect(try preventExtensions(&adapter, state.object));
    try std.testing.expectEqual(@as(usize, 1), state.set_prototype_calls);
    try std.testing.expectEqual(@as(usize, 1), state.prevent_calls);

    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, getOwnProperty(&unsupported, state.object, .{ .string = "own" }));
    try std.testing.expectError(error.Unsupported, getPrototypeOf(&unsupported, state.object));
    try std.testing.expectError(error.Unsupported, preventExtensions(&unsupported, state.object));
}

test "unified collection dispatch validates method shapes and cleans results" {
    const State = struct {
        calls: usize = 0,
        releases: usize = 0,
        exception: Value,
        object: Value,
        value: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn releaseLookup(userdata: *anyopaque, _: *const KeyedCollectionLookup) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn dispatch(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, method: KeyedCollectionMethod, arguments: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            _ = arguments;
            return switch (method) {
                .size => .{ .size = if (kind == .maplike) 2 else 3 },
                .get => .{ .lookup = .{ .found = true, .value = state.value, .release = releaseLookup } },
                .has, .delete => .{ .boolean = true },
                .set, .add => .{ .receiver = object },
                .clear, .for_each => .undefined,
                .keys, .values, .entries, .iterator => .{ .items = .{
                    .kind = kind,
                    .iteration = switch (method) {
                        .keys => .keys,
                        .values => .values,
                        .entries => .entries,
                        .iterator => if (kind == .maplike) .entries else .values,
                        else => unreachable,
                    },
                    .entries = &.{},
                } },
            };
        }
        fn failing(_: *anyopaque, _: KeyedCollectionKind, _: Value, _: KeyedCollectionMethod, _: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            return error.Exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.exception;
        }
    };

    var object_marker: u8 = 0;
    var value_marker: u8 = 0;
    var exception_marker: u8 = 0;
    var state = State{
        .exception = .{ .handle = @ptrCast(&exception_marker) },
        .object = .{ .handle = @ptrCast(&object_marker) },
        .value = .{ .handle = @ptrCast(&value_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionDispatch = Mock.dispatch,
        .exceptionValue = Mock.exception,
    };

    var lookup = try keyedCollectionDispatch(&adapter, .maplike, state.object, .get, .{ .key = state.value });
    try std.testing.expectEqual(KeyedCollectionMethodResult.lookup, std.meta.activeTag(lookup));
    releaseKeyedCollectionMethodResult(&adapter, &lookup);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    const receiver = try keyedCollectionDispatch(&adapter, .setlike, state.object, .add, .{ .value = state.value });
    try std.testing.expectEqual(@intFromPtr(state.object.handle), @intFromPtr(receiver.receiver.handle));
    _ = try keyedCollectionDispatch(&adapter, .maplike, state.object, .size, .{});
    _ = try keyedCollectionDispatch(&adapter, .setlike, state.object, .entries, .{});
    try std.testing.expectError(error.Unsupported, keyedCollectionDispatch(&adapter, .setlike, state.object, .get, .{ .key = state.value }));
    try std.testing.expectError(error.TypeError, keyedCollectionDispatch(&adapter, .maplike, state.object, .get, .{}));
    try std.testing.expectEqual(@as(usize, 4), state.calls);

    const failing = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionDispatch = Mock.failing,
        .exceptionValue = Mock.exception,
    };
    try std.testing.expectError(error.Exception, keyedCollectionDispatch(&failing, .maplike, state.object, .clear, .{}));
    const observed = observeException(&failing, error.Exception);
    try std.testing.expectEqual(@intFromPtr(state.exception.handle), @intFromPtr(observed.value.?.handle));
}

test "runtime WHATWG #L12212 #L12247 #L12257 #L12268 #L12282 #L12419 #L12524 #L12533 #L12541 #L12549 #L12566 partial collection dispatch falls back to typed maplike and setlike algorithms" {
    const State = struct {
        object: Value,
        key: Value,
        value: Value,
        map_entries: [1]KeyedCollectionEntry,
        set_entries: [1]KeyedCollectionEntry,
        dispatch_calls: usize = 0,
        for_each_calls: usize = 0,
        clear_calls: usize = 0,
    };
    const Mock = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn dispatch(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: KeyedCollectionMethod, _: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            state(userdata).dispatch_calls += 1;
            return error.Unsupported;
        }
        fn size(_: *anyopaque, kind: KeyedCollectionKind, _: Value) Error!usize {
            return if (kind == .maplike) 2 else 1;
        }
        fn getValue(userdata: *anyopaque, _: Value, _: Value) Error!KeyedCollectionLookup {
            return .{ .found = true, .value = state(userdata).value };
        }
        fn has(_: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            return true;
        }
        fn set(_: *anyopaque, _: Value, _: Value, _: Value) Error!void {}
        fn add(_: *anyopaque, _: Value, _: Value) Error!void {}
        fn delete(_: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            return true;
        }
        fn clear(userdata: *anyopaque, _: KeyedCollectionKind, _: Value) Error!void {
            state(userdata).clear_calls += 1;
        }
        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state_value = state(userdata);
            return .{
                .kind = kind,
                .iteration = iteration,
                .entries = if (kind == .maplike) state_value.map_entries[0..] else state_value.set_entries[0..],
            };
        }
        fn forEach(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value, _: ?Value) Error!void {
            state(userdata).for_each_calls += 1;
        }
    };

    var object_marker: u8 = 0;
    var key_marker: u8 = 0;
    var value_marker: u8 = 0;
    var callback_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const key = Value{ .handle = @ptrCast(&key_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const callback = Value{ .handle = @ptrCast(&callback_marker) };
    var state = State{
        .object = object,
        .key = key,
        .value = value,
        .map_entries = .{.{ .key = key, .value = value }},
        .set_entries = .{.{ .key = value, .value = value }},
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .keyedCollectionDispatch = Mock.dispatch,
        .keyedCollectionSize = Mock.size,
        .keyedCollectionGet = Mock.getValue,
        .keyedCollectionHas = Mock.has,
        .keyedCollectionSet = Mock.set,
        .keyedCollectionAdd = Mock.add,
        .keyedCollectionDelete = Mock.delete,
        .keyedCollectionClear = Mock.clear,
        .keyedCollectionItems = Mock.items,
        .keyedCollectionForEach = Mock.forEach,
    };

    const map_size = try keyedCollectionDispatch(&adapter, .maplike, object, .size, .{});
    try std.testing.expectEqual(@as(usize, 2), map_size.size);
    var lookup = try keyedCollectionDispatch(&adapter, .maplike, object, .get, .{ .key = key });
    try std.testing.expect(lookup.lookup.found);
    releaseKeyedCollectionMethodResult(&adapter, &lookup);
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .has, .{ .key = key });
    const map_receiver = try keyedCollectionDispatch(&adapter, .maplike, object, .set, .{ .key = key, .value = value });
    try std.testing.expect(sameValue(object, map_receiver.receiver));
    var map_iterator = try keyedCollectionDispatch(&adapter, .maplike, object, .iterator, .{});
    try std.testing.expectEqual(KeyedCollectionIteration.entries, map_iterator.items.iteration);
    releaseKeyedCollectionMethodResult(&adapter, &map_iterator);
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .delete, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .clear, .{});
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .for_each, .{ .callback = callback });

    const set_size = try keyedCollectionDispatch(&adapter, .setlike, object, .size, .{});
    try std.testing.expectEqual(@as(usize, 1), set_size.size);
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .has, .{ .key = value });
    const set_receiver = try keyedCollectionDispatch(&adapter, .setlike, object, .add, .{ .value = value });
    try std.testing.expect(sameValue(object, set_receiver.receiver));
    var set_iterator = try keyedCollectionDispatch(&adapter, .setlike, object, .iterator, .{});
    try std.testing.expectEqual(KeyedCollectionIteration.values, set_iterator.items.iteration);
    releaseKeyedCollectionMethodResult(&adapter, &set_iterator);
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .delete, .{ .key = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .clear, .{});
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .for_each, .{ .callback = callback, .this_value = object });

    try std.testing.expectEqual(@as(usize, 15), state.dispatch_calls);
    try std.testing.expectEqual(@as(usize, 2), state.for_each_calls);
    try std.testing.expectEqual(@as(usize, 2), state.clear_calls);
}

test "promise observer cancellation blocks late settlement and mismatched registration" {
    const State = struct {
        releases: usize = 0,
        registrations: usize = 0,
        callbacks: usize = 0,
        foreign: ?*PromiseObserver = null,
        promise: Value,
        value: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn observe(userdata: *anyopaque, _: Value, _: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.registrations += 1;
            return .{ .release = releaseRegistration };
        }
        fn observeForeign(userdata: *anyopaque, _: Value, _: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.registrations += 1;
            return .{ .observer = state.foreign, .release = releaseRegistration };
        }
        fn releaseRegistration(userdata: *anyopaque, _: ?Value) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn releaseSettlement(userdata: *anyopaque, _: *const PromiseSettlement) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn onSettlement(userdata: *anyopaque, _: PromiseSettlement) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.callbacks += 1;
        }
    };

    var promise_marker: u8 = 0;
    var value_marker: u8 = 0;
    var state = State{
        .promise = .{ .handle = @ptrCast(&promise_marker) },
        .value = .{ .handle = @ptrCast(&value_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseObserve = Mock.observe,
    };
    var observer = PromiseObserver{ .adapter = &adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.onSettlement };
    var registration = try observePromise(&adapter, state.promise, &observer);
    releasePromiseObservation(&adapter, &registration);
    try std.testing.expectError(error.TypeError, observer.deliver(.{ .state = .fulfilled, .value = state.value, .release = Mock.releaseSettlement }));
    try std.testing.expectEqual(@as(usize, 0), state.callbacks);
    try std.testing.expectEqual(@as(usize, 2), state.releases);

    var foreign = PromiseObserver{ .adapter = &adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.onSettlement };
    state.foreign = &foreign;
    const foreign_adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseObserve = Mock.observeForeign,
    };
    var second = PromiseObserver{ .adapter = &foreign_adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.onSettlement };
    try std.testing.expectError(error.TypeError, observePromise(&foreign_adapter, state.promise, &second));
    try std.testing.expect(!second.registered);
    try std.testing.expectEqual(@as(usize, 2), state.registrations);
    try std.testing.expectEqual(@as(usize, 3), state.releases);
}

test "descriptor lookup and legacy presence keep host algorithms distinct" {
    const State = struct {
        descriptor_releases: usize = 0,
        indexed_has_calls: usize = 0,
        named_has_calls: usize = 0,
        object: Value,
        property: Value,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn descriptor(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return switch (key) {
                .string => |name| if (std.mem.eql(u8, name, "present")) .{
                    .found = true,
                    .descriptor = .{ .value = state.property, .writable = true, .enumerable = true },
                    .lifetime = .owned,
                    .release = releaseDescriptor,
                } else .{},
                .symbol => .{},
            };
        }
        fn releaseDescriptor(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.descriptor_releases += 1;
        }
        fn indexedHas(userdata: *anyopaque, _: Value, index: u32) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.indexed_has_calls += 1;
            return index == 7;
        }
        fn namedHas(userdata: *anyopaque, _: Value, name: PropertyKey) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.named_has_calls += 1;
            return std.mem.eql(u8, name, "visible");
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 0;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .property = .{ .handle = @ptrCast(&property_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .getOwnPropertyDescriptor = Mock.descriptor,
        .legacyIndexedHas = Mock.indexedHas,
        .legacyNamedHas = Mock.namedHas,
    };

    var present = try getOwnPropertyDescriptor(&adapter, state.object, .{ .string = "present" });
    try std.testing.expect(present.found);
    try std.testing.expect(present.descriptor.?.writable.?);
    releasePropertyDescriptorResult(&adapter, &present);
    releasePropertyDescriptorResult(&adapter, &present);
    try std.testing.expectEqual(@as(usize, 1), state.descriptor_releases);

    const missing = try getOwnPropertyDescriptor(&adapter, state.object, .{ .string = "missing" });
    try std.testing.expect(!missing.found);
    try std.testing.expect(missing.descriptor == null);

    try std.testing.expect(try legacyHas(&adapter, state.object, .{ .indexed = 7 }));
    try std.testing.expect(!(try legacyHas(&adapter, state.object, .{ .indexed = 8 })));
    try std.testing.expect(try legacyHas(&adapter, state.object, .{ .named = "visible" }));
    try std.testing.expect(!(try legacyHas(&adapter, state.object, .{ .named = "hidden" })));
    try std.testing.expectEqual(@as(usize, 2), state.indexed_has_calls);
    try std.testing.expectEqual(@as(usize, 2), state.named_has_calls);

    const unsupported = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, getOwnPropertyDescriptor(&unsupported, state.object, .{ .string = "x" }));
    try std.testing.expectError(error.Unsupported, legacyHas(&unsupported, state.object, .{ .indexed = 0 }));
}

test "collection dispatch validates forEach callability and setlike entries" {
    const State = struct {
        callable: bool = false,
        dispatch_calls: usize = 0,
        releases: usize = 0,
        object: Value,
        key: Value,
        other: Value,
        entries: [1]KeyedCollectionEntry = undefined,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(userdata: *anyopaque, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.callable;
        }
        fn releaseItems(userdata: *anyopaque, _: []const KeyedCollectionEntry) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
        }
        fn dispatch(userdata: *anyopaque, _: KeyedCollectionKind, object: Value, method: KeyedCollectionMethod, _: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.dispatch_calls += 1;
            return switch (method) {
                .for_each => .undefined,
                .entries => .{ .items = .{
                    .kind = .setlike,
                    .iteration = .entries,
                    .entries = state.entries[0..],
                    .release = releaseItems,
                } },
                .add => .{ .receiver = object },
                else => error.Unsupported,
            };
        }
    };

    // Keep the opaque handles observably distinct in ReleaseSafe as well as
    // Debug. Separate zero-valued locals may be coalesced by the optimizer;
    // allocator-owned addresses are part of this test's identity contract.
    const markers = try std.testing.allocator.alloc(u8, 4);
    defer std.testing.allocator.free(markers);
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .key = .{ .handle = @ptrCast(&markers[1]) },
        .other = .{ .handle = @ptrCast(&markers[2]) },
    };
    state.entries[0] = .{ .key = state.key, .value = state.other };
    const callback = Value{ .handle = @ptrCast(&markers[3]) };
    try std.testing.expect(!sameValue(state.key, state.other));
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .keyedCollectionDispatch = Mock.dispatch,
    };

    try std.testing.expectError(error.TypeError, keyedCollectionDispatch(&adapter, .setlike, state.object, .for_each, .{ .callback = callback }));
    try std.testing.expectEqual(@as(usize, 0), state.dispatch_calls);
    state.callable = true;
    try std.testing.expectEqual(KeyedCollectionMethodResult.undefined, std.meta.activeTag(try keyedCollectionDispatch(&adapter, .setlike, state.object, .for_each, .{ .callback = callback })));
    try std.testing.expectEqual(@as(usize, 1), state.dispatch_calls);

    try std.testing.expectError(error.TypeError, keyedCollectionDispatch(&adapter, .setlike, state.object, .entries, .{}));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 2), state.dispatch_calls);
}

test "own key cleanup is reentrant-safe" {
    const State = struct {
        releases: usize = 0,
        reentered: bool = false,
        adapter: ?*const Adapter = null,
        keys: ?*OwnPropertyKeys = null,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn release(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.releases += 1;
            if (!state.reentered) {
                state.reentered = true;
                releaseOwnPropertyKeys(state.adapter.?, state.keys.?);
            }
        }
    };

    var state = State{};
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    var keys = OwnPropertyKeys{
        .keys = &.{.{ .string = &[_]u8{'x'} }},
        .lifetime = .owned,
        .release = Mock.release,
    };
    state.adapter = &adapter;
    state.keys = &keys;
    releaseOwnPropertyKeys(&adapter, &keys);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expect(keys.release == null);
    try std.testing.expectEqual(@as(usize, 0), keys.keys.len);
}

test "host boundary validates descriptor prototype promise and engine-only capabilities" {
    const State = struct {
        callable: bool = false,
        define_calls: usize = 0,
        set_prototype_calls: usize = 0,
        descriptor_releases: usize = 0,
        prototype_releases: usize = 0,
        promise_releases: usize = 0,
        collection_get_calls: usize = 0,
        object: Value,
        primitive: Value,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (@intFromPtr(value.handle) == @intFromPtr(state.primitive.handle)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(userdata: *anyopaque, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.callable;
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: PropertyDescriptor) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.define_calls += 1;
            return true;
        }
        fn descriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyDescriptorResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{
                .found = true,
                .descriptor = .{ .getter = state.object },
                .release = releaseDescriptor,
            };
        }
        fn releaseDescriptor(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.descriptor_releases += 1;
        }
        fn prototype(userdata: *anyopaque, _: Value) Error!PrototypeResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .prototype = state.primitive, .release = releasePrototype };
        }
        fn releasePrototype(userdata: *anyopaque, _: *const PrototypeResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.prototype_releases += 1;
        }
        fn setPrototype(userdata: *anyopaque, _: Value, _: ?Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.set_prototype_calls += 1;
            return true;
        }
        fn invalidPromise(userdata: *anyopaque, _: Value) Error!PromiseResolution {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .promise = state.primitive, .release = releasePromise };
        }
        fn invalidAsyncClose(userdata: *anyopaque, _: Value, _: IteratorCompletion) Error!AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .status = .closed, .resolution = .{ .promise = state.primitive, .release = releasePromise } };
        }
        fn releasePromise(userdata: *anyopaque, _: *const PromiseResolution) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.promise_releases += 1;
        }
        fn collectionGet(userdata: *anyopaque, _: Value, _: Value) Error!KeyedCollectionLookup {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.collection_get_calls += 1;
            return .{};
        }
    };

    var object_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .primitive = .{ .handle = @ptrCast(&primitive_marker) },
    };
    const object = state.object;
    const primitive = state.primitive;
    const base = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .defineOwnProperty = Mock.define,
        .getOwnPropertyDescriptor = Mock.descriptor,
        .getPrototypeOf = Mock.prototype,
        .setPrototypeOf = Mock.setPrototype,
        .promiseResolve = Mock.invalidPromise,
        .asyncIteratorNext = Mock.invalidPromise,
        .asyncIteratorClose = Mock.invalidAsyncClose,
        .keyedCollectionGet = Mock.collectionGet,
    };

    const accessor = PropertyDescriptor{ .getter = object };
    try std.testing.expectError(error.Unsupported, defineOwnProperty(&base, object, .{ .string = "accessor" }, accessor));
    try std.testing.expectEqual(@as(usize, 0), state.define_calls);
    try std.testing.expectError(error.Unsupported, getOwnPropertyDescriptor(&base, object, .{ .string = "accessor" }));
    try std.testing.expectEqual(@as(usize, 1), state.descriptor_releases);

    var non_callable = base;
    non_callable.isCallable = Mock.callable;
    try std.testing.expectError(error.TypeError, defineOwnProperty(&non_callable, object, .{ .string = "accessor" }, accessor));
    state.callable = true;
    try std.testing.expect(try defineOwnProperty(&non_callable, object, .{ .string = "accessor" }, accessor));
    try std.testing.expectEqual(@as(usize, 1), state.define_calls);

    try std.testing.expectError(error.TypeError, getPrototypeOf(&base, object));
    try std.testing.expectEqual(@as(usize, 1), state.prototype_releases);
    try std.testing.expectError(error.TypeError, setPrototypeOf(&base, object, primitive));
    try std.testing.expectEqual(@as(usize, 0), state.set_prototype_calls);

    try std.testing.expectError(error.TypeError, resolvePromise(&base, object));
    try std.testing.expectError(error.TypeError, asyncIteratorNext(&base, object));
    try std.testing.expectError(error.TypeError, asyncIteratorClose(&base, object, .normal));
    try std.testing.expectEqual(@as(usize, 3), state.promise_releases);

    try std.testing.expectError(error.Unsupported, keyedCollectionGet(&base, .setlike, object, primitive));
    try std.testing.expectEqual(@as(usize, 0), state.collection_get_calls);
}

test "runtime WHATWG #L14162 legacy platform PreventExtensions stays extensible while preserving boundaries and cleanup" {
    const State = struct {
        descriptor_releases: usize = 0,
        key_releases: usize = 0,
        define_calls: usize = 0,
        prevent_calls: usize = 0,
        visibility_calls: usize = 0,
        observe_calls: usize = 0,
        object: Value,
        primitive: Value,
        promise: Value,
        keys: []const OwnPropertyKey,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (@intFromPtr(value.handle) == @intFromPtr(state.primitive.handle)) return .number;
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn descriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyDescriptorResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{
                .found = true,
                .descriptor = .{ .value = state.object, .writable = true },
                .lifetime = .owned,
                .release = releaseDescriptor,
            };
        }
        fn descriptorWithVisibility(userdata: *anyopaque, object: Value, key: OwnPropertyKey, _: bool) Error!PropertyDescriptorResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.visibility_calls += 1;
            return descriptor(userdata, object, key);
        }
        fn releaseDescriptor(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.descriptor_releases += 1;
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: PropertyDescriptor) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.define_calls += 1;
            return true;
        }
        fn prevent(userdata: *anyopaque, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.prevent_calls += 1;
            return error.Unsupported;
        }
        fn keys(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{
                .keys = state.keys,
                .lifetime = .owned,
                .release = releaseKeys,
            };
        }
        fn releaseKeys(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.key_releases += 1;
        }
        fn observe(userdata: *anyopaque, _: Value, _: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.observe_calls += 1;
            return .{};
        }
        fn onSettlement(_: *anyopaque, _: PromiseSettlement) Error!void {
            return;
        }
    };

    var object_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    var promise_marker: u8 = 0;
    const legacy_keys = [_]OwnPropertyKey{ .{ .string = "indexed" }, .{ .symbol = .{ .handle = @ptrCast(&object_marker) } } };
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .primitive = .{ .handle = @ptrCast(&primitive_marker) },
        .promise = .{ .handle = @ptrCast(&promise_marker) },
        .keys = &legacy_keys,
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .legacyGetOwnProperty = Mock.descriptor,
        .legacyDefineOwnProperty = Mock.define,
        .legacyPreventExtensions = Mock.prevent,
        .legacyOwnPropertyKeys = Mock.keys,
        .promiseObserve = Mock.observe,
    };

    var descriptor = try legacyGetOwnProperty(&adapter, state.object, .{ .string = "indexed" });
    try std.testing.expect(descriptor.found);
    releasePropertyDescriptorResult(&adapter, &descriptor);
    releasePropertyDescriptorResult(&adapter, &descriptor);
    try std.testing.expectEqual(@as(usize, 1), state.descriptor_releases);

    var visibility_adapter = adapter;
    visibility_adapter.legacyGetOwnProperty = null;
    visibility_adapter.legacyGetOwnPropertyWithVisibility = Mock.descriptorWithVisibility;
    var visibility_descriptor = try legacyGetOwnProperty(&visibility_adapter, state.object, .{ .string = "indexed" });
    releasePropertyDescriptorResult(&visibility_adapter, &visibility_descriptor);
    var ignored_descriptor = try legacyGetOwnPropertyIgnoringNamed(&visibility_adapter, state.object, .{ .string = "named" }, true);
    releasePropertyDescriptorResult(&visibility_adapter, &ignored_descriptor);
    try std.testing.expectEqual(@as(usize, 2), state.visibility_calls);

    try std.testing.expect(try legacyDefineOwnProperty(&adapter, state.object, .{ .string = "indexed" }, .{ .value = state.object }));
    try std.testing.expect(!(try legacyPreventExtensions(&adapter, state.object)));
    try std.testing.expectEqual(@as(usize, 1), state.define_calls);
    try std.testing.expectEqual(@as(usize, 0), state.prevent_calls);

    var keys = try legacyOwnPropertyKeys(&adapter, state.object);
    try std.testing.expectEqual(@as(usize, 2), keys.keys.len);
    try std.testing.expectEqualStrings("indexed", keys.keys[0].string);
    releaseOwnPropertyKeys(&adapter, &keys);
    try std.testing.expectEqual(@as(usize, 1), state.key_releases);

    var observer = PromiseObserver{ .adapter = &adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.onSettlement };
    try std.testing.expectError(error.TypeError, observePromise(&adapter, state.primitive, &observer));
    try std.testing.expectEqual(@as(usize, 0), state.observe_calls);
    var registration = try observePromise(&adapter, state.promise, &observer);
    try std.testing.expectEqual(@as(usize, 1), state.observe_calls);
    releasePromiseObservation(&adapter, &registration);

    const ordinary_only = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
    };
    try std.testing.expectError(error.Unsupported, legacyGetOwnProperty(&ordinary_only, state.object, .{ .string = "x" }));
    try std.testing.expectError(error.Unsupported, legacyDefineOwnProperty(&ordinary_only, state.object, .{ .string = "x" }, .{}));
    try std.testing.expect(!(try legacyPreventExtensions(&ordinary_only, state.object)));
    try std.testing.expectError(error.Unsupported, legacyOwnPropertyKeys(&ordinary_only, state.object));
}

test "runtime whatwg.sections.js-maplike whatwg.sections.js-setlike whatwg.sections.js-asynchronous-iterable whatwg.js_type_mapping_sections.js-promise whatwg.algorithm_blocks.js-to-buffer-source rejects malformed host contracts" {
    const State = struct {
        key_releases: usize = 0,
        object: Value,
        primitive: Value,
        duplicate_keys: []const OwnPropertyKey,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            if (sameValue(value, state.primitive)) return .number;
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn duplicateKeys(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .keys = state.duplicate_keys, .release = releaseKeys };
        }
        fn releaseKeys(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.key_releases += 1;
        }
        fn primitiveIterator(userdata: *anyopaque, _: Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            return state.primitive;
        }
        fn closeWithoutPromise(_: *anyopaque, _: Value, _: IteratorCompletion) Error!AsyncIteratorCloseResult {
            return .{ .status = .closed };
        }
    };

    var object_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const primitive = Value{ .handle = @ptrCast(&primitive_marker) };
    const duplicate_keys = [_]OwnPropertyKey{ .{ .string = "same" }, .{ .string = "same" } };
    var state = State{ .object = object, .primitive = primitive, .duplicate_keys = &duplicate_keys };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .ownPropertyKeys = Mock.duplicateKeys,
        .legacyOwnPropertyKeys = Mock.duplicateKeys,
        .getIterator = Mock.primitiveIterator,
        .getAsyncIterator = Mock.primitiveIterator,
        .asyncIteratorClose = Mock.closeWithoutPromise,
    };

    try std.testing.expectError(error.TypeError, ownPropertyKeys(&adapter, object));
    try std.testing.expectError(error.TypeError, legacyOwnPropertyKeys(&adapter, object));
    try std.testing.expectEqual(@as(usize, 2), state.key_releases);
    try std.testing.expectError(error.TypeError, getIterator(&adapter, object));
    try std.testing.expectError(error.TypeError, getAsyncIterator(&adapter, object));
    try std.testing.expectError(error.TypeError, asyncIteratorClose(&adapter, object, .normal));
    try std.testing.expectError(error.TypeError, validateBufferSource(.{
        .kind = .array_buffer_view,
        .bytes = &.{},
        .byte_length = 1,
        .detached = true,
        .shared = true,
    }));
}

test "runtime whatwg.sections.js-maplike and whatwg.sections.js-setlike expose the full method surface" {
    const State = struct {
        object: Value,
        callback: Value,
        map_entries: []const KeyedCollectionEntry,
        set_entries: []const KeyedCollectionEntry,
        dispatches: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            return sameValue(value, state.callback);
        }
        fn dispatch(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, method: KeyedCollectionMethod, arguments: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.dispatches += 1;
            const entries = if (kind == .maplike) state.map_entries else state.set_entries;
            return switch (method) {
                .size => .{ .size = if (kind == .maplike) 2 else 1 },
                .get => .{ .lookup = .{ .found = true, .value = arguments.key } },
                .has => .{ .boolean = true },
                .set, .add => .{ .receiver = object },
                .delete => .{ .boolean = true },
                .clear, .for_each => .undefined,
                .keys => .{ .items = .{ .kind = kind, .iteration = .keys, .entries = entries } },
                .values => .{ .items = .{ .kind = kind, .iteration = .values, .entries = entries } },
                .entries => .{ .items = .{ .kind = kind, .iteration = .entries, .entries = entries } },
                .iterator => .{ .items = .{ .kind = kind, .iteration = if (kind == .maplike) .entries else .values, .entries = entries } },
            };
        }
    };
    var object_marker: u8 = 0;
    var callback_marker: u8 = 0;
    var key_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const callback = Value{ .handle = @ptrCast(&callback_marker) };
    const key = Value{ .handle = @ptrCast(&key_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const map_entries = [_]KeyedCollectionEntry{.{ .key = key, .value = value }};
    const set_entries = [_]KeyedCollectionEntry{.{ .key = value, .value = value }};
    var state = State{ .object = object, .callback = callback, .map_entries = &map_entries, .set_entries = &set_entries };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .keyedCollectionDispatch = Mock.dispatch,
    };
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .size, .{});
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .get, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .has, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .set, .{ .key = key, .value = value });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .delete, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .clear, .{});
    var map_keys = try keyedCollectionKeys(&adapter, .maplike, object);
    defer releaseKeyedCollectionItems(&adapter, &map_keys);
    var map_values = try keyedCollectionValues(&adapter, .maplike, object);
    defer releaseKeyedCollectionItems(&adapter, &map_values);
    var map_entries_result = try keyedCollectionEntries(&adapter, .maplike, object);
    defer releaseKeyedCollectionItems(&adapter, &map_entries_result);
    try keyedCollectionForEach(&adapter, .maplike, object, callback, null);
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .size, .{});
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .has, .{ .key = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .add, .{ .value = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .delete, .{ .key = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .clear, .{});
    var set_keys = try keyedCollectionKeys(&adapter, .setlike, object);
    defer releaseKeyedCollectionItems(&adapter, &set_keys);
    var set_values = try keyedCollectionValues(&adapter, .setlike, object);
    defer releaseKeyedCollectionItems(&adapter, &set_values);
    var set_entries_result = try keyedCollectionEntries(&adapter, .setlike, object);
    defer releaseKeyedCollectionItems(&adapter, &set_entries_result);
    try keyedCollectionForEach(&adapter, .setlike, object, callback, object);
    try std.testing.expectEqual(@as(usize, 19), state.dispatches);
    try std.testing.expectError(error.Unsupported, keyedCollectionGet(&adapter, .setlike, object, value));
    try std.testing.expectError(error.Unsupported, keyedCollectionSet(&adapter, .setlike, object, value, value));
    try std.testing.expectError(error.Unsupported, keyedCollectionAdd(&adapter, .maplike, object, value));
}

test "runtime whatwg.sections.js-asynchronous-iterable and whatwg.js_type_mapping_sections.js-promise observe close settlement exactly once" {
    const State = struct {
        promise: Value,
        reason: Value,
        token: Value,
        close_calls: usize = 0,
        observe_calls: usize = 0,
        resolution_releases: usize = 0,
        settlement_releases: usize = 0,
        registration_releases: usize = 0,
        settlements: usize = 0,
        last_state: ?PromiseState = null,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: Value, _: IteratorCompletion) Error!AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.close_calls += 1;
            return .{ .status = .closed, .resolution = .{ .promise = state.promise, .release = releaseResolution } };
        }
        fn observe(userdata: *anyopaque, _: Value, observer: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.observe_calls += 1;
            try observer.deliver(.{ .state = .rejected, .value = state.reason, .release = releaseSettlement });
            return .{ .observer = observer, .token = state.token, .release = releaseRegistration };
        }
        fn releaseResolution(userdata: *anyopaque, _: *const PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).resolution_releases += 1;
        }
        fn releaseSettlement(userdata: *anyopaque, _: *const PromiseSettlement) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).settlement_releases += 1;
        }
        fn releaseRegistration(userdata: *anyopaque, _: ?Value) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).registration_releases += 1;
        }
        fn settlement(userdata: *anyopaque, value: PromiseSettlement) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.settlements += 1;
            state.last_state = value.state;
        }
    };
    var iterator_marker: u8 = 0;
    var promise_marker: u8 = 0;
    var reason_marker: u8 = 0;
    var token_marker: u8 = 0;
    var state = State{ .promise = .{ .handle = @ptrCast(&promise_marker) }, .reason = .{ .handle = @ptrCast(&reason_marker) }, .token = .{ .handle = @ptrCast(&token_marker) } };
    var adapter: Adapter = undefined;
    adapter = .{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call, .asyncIteratorClose = Mock.close, .promiseObserve = Mock.observe };
    var observer = PromiseObserver{ .adapter = &adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.settlement };
    var observation = try observeAsyncIteratorClose(&adapter, .{ .handle = @ptrCast(&iterator_marker) }, .abrupt, &observer);
    try std.testing.expectEqual(IteratorCloseResult.closed, observation.status);
    try std.testing.expect(observation.registration != null);
    try std.testing.expectEqual(PromiseState.rejected, state.last_state.?);
    try std.testing.expectEqual(@as(usize, 1), state.close_calls);
    try std.testing.expectEqual(@as(usize, 1), state.observe_calls);
    try std.testing.expectEqual(@as(usize, 1), state.settlements);
    try std.testing.expectEqual(@as(usize, 1), state.settlement_releases);
    try std.testing.expectEqual(@as(usize, 1), state.resolution_releases);
    releaseAsyncIteratorCloseObservation(&adapter, &observation);
    releaseAsyncIteratorCloseObservation(&adapter, &observation);
    try std.testing.expectEqual(@as(usize, 1), state.registration_releases);
    try std.testing.expectError(error.TypeError, observer.deliver(.{ .state = .fulfilled, .value = state.promise }));
}

test "runtime whatwg.sections.interface-object whatwg.sections.platform-object-setprototypeof and legacy-platform-object boundaries remain explicitly Unsupported" {
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn settlement(_: *anyopaque, _: PromiseSettlement) Error!void {
            return error.Unsupported;
        }
    };
    var marker: u8 = 0;
    var state: u8 = 0;
    const object = Value{ .handle = @ptrCast(&marker) };
    const adapter = Adapter{ .userdata = @ptrCast(&state), .typeOf = Mock.typeOf, .toNumber = Mock.number, .toStringUtf16 = Mock.string, .get = Mock.get, .call = Mock.call };
    var observer = PromiseObserver{ .adapter = &adapter, .userdata = @ptrCast(&state), .onSettlement = Mock.settlement };
    try std.testing.expectError(error.Unsupported, keyedCollectionKeys(&adapter, .maplike, object));
    try std.testing.expectError(error.Unsupported, keyedCollectionValues(&adapter, .setlike, object));
    try std.testing.expectError(error.Unsupported, keyedCollectionEntries(&adapter, .maplike, object));
    try std.testing.expectError(error.Unsupported, keyedCollectionForEach(&adapter, .maplike, object, object, null));
    try std.testing.expectError(error.Unsupported, asyncIteratorNext(&adapter, object));
    try std.testing.expectError(error.Unsupported, asyncIteratorClose(&adapter, object, .normal));
    try std.testing.expectError(error.Unsupported, observeAsyncIteratorClose(&adapter, object, .normal, &observer));
    try std.testing.expectError(error.Unsupported, getOwnProperty(&adapter, object, .{ .string = "x" }));
    try std.testing.expectError(error.Unsupported, getOwnPropertyDescriptor(&adapter, object, .{ .string = "x" }));
    try std.testing.expectError(error.Unsupported, defineOwnProperty(&adapter, object, .{ .string = "x" }, .{ .value = object }));
    try std.testing.expectError(error.Unsupported, getPrototypeOf(&adapter, object));
    try std.testing.expectError(error.Unsupported, setPrototypeOf(&adapter, object, null));
    try std.testing.expectError(error.Unsupported, isExtensible(&adapter, object));
    try std.testing.expectError(error.Unsupported, preventExtensions(&adapter, object));
    try std.testing.expectError(error.Unsupported, legacyGetOwnProperty(&adapter, object, .{ .string = "x" }));
    try std.testing.expectError(error.Unsupported, legacyDefineOwnProperty(&adapter, object, .{ .string = "x" }, .{ .value = object }));
    try std.testing.expect(!(try legacyPreventExtensions(&adapter, object)));
    try std.testing.expectError(error.Unsupported, legacyOwnPropertyKeys(&adapter, object));
}

test "runtime whatwg.sections.js-maplike whatwg.sections.js-setlike typed capabilities satisfy unified dispatch" {
    const State = struct {
        object: Value,
        value: Value,
        entries: []const KeyedCollectionEntry,
        calls: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn size(userdata: *anyopaque, _: KeyedCollectionKind, _: Value) Error!usize {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
            return 2;
        }
        fn getValue(userdata: *anyopaque, _: Value, _: Value) Error!KeyedCollectionLookup {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return .{ .found = true, .value = state.value };
        }
        fn has(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
            return true;
        }
        fn set(userdata: *anyopaque, _: Value, _: Value, _: Value) Error!void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
        }
        fn add(userdata: *anyopaque, _: Value, _: Value) Error!void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
        }
        fn delete(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: Value) Error!bool {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
            return true;
        }
        fn clear(userdata: *anyopaque, _: KeyedCollectionKind, _: Value) Error!void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
        }
        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return .{ .kind = kind, .iteration = iteration, .entries = state.entries };
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
    };

    var object_marker: u8 = 0;
    var key_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const key = Value{ .handle = @ptrCast(&key_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const entries = [_]KeyedCollectionEntry{.{ .key = value, .value = value }};
    var state = State{ .object = object, .value = value, .entries = &entries };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .keyedCollectionSize = Mock.size,
        .keyedCollectionGet = Mock.getValue,
        .keyedCollectionHas = Mock.has,
        .keyedCollectionSet = Mock.set,
        .keyedCollectionAdd = Mock.add,
        .keyedCollectionDelete = Mock.delete,
        .keyedCollectionClear = Mock.clear,
        .keyedCollectionItems = Mock.items,
    };

    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .size, .{});
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .get, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .has, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .set, .{ .key = key, .value = value });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .delete, .{ .key = key });
    _ = try keyedCollectionDispatch(&adapter, .maplike, object, .clear, .{});
    var keys = try keyedCollectionDispatch(&adapter, .maplike, object, .keys, .{});
    defer releaseKeyedCollectionMethodResult(&adapter, &keys);
    var values = try keyedCollectionDispatch(&adapter, .maplike, object, .values, .{});
    defer releaseKeyedCollectionMethodResult(&adapter, &values);
    var entries_result = try keyedCollectionDispatch(&adapter, .maplike, object, .entries, .{});
    defer releaseKeyedCollectionMethodResult(&adapter, &entries_result);
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .size, .{});
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .has, .{ .key = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .add, .{ .value = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .delete, .{ .key = value });
    _ = try keyedCollectionDispatch(&adapter, .setlike, object, .clear, .{});
    try std.testing.expectError(error.Unsupported, keyedCollectionDispatch(&adapter, .maplike, object, .for_each, .{ .callback = object }));
    try std.testing.expectEqual(@as(usize, 14), state.calls);
}

test "runtime whatwg.sections.js-setlike keys and values reject mismatched host pairs with cleanup" {
    const State = struct {
        object: Value,
        entries: []const KeyedCollectionEntry,
        releases: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .kind = kind, .iteration = iteration, .entries = state.entries, .release = releaseItems };
        }
        fn releaseItems(userdata: *anyopaque, _: []const KeyedCollectionEntry) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };

    var object_marker: u8 = 0;
    var key_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const entries = [_]KeyedCollectionEntry{
        .{ .key = .{ .handle = @ptrCast(&key_marker) }, .value = .{ .handle = @ptrCast(&value_marker) } },
    };
    var state = State{ .object = object, .entries = &entries };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionItems = Mock.items,
    };
    try std.testing.expectError(error.TypeError, keyedCollectionKeys(&adapter, .setlike, object));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectError(error.TypeError, keyedCollectionValues(&adapter, .setlike, object));
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "runtime setlike validation uses host SameValueZero for opaque handles" {
    const State = struct {
        object: Value,
        entries: []const KeyedCollectionEntry,
        equivalent: bool = true,
        comparisons: usize = 0,
        releases: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .kind = kind, .iteration = iteration, .entries = state.entries, .release = releaseItems };
        }
        fn sameValueZero(userdata: *anyopaque, _: Value, _: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.comparisons += 1;
            return state.equivalent;
        }
        fn releaseItems(userdata: *anyopaque, _: []const KeyedCollectionEntry) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };

    var object_marker: u8 = 0;
    var first_marker: u8 = 1;
    var second_marker: u8 = 2;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const entries = [_]KeyedCollectionEntry{
        .{ .key = .{ .handle = @ptrCast(&first_marker) }, .value = .{ .handle = @ptrCast(&second_marker) } },
    };
    var state = State{ .object = object, .entries = &entries };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .keyedCollectionItems = Mock.items,
        .keyedCollectionSameValueZero = Mock.sameValueZero,
    };

    var items = try keyedCollectionEntries(&adapter, .setlike, object);
    releaseKeyedCollectionItems(&adapter, &items);
    try std.testing.expectEqual(@as(usize, 1), state.comparisons);
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.equivalent = false;
    try std.testing.expectError(error.TypeError, keyedCollectionValues(&adapter, .setlike, object));
    try std.testing.expectEqual(@as(usize, 2), state.comparisons);
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "runtime large batch typed keyed collections preserve iterator and forEach contracts" {
    const State = struct {
        object: Value,
        callback: Value,
        entries: []const KeyedCollectionEntry,
        item_calls: usize = 0,
        for_each_calls: usize = 0,
        observed_this: ?Value = null,
        observed_callback: ?Value = null,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            const state: *State = @ptrCast(@alignCast(userdata));
            return sameValue(value, state.callback);
        }
        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, _: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.item_calls += 1;
            return .{ .kind = kind, .iteration = iteration, .entries = state.entries };
        }
        fn forEach(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, callback: Value, this_value: ?Value) Error!void {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.for_each_calls += 1;
            state.observed_callback = callback;
            state.observed_this = this_value;
        }
    };

    var object_marker: u8 = 0;
    var callback_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const callback = Value{ .handle = @ptrCast(&callback_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const entries = [_]KeyedCollectionEntry{.{ .key = value, .value = value }};
    var state = State{ .object = object, .callback = callback, .entries = &entries };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .keyedCollectionItems = Mock.items,
        .keyedCollectionForEach = Mock.forEach,
    };

    var map_iterator = try keyedCollectionIterator(&adapter, .maplike, object);
    defer releaseKeyedCollectionItems(&adapter, &map_iterator);
    try std.testing.expectEqual(KeyedCollectionIteration.entries, map_iterator.iteration);
    var set_iterator = try keyedCollectionIterator(&adapter, .setlike, object);
    defer releaseKeyedCollectionItems(&adapter, &set_iterator);
    try std.testing.expectEqual(KeyedCollectionIteration.values, set_iterator.iteration);

    try keyedCollectionForEach(&adapter, .setlike, object, callback, object);
    try std.testing.expectEqual(@as(usize, 3), state.item_calls + state.for_each_calls);
    try std.testing.expectEqual(@as(usize, 1), state.for_each_calls);
    try std.testing.expectEqual(@intFromPtr(callback.handle), @intFromPtr(state.observed_callback.?.handle));
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr(state.observed_this.?.handle));
}

test "runtime large batch unified legacy property dispatch preserves indexed and named boundaries" {
    const State = struct {
        object: Value,
        value: Value,
        calls: usize = 0,
        releases: usize = 0,
        malformed: bool = false,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn release(userdata: *anyopaque, _: *const PropertyResult) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn dispatch(userdata: *anyopaque, _: Value, key: LegacyPropertyKey, operation: LegacyPropertyOperation, _: LegacyPropertyArguments) Error!LegacyPropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            if (state.malformed and operation == .get) return .{ .boolean = true };
            return switch (operation) {
                .get => .{ .property = .{ .value = state.value, .release = release } },
                .has, .delete => .{ .boolean = switch (key) {
                    .indexed => |index| index == 4,
                    .named => |name| std.mem.eql(u8, name, "visible"),
                } },
                .set => .undefined,
            };
        }
    };

    var object_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    var state = State{ .object = object, .value = value };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .legacyPropertyDispatch = Mock.dispatch,
    };

    var property = try legacyPropertyDispatch(&adapter, object, .{ .indexed = 4 }, .get, .{});
    try std.testing.expectEqual(LegacyPropertyResult.property, std.meta.activeTag(property));
    releaseLegacyPropertyResult(&adapter, &property);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    const has_result = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .has, .{});
    try std.testing.expectEqual(LegacyPropertyResult.boolean, std.meta.activeTag(has_result));
    try std.testing.expect(switch (has_result) {
        .boolean => |boolean_value| boolean_value,
        else => false,
    });
    _ = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .set, .{ .value = value });
    try std.testing.expectError(error.TypeError, legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .set, .{}));

    state.malformed = true;
    try std.testing.expectError(error.TypeError, legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .get, .{}));
    try std.testing.expectEqual(@as(usize, 4), state.calls);
}

test "runtime WHATWG #L14065 #L14126 partial legacy property dispatch falls back to typed indexed and named algorithms" {
    const State = struct {
        object: Value,
        value: Value,
        dispatch_calls: usize = 0,
        typed_calls: usize = 0,
    };
    const Mock = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn release(_: *anyopaque, _: *const PropertyResult) void {}
        fn dispatch(userdata: *anyopaque, _: Value, _: LegacyPropertyKey, _: LegacyPropertyOperation, _: LegacyPropertyArguments) Error!LegacyPropertyResult {
            state(userdata).dispatch_calls += 1;
            return error.Unsupported;
        }
        fn getNamed(userdata: *anyopaque, _: Value, _: PropertyKey) Error!PropertyResult {
            const state_value = state(userdata);
            state_value.typed_calls += 1;
            return .{ .value = state_value.value, .release = release };
        }
        fn hasNamed(userdata: *anyopaque, _: Value, _: PropertyKey) Error!bool {
            state(userdata).typed_calls += 1;
            return true;
        }
        fn setNamed(userdata: *anyopaque, _: Value, _: PropertyKey, _: Value) Error!void {
            state(userdata).typed_calls += 1;
        }
        fn deleteNamed(userdata: *anyopaque, _: Value, _: PropertyKey) Error!bool {
            state(userdata).typed_calls += 1;
            return true;
        }
    };

    var object_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    var state = State{ .object = object, .value = value };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .legacyPropertyDispatch = Mock.dispatch,
        .legacyNamedGet = Mock.getNamed,
        .legacyNamedHas = Mock.hasNamed,
        .legacyNamedSet = Mock.setNamed,
        .legacyNamedDelete = Mock.deleteNamed,
    };

    var property = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .get, .{});
    try std.testing.expect(sameValue(property.property.value, value));
    releaseLegacyPropertyResult(&adapter, &property);
    const has_result = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .has, .{});
    try std.testing.expect(has_result.boolean);
    _ = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .set, .{ .value = value });
    const delete_result = try legacyPropertyDispatch(&adapter, object, .{ .named = "visible" }, .delete, .{});
    try std.testing.expect(delete_result.boolean);
    try std.testing.expectEqual(@as(usize, 4), state.dispatch_calls);
    try std.testing.expectEqual(@as(usize, 4), state.typed_calls);
}

test "runtime WHATWG #L14549 observable array preventExtensions stays extensible while validating trap shapes" {
    const State = struct {
        object: Value,
        value: Value,
        keys: []const OwnPropertyKey,
        duplicate_keys: []const OwnPropertyKey,
        calls: usize = 0,
        releases: usize = 0,
        duplicate: bool = false,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn releaseKeys(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn dispatch(userdata: *anyopaque, _: Value, trap: ObservableArrayTrap, arguments: ObservableArrayTrapArguments) Error!ObservableArrayTrapResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return switch (trap) {
                .get => .{ .property = .{ .value = state.value, .release = releaseProperty } },
                .set, .delete_property, .define_property, .has, .prevent_extensions => .{ .boolean = trap == .prevent_extensions or arguments.key != null },
                .get_own_property_descriptor => .{ .descriptor = .{} },
                .own_keys => .{ .keys = .{ .keys = if (state.duplicate) state.duplicate_keys else state.keys, .release = releaseKeys } },
            };
        }
    };

    var object_marker: u8 = 0;
    var value_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const unique_keys = [_]OwnPropertyKey{ .{ .string = "0" }, .{ .string = "length" } };
    const duplicate_keys = [_]OwnPropertyKey{ .{ .string = "0" }, .{ .string = "0" } };
    var state = State{ .object = object, .value = value, .keys = &unique_keys, .duplicate_keys = &duplicate_keys };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .observableArrayDispatch = Mock.dispatch,
    };

    var property = try observableArrayGet(&adapter, object, .{ .string = "0" });
    defer releasePropertyResult(&adapter, &property);
    try std.testing.expect(try observableArraySet(&adapter, object, .{ .string = "0" }, value));
    try std.testing.expect(try observableArrayDeleteProperty(&adapter, object, .{ .string = "0" }));
    try std.testing.expect(try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .value = value }));
    try std.testing.expect(!(try observableArrayHas(&adapter, object, .{ .string = "0" })) == false);
    var descriptor = try observableArrayGetOwnPropertyDescriptor(&adapter, object, .{ .string = "0" });
    defer releasePropertyDescriptorResult(&adapter, &descriptor);
    var keys = try observableArrayOwnPropertyKeys(&adapter, object);
    defer releaseOwnPropertyKeys(&adapter, &keys);
    try std.testing.expect(!(try observableArrayPreventExtensions(&adapter, object)));
    var direct_prevent = try observableArrayDispatch(&adapter, object, .prevent_extensions, .{});
    try std.testing.expect(!direct_prevent.boolean);
    releaseObservableArrayTrapResult(&adapter, &direct_prevent);

    state.duplicate = true;
    try std.testing.expectError(error.TypeError, observableArrayOwnPropertyKeys(&adapter, object));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L13996 #L14225 #L14306 #L14530 #L14549 #L14572 #L14590 legacy and observable array invariants stay explicit at the adapter boundary" {
    const State = struct {
        object: Value,
        primitive: Value,
        value: Value,
        prototype: Value,
        legacy_keys: []const OwnPropertyKey,
        observable_keys: []const OwnPropertyKey,
        malformed_observable_keys: []const OwnPropertyKey,
        visibility_calls: usize = 0,
        define_calls: usize = 0,
        prototype_calls: usize = 0,
        trap_calls: usize = 0,
        releases: usize = 0,
        malformed: bool = false,
        malformed_descriptor: bool = false,
        last_override_built_ins: bool = false,
        last_prototype: ?Value = null,
    };
    const Mock = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn visibility(userdata: *anyopaque, _: Value, name: PropertyKey, options: LegacyPlatformObjectOptions) Error!bool {
            const value_state = state(userdata);
            value_state.visibility_calls += 1;
            value_state.last_override_built_ins = options.override_built_ins;
            return options.supports_named and std.mem.eql(u8, name, "visible");
        }
        fn descriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: bool) Error!PropertyDescriptorResult {
            const value_state = state(userdata);
            return .{
                .found = true,
                .descriptor = .{ .value = value_state.value, .writable = true },
                .release = releaseDescriptor,
            };
        }
        fn releaseDescriptor(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            state(userdata).releases += 1;
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: PropertyDescriptor) Error!bool {
            state(userdata).define_calls += 1;
            return true;
        }
        fn keys(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            const value_state = state(userdata);
            return .{
                .keys = value_state.legacy_keys,
                .release = releaseKeys,
            };
        }
        fn releaseKeys(userdata: *anyopaque, _: []const OwnPropertyKey) void {
            state(userdata).releases += 1;
        }
        fn setPrototype(userdata: *anyopaque, _: Value, prototype: ?Value) Error!bool {
            const value_state = state(userdata);
            value_state.prototype_calls += 1;
            value_state.last_prototype = prototype;
            return true;
        }
        fn observableDispatch(userdata: *anyopaque, _: Value, trap: ObservableArrayTrap, arguments: ObservableArrayTrapArguments) Error!ObservableArrayTrapResult {
            const value_state = state(userdata);
            value_state.trap_calls += 1;
            return switch (trap) {
                .define_property, .delete_property => .{ .boolean = true },
                .get_own_property_descriptor => .{ .descriptor = blk: {
                    const key = arguments.key.?;
                    var result_descriptor: PropertyDescriptor = undefined;
                    if (value_state.malformed_descriptor) {
                        result_descriptor = .{
                            .value = value_state.value,
                            .writable = true,
                            .enumerable = false,
                            .configurable = false,
                        };
                    } else {
                        result_descriptor = switch (key) {
                            .string => |name| if (std.mem.eql(u8, name, "length")) .{
                                .value = value_state.value,
                                .writable = true,
                                .enumerable = false,
                                .configurable = false,
                            } else .{
                                .value = value_state.value,
                                .writable = true,
                                .enumerable = true,
                                .configurable = true,
                            },
                            .symbol => .{
                                .value = value_state.value,
                                .writable = true,
                                .enumerable = true,
                                .configurable = true,
                            },
                        };
                    }
                    break :blk .{ .found = true, .descriptor = result_descriptor, .release = releaseDescriptor };
                } },
                .own_keys => .{ .keys = .{
                    .keys = if (value_state.malformed) value_state.malformed_observable_keys else value_state.observable_keys,
                    .release = releaseKeys,
                } },
                else => .{ .boolean = true },
            };
        }
    };

    var object_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    var value_marker: u8 = 0;
    var prototype_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const primitive = Value{ .handle = @ptrCast(&primitive_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const prototype = Value{ .handle = @ptrCast(&prototype_marker) };
    const legacy_keys = [_]OwnPropertyKey{ .{ .string = "0" }, .{ .string = "name" } };
    const observable_keys = [_]OwnPropertyKey{ .{ .string = "0" }, .{ .string = "1" }, .{ .string = "length" }, .{ .string = "name" } };
    const malformed_observable_keys = [_]OwnPropertyKey{ .{ .string = "0" }, .{ .string = "length" }, .{ .string = "1" } };
    var state_value = State{
        .object = object,
        .primitive = primitive,
        .value = value,
        .prototype = prototype,
        .legacy_keys = &legacy_keys,
        .observable_keys = &observable_keys,
        .malformed_observable_keys = &malformed_observable_keys,
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state_value),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .legacyNamedPropertyVisibility = Mock.visibility,
        .legacyGetOwnPropertyWithVisibility = Mock.descriptor,
        .legacyDefineOwnProperty = Mock.define,
        .legacyOwnPropertyKeys = Mock.keys,
        .legacySetPrototypeOf = Mock.setPrototype,
        .observableArrayDispatch = Mock.observableDispatch,
    };

    const options = LegacyPlatformObjectOptions{ .supports_named = true, .override_built_ins = true };
    try std.testing.expect(try legacyNamedPropertyVisible(&adapter, object, "visible", options));
    try std.testing.expectEqual(@as(usize, 1), state_value.visibility_calls);
    try std.testing.expect(state_value.last_override_built_ins);
    try std.testing.expect(!try legacyNamedPropertyVisible(&adapter, object, "hidden", options));

    var descriptor = try legacyGetOwnPropertyIgnoringNamed(&adapter, object, .{ .string = "visible" }, true);
    releasePropertyDescriptorResult(&adapter, &descriptor);
    try std.testing.expect(try legacyDefineOwnProperty(&adapter, object, .{ .string = "visible" }, .{ .value = value }));
    try std.testing.expectEqual(@as(usize, 1), state_value.define_calls);
    var legacy_keys_result = try legacyOwnPropertyKeys(&adapter, object);
    releaseOwnPropertyKeys(&adapter, &legacy_keys_result);
    try std.testing.expect(try legacySetPrototypeOf(&adapter, object, null));
    try std.testing.expect(try legacySetPrototypeOf(&adapter, object, prototype));
    try std.testing.expectError(error.TypeError, legacySetPrototypeOf(&adapter, object, primitive));
    try std.testing.expectEqual(@as(usize, 2), state_value.prototype_calls);
    try std.testing.expect(sameValue(state_value.last_prototype.?, prototype));

    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .getter = value }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .configurable = false }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .enumerable = false }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .writable = false }));
    try std.testing.expect(try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{}));
    try std.testing.expect(try observableArrayDefineProperty(&adapter, object, .{ .string = "0" }, .{ .value = value }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "length" }, .{ .configurable = true }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "length" }, .{ .enumerable = true }));
    try std.testing.expect(!try observableArrayDefineProperty(&adapter, object, .{ .string = "length" }, .{ .writable = false }));
    try std.testing.expect(try observableArrayDefineProperty(&adapter, object, .{ .string = "length" }, .{}));
    try std.testing.expect(try observableArrayDefineProperty(&adapter, object, .{ .string = "length" }, .{ .value = value }));
    try std.testing.expect(!try observableArrayDeleteProperty(&adapter, object, .{ .string = "length" }));
    try std.testing.expectError(error.TypeError, observableArrayDeleteProperty(&adapter, primitive, .{ .string = "length" }));
    try std.testing.expectError(error.TypeError, observableArrayDefineProperty(&adapter, primitive, .{ .string = "0" }, .{}));
    try std.testing.expectEqual(@as(usize, 2), state_value.trap_calls);

    var length_descriptor = try observableArrayGetOwnPropertyDescriptor(&adapter, object, .{ .string = "length" });
    try std.testing.expectEqual(false, length_descriptor.descriptor.?.enumerable.?);
    try std.testing.expectEqual(false, length_descriptor.descriptor.?.configurable.?);
    releasePropertyDescriptorResult(&adapter, &length_descriptor);
    var index_descriptor = try observableArrayGetOwnPropertyDescriptor(&adapter, object, .{ .string = "0" });
    try std.testing.expectEqual(true, index_descriptor.descriptor.?.enumerable.?);
    try std.testing.expectEqual(true, index_descriptor.descriptor.?.configurable.?);
    releasePropertyDescriptorResult(&adapter, &index_descriptor);
    state_value.malformed_descriptor = true;
    try std.testing.expectError(error.TypeError, observableArrayGetOwnPropertyDescriptor(&adapter, object, .{ .string = "0" }));

    var observable_keys_result = try observableArrayOwnPropertyKeys(&adapter, object);
    releaseOwnPropertyKeys(&adapter, &observable_keys_result);
    state_value.malformed = true;
    try std.testing.expectError(error.TypeError, observableArrayOwnPropertyKeys(&adapter, object));
    try std.testing.expectEqual(@as(usize, 7), state_value.releases);
}

test "runtime large batch callback and operation dispatch preserve exception identity" {
    const State = struct {
        function: Value,
        result: Value,
        exception: Value,
        calls: usize = 0,
        releases: usize = 0,
        fail: bool = false,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .function;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(userdata: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).function;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .value = state.function, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn call(userdata: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            if (state.fail) return error.Exception;
            return state.result;
        }
        fn exception(userdata: *anyopaque) ?Value {
            return (@as(*State, @ptrCast(@alignCast(userdata)))).exception;
        }
    };

    var function_marker: u8 = 0;
    var result_marker: u8 = 0;
    var exception_marker: u8 = 0;
    var argument_marker: u8 = 0;
    const function = Value{ .handle = @ptrCast(&function_marker) };
    const result = Value{ .handle = @ptrCast(&result_marker) };
    const exception = Value{ .handle = @ptrCast(&exception_marker) };
    const argument = Value{ .handle = @ptrCast(&argument_marker) };
    var state = State{ .function = function, .result = result, .exception = exception };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.property,
        .call = Mock.call,
        .isCallable = Mock.callable,
        .exceptionValue = Mock.exception,
    };
    const arguments = [_]Value{argument};
    const operation = OperationDescriptor{ .key = .{ .string = "run" }, .candidates = &[_]OverloadCandidate{.{ .min_arguments = 1 }} };
    const callback_result = try invokeCallback(&adapter, function, function, &arguments);
    try std.testing.expectEqual(@intFromPtr(result.handle), @intFromPtr(callback_result.handle));
    const operation_result = try invokeOperation(&adapter, function, operation, &arguments);
    try std.testing.expectEqual(@intFromPtr(result.handle), @intFromPtr(operation_result.handle));
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    state.fail = true;
    try std.testing.expectError(error.Exception, invokeCallback(&adapter, function, function, &arguments));
    const observed = observeException(&adapter, error.Exception);
    try std.testing.expectEqual(@intFromPtr(exception.handle), @intFromPtr(observed.value.?.handle));
    try std.testing.expectEqual(@as(usize, 3), state.calls);
}

test "legacy platform internal methods preserve prototype shape and ownership boundaries" {
    const State = struct {
        object: Value,
        prototype: Value,
        primitive: Value,
        calls: usize = 0,
        releases: usize = 0,
        malformed: bool = false,
    };
    const Mock = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (sameValue(value, state.primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn getPrototype(userdata: *anyopaque, _: Value) Error!PrototypeResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            return .{
                .prototype = if (state.malformed) state.primitive else state.prototype,
                .release = releasePrototype,
            };
        }
        fn releasePrototype(userdata: *anyopaque, _: *const PrototypeResult) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn setPrototype(userdata: *anyopaque, _: Value, _: ?Value) Error!bool {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
            return true;
        }
        fn isExtensible(userdata: *anyopaque, _: Value) Error!bool {
            (@as(*State, @ptrCast(@alignCast(userdata)))).calls += 1;
            return true;
        }
    };

    var object_marker: u8 = 0;
    var prototype_marker: u8 = 0;
    var primitive_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const prototype = Value{ .handle = @ptrCast(&prototype_marker) };
    const primitive = Value{ .handle = @ptrCast(&primitive_marker) };
    var state = State{ .object = object, .prototype = prototype, .primitive = primitive };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .legacyGetPrototypeOf = Mock.getPrototype,
        .legacySetPrototypeOf = Mock.setPrototype,
        .legacyIsExtensible = Mock.isExtensible,
    };

    var result = try legacyGetPrototypeOf(&adapter, object);
    try std.testing.expectEqual(@intFromPtr(prototype.handle), @intFromPtr(result.prototype.?.handle));
    releasePrototypeResult(&adapter, &result);
    releasePrototypeResult(&adapter, &result);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expect(try legacySetPrototypeOf(&adapter, object, null));
    try std.testing.expect(try legacySetPrototypeOf(&adapter, object, prototype));
    try std.testing.expectError(error.TypeError, legacySetPrototypeOf(&adapter, object, primitive));
    try std.testing.expect(try legacyIsExtensible(&adapter, object));
    try std.testing.expectEqual(@as(usize, 4), state.calls);

    state.malformed = true;
    try std.testing.expectError(error.TypeError, legacyGetPrototypeOf(&adapter, object));
    try std.testing.expectEqual(@as(usize, 2), state.releases);
}

test "runtime WHATWG legacy and observable internal methods reject primitive targets before host dispatch" {
    const State = struct {
        primitive: Value,
        calls: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn descriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyDescriptorResult {
            state(userdata).calls += 1;
            return .{};
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: PropertyDescriptor) Error!bool {
            state(userdata).calls += 1;
            return true;
        }
        fn keys(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            state(userdata).calls += 1;
            return .{ .keys = &.{} };
        }
        fn visible(userdata: *anyopaque, _: Value, _: PropertyKey, _: LegacyPlatformObjectOptions) Error!bool {
            state(userdata).calls += 1;
            return true;
        }
        fn prototype(userdata: *anyopaque, _: Value) Error!PrototypeResult {
            state(userdata).calls += 1;
            return .{};
        }
        fn setPrototype(userdata: *anyopaque, _: Value, _: ?Value) Error!bool {
            state(userdata).calls += 1;
            return true;
        }
        fn extensible(userdata: *anyopaque, _: Value) Error!bool {
            state(userdata).calls += 1;
            return true;
        }
        fn setWithReceiver(userdata: *anyopaque, _: Value, _: Value, _: LegacyPropertyKey, _: Value) Error!bool {
            state(userdata).calls += 1;
            return true;
        }
        fn legacyDispatch(userdata: *anyopaque, _: Value, _: LegacyPropertyKey, _: LegacyPropertyOperation, _: LegacyPropertyArguments) Error!LegacyPropertyResult {
            state(userdata).calls += 1;
            return .undefined;
        }
        fn observableDispatch(userdata: *anyopaque, _: Value, _: ObservableArrayTrap, _: ObservableArrayTrapArguments) Error!ObservableArrayTrapResult {
            state(userdata).calls += 1;
            return .{ .boolean = true };
        }
        fn collectionDispatch(userdata: *anyopaque, _: KeyedCollectionKind, _: Value, _: KeyedCollectionMethod, _: KeyedCollectionMethodArguments) Error!KeyedCollectionMethodResult {
            state(userdata).calls += 1;
            return .{ .size = 0 };
        }
    };

    var primitive_marker: u8 = 0;
    var state = State{ .primitive = .{ .handle = @ptrCast(&primitive_marker) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .legacyGetOwnProperty = Host.descriptor,
        .legacyDefineOwnProperty = Host.define,
        .legacyOwnPropertyKeys = Host.keys,
        .legacyNamedPropertyVisibility = Host.visible,
        .legacyGetPrototypeOf = Host.prototype,
        .legacySetPrototypeOf = Host.setPrototype,
        .legacyIsExtensible = Host.extensible,
        .legacySetWithReceiver = Host.setWithReceiver,
        .legacyPropertyDispatch = Host.legacyDispatch,
        .keyedCollectionDispatch = Host.collectionDispatch,
        .observableArrayDispatch = Host.observableDispatch,
    };
    const primitive = state.primitive;
    const descriptor = PropertyDescriptor{ .value = primitive };
    const options = LegacyPlatformObjectOptions{ .supports_named = true };
    const key = OwnPropertyKey{ .string = "name" };

    try std.testing.expectError(error.TypeError, legacyGetOwnProperty(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, legacyGetOwnPropertyIgnoringNamed(&adapter, primitive, key, false));
    try std.testing.expectError(error.TypeError, legacyNamedPropertyVisible(&adapter, primitive, "name", options));
    try std.testing.expectError(error.TypeError, legacyDefineOwnProperty(&adapter, primitive, key, descriptor));
    try std.testing.expectError(error.TypeError, legacyOwnPropertyKeys(&adapter, primitive));
    try std.testing.expectError(error.TypeError, legacyGetPrototypeOf(&adapter, primitive));
    try std.testing.expectError(error.TypeError, legacySetPrototypeOf(&adapter, primitive, null));
    try std.testing.expectError(error.TypeError, legacyIsExtensible(&adapter, primitive));
    try std.testing.expectError(error.TypeError, legacyPreventExtensions(&adapter, primitive));
    try std.testing.expectError(error.TypeError, legacySetWithReceiver(&adapter, primitive, primitive, .{ .named = "name" }, primitive));
    try std.testing.expectError(error.TypeError, legacyPropertyDispatch(&adapter, primitive, .{ .named = "name" }, .has, .{}));
    try std.testing.expectError(error.TypeError, namedPropertyDispatch(&adapter, primitive, .get_own, .{ .name = "name" }));
    try std.testing.expectError(error.TypeError, keyedCollectionDispatch(&adapter, .maplike, primitive, .size, .{}));
    try std.testing.expectError(error.TypeError, observableArrayDispatch(&adapter, primitive, .has, .{ .key = key }));
    try std.testing.expectEqual(@as(usize, 0), state.calls);
}

test "foreign promise registrations release only their token" {
    const State = struct {
        promise: Value,
        token: Value,
        foreign: ?*PromiseObserver = null,
        registrations_released: usize = 0,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn observe(userdata: *anyopaque, _: Value, _: *PromiseObserver) Error!PromiseObservationRegistration {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .observer = state.foreign, .token = state.token, .release = releaseRegistration };
        }
        fn releaseRegistration(userdata: *anyopaque, _: ?Value) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).registrations_released += 1;
        }
        fn onSettlement(_: *anyopaque, _: PromiseSettlement) Error!void {
            return;
        }
    };

    var promise_marker: u8 = 0;
    var token_marker: u8 = 0;
    var state = State{
        .promise = .{ .handle = @ptrCast(&promise_marker) },
        .token = .{ .handle = @ptrCast(&token_marker) },
    };
    var foreign = PromiseObserver{
        .adapter = undefined,
        .userdata = @ptrCast(&state),
        .onSettlement = Mock.onSettlement,
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .call = Mock.call,
        .promiseObserve = Mock.observe,
    };
    foreign.adapter = &adapter;
    state.foreign = &foreign;

    var observer = PromiseObserver{
        .adapter = &adapter,
        .userdata = @ptrCast(&state),
        .onSettlement = Mock.onSettlement,
    };
    try std.testing.expectError(error.TypeError, observePromise(&adapter, state.promise, &observer));
    try std.testing.expect(observer.registered == false);
    try std.testing.expect(foreign.active);
    try std.testing.expectEqual(@as(usize, 1), state.registrations_released);
}

test "WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12621 #L12646 #L12778 and #L14653 special operation dispatch preserves receiver and cleanup" {
    const State = struct {
        object: Value,
        function: Value,
        result: Value,
        calls: usize = 0,
        releases: usize = 0,
        last_receiver: ?Value = null,
    };
    const Mock = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .function;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            return .{ .value = state.function, .release = releaseProperty };
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return true;
        }
        fn call(userdata: *anyopaque, _: Value, receiver: Value, _: []const Value) Error!Value {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.calls += 1;
            state.last_receiver = receiver;
            return state.result;
        }
    };

    var object_marker: u8 = 0;
    var function_marker: u8 = 0;
    var result_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const function = Value{ .handle = @ptrCast(&function_marker) };
    const result = Value{ .handle = @ptrCast(&result_marker) };
    var state = State{ .object = object, .function = function, .result = result };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Mock.typeOf,
        .toNumber = Mock.number,
        .toStringUtf16 = Mock.string,
        .get = Mock.get,
        .getProperty = Mock.property,
        .call = Mock.call,
        .isCallable = Mock.callable,
    };
    const no_arguments = [_]Value{};

    const default_operation = OperationDescriptor{
        .key = .{ .string = "toJSON" },
        .candidates = &[_]OverloadCandidate{.{ .min_arguments = 0, .max_arguments = 0 }},
        .kind = .default,
    };
    const to_json_operation = OperationDescriptor{
        .key = .{ .string = "toJSON" },
        .candidates = default_operation.candidates,
        .kind = .to_json,
    };
    const stringifier_operation = OperationDescriptor{
        .key = .{ .string = "toString" },
        .candidates = default_operation.candidates,
        .kind = .stringifier,
    };
    const ordinary_operation = OperationDescriptor{
        .key = .{ .string = "ordinary" },
        .candidates = default_operation.candidates,
    };

    const default_result = try invokeSpecialOperation(&adapter, object, default_operation, &no_arguments);
    try std.testing.expectEqual(@intFromPtr(result.handle), @intFromPtr(default_result.handle));
    _ = try invokeSpecialOperation(&adapter, object, to_json_operation, &no_arguments);
    _ = try invokeSpecialOperation(&adapter, object, stringifier_operation, &no_arguments);
    try std.testing.expectError(error.TypeError, invokeSpecialOperation(&adapter, object, ordinary_operation, &no_arguments));
    try std.testing.expectEqual(@as(usize, 3), state.calls);
    try std.testing.expectEqual(@as(usize, 3), state.releases);
    try std.testing.expectEqual(@intFromPtr(object.handle), @intFromPtr(state.last_receiver.?.handle));
}

// Pinned WHATWG method anchors:
// maplike: #L13321 size, #L13373 entries, #L13391 keys, #L13410 values,
//          #L13452 get, #L13475 has, #L13498 set, #L13528 delete, #L13559 clear.
// setlike: #L13594 size, #L13644 entries, #L13663 keys, #L13672 values,
//          #L13714 has, #L13737 add, #L13766 delete, #L13795 clear.
test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d maplike #L13321 #L13373 #L13391 #L13410 #L13452 #L13475 #L13498 #L13528 #L13559 and setlike #L13594 #L13644 #L13663 #L13672 #L13714 #L13737 #L13766 #L13795 methods preserve observable results, order, receiver identity, callback arguments, and cleanup" {
    const State = struct {
        object: Value,
        callback: Value,
        map_entries: []KeyedCollectionEntry,
        map_len: usize,
        set_entries: []KeyedCollectionEntry,
        set_len: usize,
        item_releases: usize = 0,
        lookup_releases: usize = 0,
        observed_kind: ?KeyedCollectionKind = null,
        observed_object: ?Value = null,
        observed_callback: ?Value = null,
        observed_this: ?Value = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }

        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }

        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }

        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }

        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }

        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }

        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            return sameValue(value, state(userdata).callback);
        }

        fn requireObject(state_value: *State, object: Value) Error!void {
            if (!sameValue(object, state_value.object)) return error.TypeError;
        }

        fn find(entries: []const KeyedCollectionEntry, length: usize, value: Value) ?usize {
            for (entries[0..length], 0..) |entry, index| {
                if (sameValue(entry.key, value)) return index;
            }
            return null;
        }

        fn remove(entries: []KeyedCollectionEntry, length: *usize, value: Value) bool {
            const index = find(entries, length.*, value) orelse return false;
            var cursor = index;
            while (cursor + 1 < length.*) : (cursor += 1) entries[cursor] = entries[cursor + 1];
            length.* -= 1;
            return true;
        }

        fn releaseLookup(userdata: *anyopaque, _: *const KeyedCollectionLookup) void {
            state(userdata).lookup_releases += 1;
        }

        fn releaseItems(userdata: *anyopaque, _: []const KeyedCollectionEntry) void {
            state(userdata).item_releases += 1;
        }

        fn size(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value) Error!usize {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            return if (kind == .maplike) state_value.map_len else state_value.set_len;
        }

        fn getValue(userdata: *anyopaque, object: Value, key: Value) Error!KeyedCollectionLookup {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            const index = find(state_value.map_entries, state_value.map_len, key) orelse return .{ .found = false };
            return .{
                .found = true,
                .value = state_value.map_entries[index].value,
                .lifetime = .owned,
                .release = releaseLookup,
            };
        }

        fn has(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            if (kind == .maplike) return find(state_value.map_entries, state_value.map_len, key) != null;
            return find(state_value.set_entries, state_value.set_len, key) != null;
        }

        fn setValue(userdata: *anyopaque, object: Value, key: Value, value: Value) Error!void {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            if (find(state_value.map_entries, state_value.map_len, key)) |index| {
                state_value.map_entries[index].value = value;
                return;
            }
            if (state_value.map_len == state_value.map_entries.len) return error.Exception;
            state_value.map_entries[state_value.map_len] = .{ .key = key, .value = value };
            state_value.map_len += 1;
        }

        fn addValue(userdata: *anyopaque, object: Value, value: Value) Error!void {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            if (find(state_value.set_entries, state_value.set_len, value) != null) return;
            if (state_value.set_len == state_value.set_entries.len) return error.Exception;
            state_value.set_entries[state_value.set_len] = .{ .key = value, .value = value };
            state_value.set_len += 1;
        }

        fn deleteValue(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, key: Value) Error!bool {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            if (kind == .maplike) return remove(state_value.map_entries, &state_value.map_len, key);
            return remove(state_value.set_entries, &state_value.set_len, key);
        }

        fn clear(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value) Error!void {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            if (kind == .maplike) state_value.map_len = 0 else state_value.set_len = 0;
        }

        fn items(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, iteration: KeyedCollectionIteration) Error!KeyedCollectionItems {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            const entries = if (kind == .maplike)
                state_value.map_entries[0..state_value.map_len]
            else
                state_value.set_entries[0..state_value.set_len];
            return .{
                .kind = kind,
                .iteration = iteration,
                .entries = entries,
                .lifetime = .owned,
                .release = releaseItems,
            };
        }

        fn forEach(userdata: *anyopaque, kind: KeyedCollectionKind, object: Value, callback: Value, this_value: ?Value) Error!void {
            const state_value = state(userdata);
            try requireObject(state_value, object);
            state_value.observed_kind = kind;
            state_value.observed_object = object;
            state_value.observed_callback = callback;
            state_value.observed_this = this_value;
        }
    };

    var object_marker: u8 = 0;
    var callback_marker: u8 = 0;
    var key_a_marker: u8 = 0;
    var key_b_marker: u8 = 0;
    var key_c_marker: u8 = 0;
    var value_a_marker: u8 = 0;
    var value_b_marker: u8 = 0;
    var value_c_marker: u8 = 0;
    const object = Value{ .handle = @ptrCast(&object_marker) };
    const callback = Value{ .handle = @ptrCast(&callback_marker) };
    const key_a = Value{ .handle = @ptrCast(&key_a_marker) };
    const key_b = Value{ .handle = @ptrCast(&key_b_marker) };
    const key_c = Value{ .handle = @ptrCast(&key_c_marker) };
    const value_a = Value{ .handle = @ptrCast(&value_a_marker) };
    const value_b = Value{ .handle = @ptrCast(&value_b_marker) };
    const value_c = Value{ .handle = @ptrCast(&value_c_marker) };

    var map_entries: [4]KeyedCollectionEntry = undefined;
    map_entries[0] = .{ .key = key_a, .value = value_a };
    map_entries[1] = .{ .key = key_b, .value = value_b };
    var set_entries: [4]KeyedCollectionEntry = undefined;
    set_entries[0] = .{ .key = value_a, .value = value_a };
    set_entries[1] = .{ .key = value_b, .value = value_b };
    var state = State{
        .object = object,
        .callback = callback,
        .map_entries = &map_entries,
        .map_len = 2,
        .set_entries = &set_entries,
        .set_len = 2,
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isCallable = Host.callable,
        .keyedCollectionSize = Host.size,
        .keyedCollectionGet = Host.getValue,
        .keyedCollectionHas = Host.has,
        .keyedCollectionSet = Host.setValue,
        .keyedCollectionAdd = Host.addValue,
        .keyedCollectionDelete = Host.deleteValue,
        .keyedCollectionClear = Host.clear,
        .keyedCollectionItems = Host.items,
        .keyedCollectionForEach = Host.forEach,
    };

    try std.testing.expectEqual(@as(usize, 2), try keyedCollectionSize(&adapter, .maplike, object));
    var map_keys = try keyedCollectionKeys(&adapter, .maplike, object);
    try std.testing.expectEqual(KeyedCollectionIteration.keys, map_keys.iteration);
    try std.testing.expectEqual(@as(usize, 2), map_keys.entries.len);
    try std.testing.expect(sameValue(key_a, map_keys.entries[0].key));
    try std.testing.expect(sameValue(key_b, map_keys.entries[1].key));
    releaseKeyedCollectionItems(&adapter, &map_keys);

    var map_values = try keyedCollectionValues(&adapter, .maplike, object);
    try std.testing.expect(sameValue(value_a, map_values.entries[0].value));
    try std.testing.expect(sameValue(value_b, map_values.entries[1].value));
    releaseKeyedCollectionItems(&adapter, &map_values);

    var map_entries_result = try keyedCollectionEntries(&adapter, .maplike, object);
    try std.testing.expectEqual(KeyedCollectionIteration.entries, map_entries_result.iteration);
    try std.testing.expect(sameValue(key_a, map_entries_result.entries[0].key));
    try std.testing.expect(sameValue(value_a, map_entries_result.entries[0].value));
    releaseKeyedCollectionItems(&adapter, &map_entries_result);

    var map_iterator = try keyedCollectionIterator(&adapter, .maplike, object);
    try std.testing.expectEqual(KeyedCollectionIteration.entries, map_iterator.iteration);
    try std.testing.expect(sameValue(key_b, map_iterator.entries[1].key));
    releaseKeyedCollectionItems(&adapter, &map_iterator);

    var lookup = try keyedCollectionGet(&adapter, .maplike, object, key_b);
    try std.testing.expect(lookup.found);
    try std.testing.expect(sameValue(value_b, lookup.value.?));
    releaseKeyedCollectionLookup(&adapter, &lookup);
    var missing = try keyedCollectionGet(&adapter, .maplike, object, key_c);
    try std.testing.expect(!missing.found);
    try std.testing.expect(missing.value == null);
    releaseKeyedCollectionLookup(&adapter, &missing);
    try std.testing.expect(try keyedCollectionHas(&adapter, .maplike, object, key_a));
    try std.testing.expect(!(try keyedCollectionHas(&adapter, .maplike, object, key_c)));

    const set_receiver = try keyedCollectionSet(&adapter, .maplike, object, key_b, value_c);
    try std.testing.expect(sameValue(object, set_receiver));
    try std.testing.expect(sameValue(value_c, map_entries[1].value));
    _ = try keyedCollectionSet(&adapter, .maplike, object, key_c, value_c);
    try std.testing.expectEqual(@as(usize, 3), state.map_len);
    try std.testing.expect(try keyedCollectionDelete(&adapter, .maplike, object, key_a));
    try std.testing.expect(sameValue(key_b, map_entries[0].key));
    try std.testing.expect(sameValue(key_c, map_entries[1].key));
    try std.testing.expect(!(try keyedCollectionDelete(&adapter, .maplike, object, key_a)));
    try keyedCollectionClear(&adapter, .maplike, object);
    try std.testing.expectEqual(@as(usize, 0), try keyedCollectionSize(&adapter, .maplike, object));

    try std.testing.expectEqual(@as(usize, 2), try keyedCollectionSize(&adapter, .setlike, object));
    var set_entries_result = try keyedCollectionEntries(&adapter, .setlike, object);
    try std.testing.expectEqual(KeyedCollectionIteration.entries, set_entries_result.iteration);
    try std.testing.expect(sameValue(set_entries_result.entries[0].key, set_entries_result.entries[0].value));
    try std.testing.expect(sameValue(value_a, set_entries_result.entries[0].key));
    releaseKeyedCollectionItems(&adapter, &set_entries_result);
    var set_keys = try keyedCollectionKeys(&adapter, .setlike, object);
    try std.testing.expect(sameValue(value_b, set_keys.entries[1].key));
    releaseKeyedCollectionItems(&adapter, &set_keys);
    var set_values = try keyedCollectionValues(&adapter, .setlike, object);
    try std.testing.expect(sameValue(value_a, set_values.entries[0].value));
    releaseKeyedCollectionItems(&adapter, &set_values);
    var set_iterator = try keyedCollectionIterator(&adapter, .setlike, object);
    try std.testing.expectEqual(KeyedCollectionIteration.values, set_iterator.iteration);
    releaseKeyedCollectionItems(&adapter, &set_iterator);

    try std.testing.expect(try keyedCollectionHas(&adapter, .setlike, object, value_a));
    const add_receiver = try keyedCollectionAdd(&adapter, .setlike, object, value_c);
    try std.testing.expect(sameValue(object, add_receiver));
    try std.testing.expectEqual(@as(usize, 3), state.set_len);
    _ = try keyedCollectionAdd(&adapter, .setlike, object, value_c);
    try std.testing.expectEqual(@as(usize, 3), state.set_len);
    try std.testing.expect(try keyedCollectionDelete(&adapter, .setlike, object, value_a));
    try std.testing.expect(sameValue(value_b, set_entries[0].key));
    try keyedCollectionClear(&adapter, .setlike, object);
    try std.testing.expectEqual(@as(usize, 0), try keyedCollectionSize(&adapter, .setlike, object));

    try keyedCollectionForEach(&adapter, .setlike, object, callback, object);
    try std.testing.expectEqual(KeyedCollectionKind.setlike, state.observed_kind.?);
    try std.testing.expect(sameValue(object, state.observed_object.?));
    try std.testing.expect(sameValue(callback, state.observed_callback.?));
    try std.testing.expect(sameValue(object, state.observed_this.?));
    try std.testing.expectEqual(@as(usize, 8), state.item_releases);
    try std.testing.expectEqual(@as(usize, 1), state.lookup_releases);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d named property internal methods #L12621 #L12646 #L12778 preserve names, descriptors, deletion, and extensibility" {
    const State = struct {
        object: Value,
        property: Value,
        own_calls: usize = 0,
        define_calls: usize = 0,
        delete_calls: usize = 0,
        prevent_calls: usize = 0,
        releases: usize = 0,
        last_name: PropertyKey = "",
    };
    const Host = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn own(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyDescriptorResult {
            const value = state(userdata);
            const name = switch (key) {
                .string => |text| text,
                .symbol => return error.TypeError,
            };
            value.own_calls += 1;
            value.last_name = name;
            return .{ .found = true, .descriptor = .{ .value = value.property }, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const PropertyDescriptorResult) void {
            state(userdata).releases += 1;
        }
        fn define(userdata: *anyopaque, _: Value, key: OwnPropertyKey, descriptor: PropertyDescriptor) Error!bool {
            const value = state(userdata);
            const name = switch (key) {
                .string => |text| text,
                .symbol => return error.TypeError,
            };
            if (descriptor.value == null or !std.mem.eql(u8, name, "name")) return error.TypeError;
            value.define_calls += 1;
            value.last_name = name;
            return true;
        }
        fn delete(userdata: *anyopaque, _: Value, name: PropertyKey) Error!bool {
            state(userdata).delete_calls += 1;
            state(userdata).last_name = name;
            return true;
        }
        fn prevent(userdata: *anyopaque, _: Value) Error!bool {
            state(userdata).prevent_calls += 1;
            return true;
        }
    };

    var object_marker: u8 = 0;
    var property_marker: u8 = 0;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .property = .{ .handle = @ptrCast(&property_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .legacyGetOwnProperty = Host.own,
        .legacyDefineOwnProperty = Host.define,
        .legacyNamedDelete = Host.delete,
        .legacyPreventExtensions = Host.prevent,
    };

    var own = try namedPropertyDispatch(&adapter, state.object, .get_own, .{ .name = "name" });
    switch (own) {
        .descriptor => |descriptor| {
            try std.testing.expect(descriptor.found);
            try std.testing.expect(sameValue(descriptor.descriptor.?.value.?, state.property));
        },
        .boolean => return error.TestUnexpectedResult,
    }
    releaseNamedPropertyResult(&adapter, &own);
    try std.testing.expectEqual(@as(usize, 1), state.releases);

    var defined = try namedPropertyDispatch(&adapter, state.object, .define_own, .{ .name = "name", .descriptor = .{ .value = state.property } });
    try std.testing.expect(defined.boolean);
    releaseNamedPropertyResult(&adapter, &defined);
    var deleted = try namedPropertyDispatch(&adapter, state.object, .delete, .{ .name = "name" });
    try std.testing.expect(deleted.boolean);
    releaseNamedPropertyResult(&adapter, &deleted);
    var prevented = try namedPropertyDispatch(&adapter, state.object, .prevent_extensions, .{ .name = "name" });
    try std.testing.expect(!prevented.boolean);
    releaseNamedPropertyResult(&adapter, &prevented);
    try std.testing.expectError(error.TypeError, namedPropertyDispatch(&adapter, state.object, .define_own, .{ .name = "name" }));
    try std.testing.expectEqual(@as(usize, 1), state.own_calls);
    try std.testing.expectEqual(@as(usize, 1), state.define_calls);
    try std.testing.expectEqual(@as(usize, 1), state.delete_calls);
    try std.testing.expectEqual(@as(usize, 0), state.prevent_calls);
    try std.testing.expect(std.mem.eql(u8, state.last_name, "name"));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d asynchronous iterable close #L14653 accepts host resolution and releases it once" {
    const State = struct { promise: Value, releases: usize = 0, closes: usize = 0 };
    const Host = struct {
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn close(userdata: *anyopaque, _: Value, _: IteratorCompletion) Error!AsyncIteratorCloseResult {
            const state: *State = @ptrCast(@alignCast(userdata));
            state.closes += 1;
            return .{ .status = .no_return, .resolution = .{ .promise = state.promise, .release = release } };
        }
        fn release(userdata: *anyopaque, _: *const PromiseResolution) void {
            (@as(*State, @ptrCast(@alignCast(userdata)))).releases += 1;
        }
    };
    var promise_marker: u8 = 0;
    var iterator_marker: u8 = 0;
    var state = State{ .promise = .{ .handle = @ptrCast(&promise_marker) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .asyncIteratorClose = Host.close,
    };
    var close = try asyncIteratorClose(&adapter, .{ .handle = @ptrCast(&iterator_marker) }, .abrupt);
    try std.testing.expectEqual(IteratorCloseResult.no_return, close.status);
    try std.testing.expect(close.resolution != null);
    releaseAsyncIteratorClose(&adapter, &close);
    releaseAsyncIteratorClose(&adapter, &close);
    try std.testing.expectEqual(@as(usize, 1), state.closes);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d callback interface and exception boundaries preserve receiver identity" {
    const State = struct {
        object: Value,
        operation: Value,
        result: Value,
        exception: Value,
        global: Value,
        realm: Value,
        releases: usize = 0,
        calls: usize = 0,
        constructs: usize = 0,
        last_receiver: ?Value = null,
        last_new_target: ?Value = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.object) or sameValue(value, value_state.operation) or sameValue(value, value_state.result) or sameValue(value, value_state.exception) or sameValue(value, value_state.global) or sameValue(value, value_state.realm)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const value = state(userdata);
            return .{ .value = value.operation, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const PropertyResult) void {
            state(userdata).releases += 1;
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            const value_state = state(userdata);
            return sameValue(value, value_state.operation) or sameValue(value, value_state.realm);
        }
        fn call(userdata: *anyopaque, function: Value, receiver: Value, _: []const Value) Error!Value {
            const value = state(userdata);
            if (!sameValue(function, value.operation) or !sameValue(receiver, value.object)) return error.TypeError;
            value.calls += 1;
            value.last_receiver = receiver;
            return value.result;
        }
        fn exception(userdata: *anyopaque) ?Value {
            return state(userdata).exception;
        }
        fn construct(userdata: *anyopaque, constructor: Value, new_target: Value, _: []const Value) Error!Value {
            const value = state(userdata);
            if (!sameValue(constructor, value.object)) return error.TypeError;
            value.constructs += 1;
            value.last_new_target = new_target;
            return value.result;
        }
        fn global(userdata: *anyopaque) Error!Value {
            return state(userdata).global;
        }
        fn realm(userdata: *anyopaque, _: Value) Error!Value {
            return state(userdata).realm;
        }
    };
    var markers: [6]u8 = .{ 0, 0, 0, 0, 0, 0 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .operation = .{ .handle = @ptrCast(&markers[1]) },
        .result = .{ .handle = @ptrCast(&markers[2]) },
        .exception = .{ .handle = @ptrCast(&markers[3]) },
        .global = .{ .handle = @ptrCast(&markers[4]) },
        .realm = .{ .handle = @ptrCast(&markers[5]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.property,
        .call = Host.call,
        .isCallable = Host.callable,
        .exceptionValue = Host.exception,
        .constructWithNewTarget = Host.construct,
        .getGlobalObject = Host.global,
        .getRealm = Host.realm,
    };
    const descriptor = CallbackInterfaceDescriptor{ .operation = .{ .string = "handleEvent" } };
    try std.testing.expect(sameValue(state.object, try convertCallbackInterface(&adapter, state.object, descriptor)));
    const arguments = [_]Value{};
    try std.testing.expect(sameValue(state.result, try invokeCallbackInterface(&adapter, state.object, descriptor, &arguments)));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expect(sameValue(state.object, state.last_receiver.?));

    try std.testing.expect(sameValue(state.exception, try exceptionObject(&adapter, error.Exception)));
    try std.testing.expect(sameValue(state.result, try constructInEnvironment(&adapter, state.object, state.realm, &arguments)));
    try std.testing.expectEqual(@as(usize, 1), state.constructs);
    try std.testing.expect(sameValue(state.realm, state.last_new_target.?));
    try std.testing.expect(sameValue(state.global, try globalObject(&adapter)));
    try std.testing.expect(sameValue(state.realm, try realmOf(&adapter, state.object)));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7991-L8005 #L14653-L14701 #L14746 callback interface conversion defers lookup and callable objects bypass operation" {
    const State = struct {
        ordinary: Value,
        callable: Value,
        operation: Value,
        undefined: Value,
        result: Value,
        property_calls: usize = 0,
        calls: usize = 0,
        last_function: ?Value = null,
        last_receiver: ?Value = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.callable)) return .function;
            if (sameValue(value, value_state.operation)) return .function;
            if (sameValue(value, value_state.ordinary) or
                sameValue(value, value_state.undefined) or sameValue(value, value_state.result)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            const value_state = state(userdata);
            value_state.property_calls += 1;
            return .{ .value = value_state.operation };
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            const value_state = state(userdata);
            return sameValue(value, value_state.callable) or sameValue(value, value_state.operation);
        }
        fn getUndefined(userdata: *anyopaque) Error!Value {
            return state(userdata).undefined;
        }
        fn call(userdata: *anyopaque, function: Value, receiver: Value, _: []const Value) Error!Value {
            const value_state = state(userdata);
            value_state.calls += 1;
            value_state.last_function = function;
            value_state.last_receiver = receiver;
            if (!sameValue(function, value_state.callable) and !sameValue(function, value_state.operation)) return error.TypeError;
            return value_state.result;
        }
    };

    var markers: [5]u8 = .{ 0, 1, 2, 3, 4 };
    var state = State{
        .ordinary = .{ .handle = @ptrCast(&markers[0]) },
        .callable = .{ .handle = @ptrCast(&markers[1]) },
        .operation = .{ .handle = @ptrCast(&markers[2]) },
        .undefined = .{ .handle = @ptrCast(&markers[3]) },
        .result = .{ .handle = @ptrCast(&markers[4]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.property,
        .call = Host.call,
        .isCallable = Host.callable,
        .undefinedValue = Host.getUndefined,
    };
    const descriptor = CallbackInterfaceDescriptor{ .operation = .{ .string = "handleEvent" } };

    try std.testing.expect(sameValue(state.ordinary, try convertCallbackInterface(&adapter, state.ordinary, descriptor)));
    try std.testing.expectEqual(@as(usize, 0), state.property_calls);
    try std.testing.expect(sameValue(state.result, try invokeCallbackInterface(&adapter, state.ordinary, descriptor, &.{})));
    try std.testing.expectEqual(@as(usize, 1), state.property_calls);
    try std.testing.expect(sameValue(state.ordinary, state.last_receiver.?));

    try std.testing.expect(sameValue(state.callable, try convertCallbackInterface(&adapter, state.callable, descriptor)));
    try std.testing.expect(sameValue(state.result, try invokeCallbackInterface(&adapter, state.callable, descriptor, &.{})));
    try std.testing.expectEqual(@as(usize, 1), state.property_calls);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expect(sameValue(state.callable, state.last_function.?));
    try std.testing.expect(sameValue(state.undefined, state.last_receiver.?));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7250-L7276 #L14845-L14872 initial objects stay realm-local and namespace objects remain opaque" {
    const State = struct {
        realm: Value,
        global: Value,
        namespace: Value,
        iterator_prototype: Value,
        initial_calls: usize = 0,
        last_kind: InitialObjectKind = .interface_object,
        last_identifier: PropertyKey = "",
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.realm) or sameValue(value, value_state.global) or
                sameValue(value, value_state.namespace) or sameValue(value, value_state.iterator_prototype)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn initial(userdata: *anyopaque, _: Value, descriptor: InitialObjectDescriptor) Error!Value {
            const value_state = state(userdata);
            value_state.initial_calls += 1;
            value_state.last_kind = descriptor.kind;
            value_state.last_identifier = descriptor.identifier;
            return switch (descriptor.kind) {
                .namespace_object => value_state.namespace,
                .iterator_prototype_object => value_state.iterator_prototype,
                else => value_state.namespace,
            };
        }
        fn realm(userdata: *anyopaque, _: Value) Error!Value {
            return state(userdata).realm;
        }
        fn global(userdata: *anyopaque) Error!Value {
            return state(userdata).global;
        }
    };

    var markers: [4]u8 = .{ 0, 1, 2, 3 };
    var state = State{
        .realm = .{ .handle = @ptrCast(&markers[0]) },
        .global = .{ .handle = @ptrCast(&markers[1]) },
        .namespace = .{ .handle = @ptrCast(&markers[2]) },
        .iterator_prototype = .{ .handle = @ptrCast(&markers[3]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .getInitialObject = Host.initial,
        .getRealm = Host.realm,
        .getGlobalObject = Host.global,
    };

    try std.testing.expect(sameValue(state.global, try globalObject(&adapter)));
    const namespace = try namespaceObject(&adapter, state.realm, "MathLike");
    try std.testing.expect(sameValue(state.namespace, namespace));
    try std.testing.expectEqual(InitialObjectKind.namespace_object, state.last_kind);
    try std.testing.expect(std.mem.eql(u8, state.last_identifier, "MathLike"));
    try std.testing.expect(sameValue(state.iterator_prototype, try iteratorPrototypeObject(&adapter, state.realm)));
    try std.testing.expectEqual(@as(usize, 2), state.initial_calls);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L11527-L11548 #L11560-L11585 #L12024-L12064 security, overload, and legacy factory contracts preserve host policy" {
    const State = struct {
        object: Value,
        result: Value,
        exception: Value,
        security_calls: usize = 0,
        matches_one: usize = 0,
        matches_two: usize = 0,
        constructions: usize = 0,
        property_calls: usize = 0,
        set_calls: usize = 0,
        last_security: SecurityOperation = .method,
        last_identifier: PropertyKey = "",
        last_new_target: ?Value = null,
        last_argument_count: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.object) or sameValue(value, value_state.result) or sameValue(value, value_state.exception)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn security(userdata: *anyopaque, _: Value, identifier: PropertyKey, operation: SecurityOperation) Error!void {
            const value_state = state(userdata);
            value_state.security_calls += 1;
            value_state.last_identifier = identifier;
            value_state.last_security = operation;
        }
        fn property(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            state(userdata).property_calls += 1;
            return .{ .value = state(userdata).result };
        }
        fn set(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: Value) Error!void {
            state(userdata).set_calls += 1;
        }
        fn matchOne(userdata: *anyopaque, arguments: []const Value) Error!bool {
            state(userdata).matches_one += 1;
            return arguments.len == 1;
        }
        fn matchTwo(userdata: *anyopaque, arguments: []const Value) Error!bool {
            state(userdata).matches_two += 1;
            return arguments.len == 2;
        }
        fn construct(userdata: *anyopaque, _: Value, new_target: Value, arguments: []const Value) Error!Value {
            const value_state = state(userdata);
            value_state.constructions += 1;
            value_state.last_new_target = new_target;
            value_state.last_argument_count = arguments.len;
            return value_state.result;
        }
    };

    var markers: [3]u8 = .{ 0, 1, 2 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .result = .{ .handle = @ptrCast(&markers[1]) },
        .exception = .{ .handle = @ptrCast(&markers[2]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .getProperty = Host.property,
        .setProperty = Host.set,
        .securityCheck = Host.security,
        .constructWithNewTarget = Host.construct,
    };

    const secured_attribute = AttributeDescriptor{ .key = .{ .string = "title" }, .security_identifier = "title" };
    var title = try getAttribute(&adapter, state.object, secured_attribute);
    releasePropertyResult(&adapter, &title);
    try setAttribute(&adapter, state.object, secured_attribute, state.result);
    try performSecurityCheck(&adapter, state.object, "run", .method);
    try std.testing.expectEqual(@as(usize, 3), state.security_calls);
    try std.testing.expectEqual(SecurityOperation.method, state.last_security);
    try std.testing.expect(std.mem.eql(u8, state.last_identifier, "run"));
    try std.testing.expectEqual(@as(usize, 1), state.property_calls);
    try std.testing.expectEqual(@as(usize, 1), state.set_calls);

    const candidates = [_]OverloadCandidate{
        .{ .min_arguments = 1, .max_arguments = 1, .specificity = 1, .matches = Host.matchOne },
        .{ .min_arguments = 2, .max_arguments = 2, .specificity = 2, .matches = Host.matchTwo },
    };
    const arguments = [_]Value{ state.object, state.result, state.exception };
    try std.testing.expectEqual(@as(usize, 1), try selectOverload(&adapter, &candidates, &arguments));
    try std.testing.expectEqual(@as(usize, 0), state.matches_one);
    try std.testing.expectEqual(@as(usize, 1), state.matches_two);
    const zero_argument = [_]OverloadCandidate{.{ .min_arguments = 0, .max_arguments = 0 }};
    try std.testing.expectEqual(@as(usize, 0), try selectOverload(&adapter, &zero_argument, &arguments));

    const factory_result = try constructLegacyFactory(&adapter, state.object, arguments[0..1]);
    try std.testing.expect(sameValue(state.result, factory_result));
    try std.testing.expectEqual(@as(usize, 1), state.constructions);
    try std.testing.expect(sameValue(state.object, state.last_new_target.?));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12906-L12974 #L14705-L14735 default iterators and legacy callback interface objects preserve boundaries" {
    const State = struct {
        source: Value,
        iterator: Value,
        callback_interface: Value,
        operation: Value,
        null_value: Value,
        result: Value,
        next_calls: usize = 0,
        callback_calls: usize = 0,
        releases: usize = 0,
        last_receiver: ?Value = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.operation)) return .function;
            if (sameValue(value, value_state.source) or sameValue(value, value_state.iterator) or
                sameValue(value, value_state.callback_interface) or sameValue(value, value_state.null_value) or
                sameValue(value, value_state.result)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(userdata: *anyopaque, function: Value, receiver: Value, _: []const Value) Error!Value {
            const value_state = state(userdata);
            if (!sameValue(function, value_state.operation)) return error.TypeError;
            value_state.callback_calls += 1;
            value_state.last_receiver = receiver;
            return value_state.result;
        }
        fn getIteratorHost(userdata: *anyopaque, value: Value) Error!Value {
            const value_state = state(userdata);
            if (!sameValue(value, value_state.source)) return error.TypeError;
            return value_state.iterator;
        }
        fn next(userdata: *anyopaque, candidate: Value) Error!IteratorStep {
            const value_state = state(userdata);
            if (!sameValue(candidate, value_state.iterator)) return error.TypeError;
            value_state.next_calls += 1;
            return .{ .value = value_state.result, .done = true };
        }
        fn property(userdata: *anyopaque, object: Value, _: OwnPropertyKey) Error!PropertyResult {
            const value_state = state(userdata);
            if (!sameValue(object, value_state.callback_interface)) return error.TypeError;
            return .{ .value = value_state.operation, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const PropertyResult) void {
            state(userdata).releases += 1;
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            return sameValue(value, state(userdata).operation);
        }
    };

    var markers: [6]u8 = .{ 0, 1, 2, 3, 4, 5 };
    var state = State{
        .source = .{ .handle = @ptrCast(&markers[0]) },
        .iterator = .{ .handle = @ptrCast(&markers[1]) },
        .callback_interface = .{ .handle = @ptrCast(&markers[2]) },
        .operation = .{ .handle = @ptrCast(&markers[3]) },
        .null_value = .{ .handle = @ptrCast(&markers[4]) },
        .result = .{ .handle = @ptrCast(&markers[5]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.property,
        .call = Host.call,
        .isCallable = Host.callable,
        .getIterator = Host.getIteratorHost,
        .iteratorNext = Host.next,
    };

    try std.testing.expect(sameValue(state.iterator, try defaultIteratorObject(&adapter, state.source)));
    const step = try iteratorNext(&adapter, state.iterator);
    try std.testing.expect(step.done);
    try std.testing.expect(sameValue(state.result, step.value));
    try std.testing.expectEqual(@as(usize, 1), state.next_calls);

    const descriptor = CallbackInterfaceDescriptor{ .operation = .{ .string = "handleEvent" } };
    const callback_result = try invokeCallbackInterface(&adapter, state.callback_interface, descriptor, &.{});
    try std.testing.expect(sameValue(state.result, callback_result));
    try std.testing.expect(sameValue(state.callback_interface, state.last_receiver.?));
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    try std.testing.expectError(error.TypeError, invokeLegacyCallbackInterfaceObject(&adapter, state.operation, state.callback_interface, &.{}));

    const legacy_null = try invokeCallbackWithLegacyNull(&adapter, state.null_value, state.callback_interface, &.{}, state.null_value);
    try std.testing.expect(sameValue(state.null_value, legacy_null));
    try std.testing.expectEqual(@as(usize, 1), state.callback_calls);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L14891-L14938 #L15008-L15018 exception creation and propagation preserve opaque identity" {
    const State = struct {
        constructor: Value,
        message: Value,
        name: Value,
        exception: Value,
        calls: usize = 0,
        last_argument_count: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.constructor)) return .function;
            if (sameValue(value, value_state.message) or sameValue(value, value_state.name) or sameValue(value, value_state.exception)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Exception;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn construct(userdata: *anyopaque, _: Value, arguments: []const Value) Error!Value {
            const value_state = state(userdata);
            value_state.calls += 1;
            value_state.last_argument_count = arguments.len;
            return value_state.exception;
        }
        fn exception(userdata: *anyopaque) ?Value {
            return state(userdata).exception;
        }
    };

    var markers: [4]u8 = .{ 0, 1, 2, 3 };
    var state = State{
        .constructor = .{ .handle = @ptrCast(&markers[0]) },
        .message = .{ .handle = @ptrCast(&markers[1]) },
        .name = .{ .handle = @ptrCast(&markers[2]) },
        .exception = .{ .handle = @ptrCast(&markers[3]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .construct = Host.construct,
        .exceptionValue = Host.exception,
    };

    try std.testing.expect(sameValue(state.exception, try createException(&adapter, .simple, state.constructor, state.message, null)));
    try std.testing.expectEqual(@as(usize, 1), state.last_argument_count);
    try std.testing.expect(sameValue(state.exception, try createException(&adapter, .dom_exception, state.constructor, state.message, state.name)));
    try std.testing.expectEqual(@as(usize, 2), state.last_argument_count);
    try std.testing.expect(sameValue(state.exception, try exceptionObject(&adapter, error.Exception)));
    try std.testing.expectError(error.Exception, getProperty(&adapter, state.exception, .{ .string = "valueOf" }));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L14903-L14963 realm-qualified exception creation preserves simple, DOM, and derived constructor policy" {
    const State = struct {
        realm: Value,
        foreign_realm: Value,
        message: Value,
        exception: Value,
        calls: usize = 0,
        throws: usize = 0,
        last_kind: ExceptionKind = .simple,
        last_realm: ?Value = null,
        last_type: PropertyKey = "",
        last_message: ?Value = null,
        last_name: ?PropertyKey = null,
        last_thrown: ?Value = null,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const value_state = state(userdata);
            if (sameValue(value, value_state.realm) or sameValue(value, value_state.foreign_realm) or sameValue(value, value_state.message) or sameValue(value, value_state.exception)) return .object;
            return .number;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn create(userdata: *anyopaque, creation: ExceptionCreation) Error!Value {
            const value_state = state(userdata);
            value_state.calls += 1;
            value_state.last_kind = creation.kind;
            value_state.last_realm = creation.realm;
            value_state.last_type = creation.type_identifier;
            value_state.last_message = creation.message;
            value_state.last_name = creation.name;
            return value_state.exception;
        }
        fn realmOf(userdata: *anyopaque, value: Value) Error!Value {
            const value_state = state(userdata);
            if (!sameValue(value, value_state.exception)) return error.TypeError;
            return value_state.realm;
        }
        fn raise(userdata: *anyopaque, exception: Value) Error!void {
            const value_state = state(userdata);
            value_state.throws += 1;
            value_state.last_thrown = exception;
            return error.Exception;
        }
    };

    var markers: [5]u8 = .{ 0, 1, 2, 3, 4 };
    var state = State{
        .realm = .{ .handle = @ptrCast(&markers[0]) },
        .foreign_realm = .{ .handle = @ptrCast(&markers[4]) },
        .message = .{ .handle = @ptrCast(&markers[1]) },
        .exception = .{ .handle = @ptrCast(&markers[2]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .createExceptionObject = Host.create,
        .getRealm = Host.realmOf,
        .throwException = Host.raise,
    };

    try std.testing.expect(sameValue(state.exception, try createExceptionInRealm(&adapter, .dom_exception, state.realm, "DOMException", state.message, "NotFoundError")));
    try std.testing.expectEqual(@as(usize, 1), state.calls);
    try std.testing.expectEqual(ExceptionKind.dom_exception, state.last_kind);
    try std.testing.expect(sameValue(state.realm, state.last_realm.?));
    try std.testing.expectEqualStrings("DOMException", state.last_type);
    try std.testing.expect(sameValue(state.message, state.last_message.?));
    try std.testing.expectEqualStrings("NotFoundError", state.last_name.?);
    try std.testing.expect(sameValue(state.exception, try createExceptionInRealm(&adapter, .dom_exception, state.realm, "NotFoundError", state.message, "NotFoundError")));
    try std.testing.expectEqual(@as(usize, 2), state.calls);
    try std.testing.expectEqualStrings("NotFoundError", state.last_type);
    try std.testing.expectError(error.Exception, throwException(&adapter, state.exception));
    try std.testing.expectEqual(@as(usize, 1), state.throws);
    try std.testing.expect(sameValue(state.exception, state.last_thrown.?));
    const primitive_realm = Value{ .handle = @ptrCast(&markers[3]) };
    try std.testing.expectError(error.TypeError, createExceptionInRealm(&adapter, .simple, primitive_realm, "Error", state.message, null));
    try std.testing.expectError(error.TypeError, createExceptionInRealm(&adapter, .simple, state.foreign_realm, "Error", state.message, null));
    try std.testing.expectError(error.TypeError, createExceptionInRealm(&adapter, .dom_exception, state.realm, "DOMException", state.message, null));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9581-L9612 #L10805-L10815 extended and legacy extended attributes stay explicit host policy" {
    const State = struct {
        source: BufferSource,
        null_value: Value,
        result: Value,
        releases: usize = 0,
        calls: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(userdata: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            state(userdata).calls += 1;
            return state(userdata).result;
        }
        fn buffer(userdata: *anyopaque, _: Value) Error!BufferSource {
            return state(userdata).source;
        }
        fn release(userdata: *anyopaque, _: *const BufferSource) void {
            state(userdata).releases += 1;
        }
        fn callable(_: *anyopaque, _: Value) Error!bool {
            return false;
        }
    };

    var bytes = [_]u8{ 1, 2, 3 };
    var null_marker: u8 = 0;
    var result_marker: u8 = 1;
    var state = State{
        .source = .{
            .kind = .array_buffer_view,
            .bytes = bytes[0..],
            .byte_offset = 4,
            .byte_length = bytes.len,
            .lifetime = .shared,
            .shared = true,
            .resizable = true,
            .release = Host.release,
        },
        .null_value = .{ .handle = @ptrCast(&null_marker) },
        .result = .{ .handle = @ptrCast(&result_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isCallable = Host.callable,
        .bufferSource = Host.buffer,
    };

    var source = try toBufferSource(&adapter, state.null_value);
    try std.testing.expect(source.shared);
    try std.testing.expect(source.resizable);
    releaseBufferSource(&adapter, &source);
    try std.testing.expectEqual(@as(usize, 1), state.releases);
    const callback_result = try invokeCallbackWithLegacyNull(&adapter, state.null_value, state.null_value, &.{}, state.null_value);
    try std.testing.expect(sameValue(state.null_value, callback_result));
    try std.testing.expectEqual(@as(usize, 0), state.calls);
}

test "runtime WHATWG platform internal-method cluster rejects primitive receivers before host dispatch" {
    const State = struct {
        object: Value,
        primitive: Value,
        calls: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn own(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyResult {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn has(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!bool {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn descriptor(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!PropertyDescriptorResult {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn define(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: PropertyDescriptor) Error!bool {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn prototype(userdata: *anyopaque, _: Value) Error!PrototypeResult {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn setPrototype(userdata: *anyopaque, _: Value, _: ?Value) Error!bool {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn extensible(userdata: *anyopaque, _: Value) Error!bool {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn set(userdata: *anyopaque, _: Value, _: OwnPropertyKey, _: Value) Error!void {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn delete(userdata: *anyopaque, _: Value, _: OwnPropertyKey) Error!bool {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn enumerate(userdata: *anyopaque, _: Value) Error!OwnPropertyKeys {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn legacyGet(userdata: *anyopaque, _: Value, _: u32) Error!PropertyResult {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn collectionSize(userdata: *anyopaque, _: KeyedCollectionKind, _: Value) Error!usize {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn next(userdata: *anyopaque, _: Value) Error!IteratorStep {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn asyncNext(userdata: *anyopaque, _: Value) Error!PromiseResolution {
            state(userdata).calls += 1;
            return error.Exception;
        }
        fn asyncClose(userdata: *anyopaque, _: Value, _: IteratorCompletion) Error!AsyncIteratorCloseResult {
            state(userdata).calls += 1;
            return error.Exception;
        }
    };

    var object_marker: u8 = 0;
    var primitive_marker: u8 = 1;
    var state = State{
        .object = .{ .handle = @ptrCast(&object_marker) },
        .primitive = .{ .handle = @ptrCast(&primitive_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .getOwnProperty = Host.own,
        .hasOwnProperty = Host.has,
        .getOwnPropertyDescriptor = Host.descriptor,
        .defineOwnProperty = Host.define,
        .getPrototypeOf = Host.prototype,
        .setPrototypeOf = Host.setPrototype,
        .isExtensible = Host.extensible,
        .preventExtensions = Host.extensible,
        .setProperty = Host.set,
        .deleteProperty = Host.delete,
        .hasProperty = Host.has,
        .ownPropertyKeys = Host.enumerate,
        .legacyIndexedGet = Host.legacyGet,
        .keyedCollectionSize = Host.collectionSize,
        .iteratorNext = Host.next,
        .asyncIteratorNext = Host.asyncNext,
        .asyncIteratorClose = Host.asyncClose,
    };
    const primitive = state.primitive;
    const key = OwnPropertyKey{ .string = "x" };
    const descriptor = PropertyDescriptor{ .value = state.object };

    try std.testing.expectError(error.TypeError, getOwnProperty(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, hasOwnProperty(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, getOwnPropertyDescriptor(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, defineOwnProperty(&adapter, primitive, key, descriptor));
    try std.testing.expectError(error.TypeError, getPrototypeOf(&adapter, primitive));
    try std.testing.expectError(error.TypeError, setPrototypeOf(&adapter, primitive, null));
    try std.testing.expectError(error.TypeError, isExtensible(&adapter, primitive));
    try std.testing.expectError(error.TypeError, preventExtensions(&adapter, primitive));
    try std.testing.expectError(error.TypeError, setProperty(&adapter, primitive, key, state.object));
    try std.testing.expectError(error.TypeError, deleteProperty(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, hasProperty(&adapter, primitive, key));
    try std.testing.expectError(error.TypeError, ownPropertyKeys(&adapter, primitive));
    try std.testing.expectError(error.TypeError, legacyIndexedGet(&adapter, primitive, 0));
    try std.testing.expectError(error.TypeError, keyedCollectionSize(&adapter, .maplike, primitive));
    try std.testing.expectError(error.TypeError, iteratorNext(&adapter, primitive));
    try std.testing.expectError(error.TypeError, asyncIteratorNext(&adapter, primitive));
    try std.testing.expectError(error.TypeError, asyncIteratorClose(&adapter, primitive, .normal));
    try std.testing.expectEqual(@as(usize, 0), state.calls);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d #L12792 #L12947 #L13009 #L13087 #L14632 property and iterator protocol dispatch preserves receiver, cleanup, and exception identity" {
    const State = struct {
        object: Value,
        iterator: Value,
        to_string: Value,
        next: Value,
        return_method: Value,
        async_next: Value,
        async_return: Value,
        iterator_result: Value,
        step_value: Value,
        close_result: Value,
        async_result: Value,
        promise: Value,
        string_result: Value,
        undefined: Value,
        exception: Value,
        property_releases: usize = 0,
        promise_releases: usize = 0,
        calls: usize = 0,
        last_receiver: ?Value = null,
        has_return: bool = true,
        async_mode: bool = false,
        fail_to_string: bool = false,
        fail_return: bool = false,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn same(left: Value, right: Value) bool {
            return sameValue(left, right);
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const s = state(userdata);
            if (same(value, s.undefined)) return .undefined;
            if (same(value, s.to_string) or same(value, s.next) or same(value, s.return_method) or
                same(value, s.async_next) or same(value, s.async_return)) return .function;
            if (same(value, s.string_result)) return .string;
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn legacyGet(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn releaseProperty(userdata: *anyopaque, _: *const PropertyResult) void {
            state(userdata).property_releases += 1;
        }
        fn property(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyResult {
            const s = state(userdata);
            const name = switch (key) {
                .string => |value| value,
                .symbol => return error.Unsupported,
            };
            const value = if (std.mem.eql(u8, name, "toString")) s.to_string else if (std.mem.eql(u8, name, "next")) if (s.async_mode) s.async_next else s.next else if (std.mem.eql(u8, name, "return")) if (s.has_return) if (s.async_mode) s.async_return else s.return_method else s.undefined else return error.TypeError;
            return .{ .value = value, .lifetime = .owned, .release = releaseProperty };
        }
        fn callable(userdata: *anyopaque, value: Value) Error!bool {
            const s = state(userdata);
            return same(value, s.to_string) or same(value, s.next) or same(value, s.return_method) or same(value, s.async_next) or same(value, s.async_return);
        }
        fn call(userdata: *anyopaque, function: Value, receiver: Value, _: []const Value) Error!Value {
            const s = state(userdata);
            s.calls += 1;
            s.last_receiver = receiver;
            if (!same(receiver, s.object) and !same(receiver, s.iterator)) return error.TypeError;
            if (same(function, s.to_string)) {
                if (!same(receiver, s.object)) return error.TypeError;
                if (s.fail_to_string) return error.Exception;
                return s.string_result;
            }
            if (same(function, s.next)) return s.iterator_result;
            if (same(function, s.return_method)) {
                if (s.fail_return) return error.Exception;
                return s.close_result;
            }
            if (same(function, s.async_next) or same(function, s.async_return)) return s.async_result;
            return error.TypeError;
        }
        fn decode(userdata: *anyopaque, result: Value) Error!IteratorStep {
            const s = state(userdata);
            if (!same(result, s.iterator_result)) return error.TypeError;
            return .{ .value = s.step_value, .done = false };
        }
        fn resolve(userdata: *anyopaque, value: Value) Error!PromiseResolution {
            const s = state(userdata);
            if (!same(value, s.async_result)) return error.TypeError;
            return .{ .promise = s.promise, .lifetime = .owned, .release = releasePromise };
        }
        fn releasePromise(userdata: *anyopaque, _: *const PromiseResolution) void {
            state(userdata).promise_releases += 1;
        }
        fn exception(userdata: *anyopaque) ?Value {
            return state(userdata).exception;
        }
    };
    var markers: [14]u8 = undefined;
    var undefined_marker: u8 = 0;
    var exception_marker: u8 = 0;
    var s = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .iterator = .{ .handle = @ptrCast(&markers[1]) },
        .to_string = .{ .handle = @ptrCast(&markers[2]) },
        .next = .{ .handle = @ptrCast(&markers[3]) },
        .return_method = .{ .handle = @ptrCast(&markers[4]) },
        .async_next = .{ .handle = @ptrCast(&markers[5]) },
        .async_return = .{ .handle = @ptrCast(&markers[6]) },
        .iterator_result = .{ .handle = @ptrCast(&markers[7]) },
        .step_value = .{ .handle = @ptrCast(&markers[8]) },
        .close_result = .{ .handle = @ptrCast(&markers[9]) },
        .async_result = .{ .handle = @ptrCast(&markers[10]) },
        .promise = .{ .handle = @ptrCast(&markers[11]) },
        .string_result = .{ .handle = @ptrCast(&markers[12]) },
        .undefined = .{ .handle = @ptrCast(&undefined_marker) },
        .exception = .{ .handle = @ptrCast(&exception_marker) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&s),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.legacyGet,
        .getProperty = Host.property,
        .call = Host.call,
        .isCallable = Host.callable,
        .decodeIteratorStep = Host.decode,
        .promiseResolve = Host.resolve,
        .exceptionValue = Host.exception,
    };
    try std.testing.expect(sameValue(s.string_result, try invokeToString(&adapter, s.object)));
    try std.testing.expect(sameValue(s.object, s.last_receiver.?));
    try std.testing.expectEqual(@as(usize, 1), s.property_releases);
    s.fail_to_string = true;
    try std.testing.expectError(error.Exception, invokeToString(&adapter, s.object));
    try std.testing.expect(sameValue(s.exception, observeException(&adapter, error.Exception).value.?));
    try std.testing.expectEqual(@as(usize, 2), s.property_releases);
    s.fail_to_string = false;
    const step = try iteratorNextProperty(&adapter, s.iterator);
    try std.testing.expect(sameValue(s.step_value, step.value));
    try std.testing.expect(!step.done);
    try std.testing.expectEqual(IteratorCloseResult.closed, try iteratorCloseProperty(&adapter, s.iterator, .abrupt));
    try std.testing.expectEqual(@as(usize, 4), s.property_releases);
    s.has_return = false;
    try std.testing.expectEqual(IteratorCloseResult.no_return, try iteratorCloseProperty(&adapter, s.iterator, .normal));
    try std.testing.expectEqual(@as(usize, 5), s.property_releases);
    s.has_return = true;
    s.fail_return = true;
    try std.testing.expectError(error.Exception, iteratorCloseProperty(&adapter, s.iterator, .abrupt));
    try std.testing.expect(sameValue(s.exception, observeException(&adapter, error.Exception).value.?));
    try std.testing.expectEqual(@as(usize, 6), s.property_releases);
    s.fail_return = false;
    s.async_mode = true;
    var next_promise = try asyncIteratorNextProperty(&adapter, s.iterator);
    try std.testing.expect(sameValue(s.promise, next_promise.promise));
    releasePromiseResolution(&adapter, &next_promise);
    var close = try asyncIteratorCloseProperty(&adapter, s.iterator, .abrupt);
    try std.testing.expectEqual(IteratorCloseResult.closed, close.status);
    releaseAsyncIteratorClose(&adapter, &close);
    s.has_return = false;
    const no_return = try asyncIteratorCloseProperty(&adapter, s.iterator, .normal);
    try std.testing.expectEqual(IteratorCloseResult.no_return, no_return.status);
    try std.testing.expect(no_return.resolution == null);
    try std.testing.expectEqual(@as(usize, 2), s.promise_releases);
    try std.testing.expectEqual(@as(usize, 9), s.property_releases);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d #L7184 #L7232 DOMString and USVString conversion preserve code units and replace unpaired surrogates" {
    const State = struct {
        null_value: Value,
        source: []const u16,
        string_calls: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).null_value)) .null else .string;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(userdata: *anyopaque, _: Value, allocator: std.mem.Allocator) Error![]u16 {
            const current = state(userdata);
            current.string_calls += 1;
            return allocator.dupe(u16, current.source);
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
    };

    var null_marker: u8 = 0;
    var value_marker: u8 = 1;
    const null_value = Value{ .handle = @ptrCast(&null_marker) };
    const value = Value{ .handle = @ptrCast(&value_marker) };
    const source = [_]u16{ 0xD800, 'A', 0xD83D, 0xDE00, 0xDC00 };
    var state = State{ .null_value = null_value, .source = &source };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
    };

    const dom = try convertDomString(&adapter, value, std.testing.allocator, false);
    defer std.testing.allocator.free(dom);
    try std.testing.expectEqualSlices(u16, &source, dom);

    const usv = try convertUsvString(&adapter, value, std.testing.allocator, false);
    defer std.testing.allocator.free(usv);
    const expected = [_]u16{ 0xFFFD, 'A', 0xD83D, 0xDE00, 0xFFFD };
    try std.testing.expectEqualSlices(u16, &expected, usv);

    const empty = try convertUsvString(&adapter, null_value, std.testing.allocator, true);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
    try std.testing.expectEqual(@as(usize, 2), state.string_calls);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d #L11529 #L11544 #L11550 default toJSON collects inherited JSON attributes in ordered-map order" {
    const State = struct {
        object: Value,
        values: [4]Value,
        property_calls: usize = 0,
        property_releases: usize = 0,
        security_checks: usize = 0,
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(_: *anyopaque, _: Value) Error!ValueKind {
            return .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn release(userdata: *anyopaque, _: *const PropertyResult) void {
            state(userdata).property_releases += 1;
        }
        fn property(userdata: *anyopaque, _: Value, key: OwnPropertyKey) Error!PropertyResult {
            const current = state(userdata);
            const name = switch (key) {
                .string => |value| value,
                .symbol => return error.Unsupported,
            };
            current.property_calls += 1;
            const index: usize = if (std.mem.eql(u8, name, "a"))
                if (current.property_calls == 1) 0 else 3
            else if (std.mem.eql(u8, name, "c")) 2 else return error.TypeError;
            return .{ .value = current.values[index], .lifetime = .owned, .release = release };
        }
        fn security(userdata: *anyopaque, _: Value, identifier: PropertyKey, operation: SecurityOperation) Error!void {
            const current = state(userdata);
            if (operation != .getter or identifier.len == 0) return error.TypeError;
            current.security_checks += 1;
        }
    };

    var markers: [5]u8 = undefined;
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .values = .{
            .{ .handle = @ptrCast(&markers[1]) },
            .{ .handle = @ptrCast(&markers[2]) },
            .{ .handle = @ptrCast(&markers[3]) },
            .{ .handle = @ptrCast(&markers[4]) },
        },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .getProperty = Host.property,
        .call = Host.call,
        .securityCheck = Host.security,
    };
    const base_attributes = [_]DefaultToJsonAttribute{
        .{ .identifier = "a" },
        .{ .identifier = "notJson", .json_type = false },
    };
    const middle_attributes = [_]DefaultToJsonAttribute{.{ .identifier = "ignored" }};
    const derived_attributes = [_]DefaultToJsonAttribute{
        .{ .identifier = "c" },
        .{ .identifier = "a" },
    };
    const stack = [_]DefaultToJsonInterface{
        .{ .has_default_to_json = true, .attributes = &derived_attributes },
        .{ .has_default_to_json = false, .attributes = &middle_attributes },
        .{ .has_default_to_json = true, .attributes = &base_attributes },
    };
    var storage: [2]DefaultToJsonEntry = undefined;
    const entries = try collectDefaultToJsonAttributes(&adapter, state.object, &stack, &storage);
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqualStrings("a", entries[0].identifier);
    try std.testing.expectEqualStrings("c", entries[1].identifier);
    try std.testing.expect(sameValue(state.values[3], entries[0].value.value));
    try std.testing.expect(sameValue(state.values[2], entries[1].value.value));
    try std.testing.expectEqual(@as(usize, 3), state.property_calls);
    try std.testing.expectEqual(@as(usize, 3), state.security_checks);
    try std.testing.expectEqual(@as(usize, 1), state.property_releases);
    releaseDefaultToJsonEntries(&adapter, entries);
    releaseDefaultToJsonEntries(&adapter, entries);
    try std.testing.expectEqual(@as(usize, 3), state.property_releases);
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d #L11964 #L12023 #L12036 #L12052 #L12060 default async iterator state serializes ongoing operations and finish transitions" {
    const State = struct {
        primitive: Value,
    };
    const Host = struct {
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            const state: *State = @ptrCast(@alignCast(userdata));
            return if (sameValue(value, state.primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
    };

    var markers: [4]u8 = undefined;
    var state = State{ .primitive = .{ .handle = @ptrCast(&markers[3]) } };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
    };
    const target = Value{ .handle = @ptrCast(&markers[0]) };
    const first = Value{ .handle = @ptrCast(&markers[1]) };
    const second = Value{ .handle = @ptrCast(&markers[2]) };
    var iterator = try createDefaultAsyncIteratorState(&adapter, target, .key_value);
    try std.testing.expect(sameValue(target, iterator.target));
    try std.testing.expectEqual(AsyncIteratorKind.key_value, iterator.kind);
    try std.testing.expectEqual(AsyncIteratorStepDisposition.started, try beginDefaultAsyncIteratorOperation(&adapter, &iterator, first));
    try std.testing.expect(iterator.ongoing_promise != null);
    try std.testing.expectEqual(AsyncIteratorStepDisposition.queued, try beginDefaultAsyncIteratorOperation(&adapter, &iterator, second));
    try std.testing.expectError(error.TypeError, completeDefaultAsyncIteratorOperation(&iterator, first, false));
    try std.testing.expect(sameValue(second, iterator.ongoing_promise.?));
    try completeDefaultAsyncIteratorOperation(&iterator, second, false);
    try std.testing.expect(iterator.ongoing_promise == null);
    try std.testing.expect(!iterator.is_finished);
    try std.testing.expectEqual(AsyncIteratorStepDisposition.started, try beginDefaultAsyncIteratorOperation(&adapter, &iterator, first));
    try rejectDefaultAsyncIteratorOperation(&iterator, first);
    try std.testing.expect(iterator.ongoing_promise == null);
    try std.testing.expect(iterator.is_finished);
    try std.testing.expectEqual(AsyncIteratorStepDisposition.finished, try beginDefaultAsyncIteratorOperation(&adapter, &iterator, second));
    try std.testing.expectError(error.TypeError, beginDefaultAsyncIteratorOperation(&adapter, &iterator, state.primitive));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L11904 #L12648 async iterable method preflight preserves ordering and avoids duplicate platform inspection" {
    const State = struct {
        object: Value,
        primitive: Value,
        iterator: Value,
        target_realm: Value,
        foreign_realm: Value,
        platform: bool = true,
        implements: bool = true,
        cross_realm: bool = false,
        platform_calls: usize = 0,
        interface_calls: usize = 0,
        security_calls: usize = 0,
        create_calls: usize = 0,
        created_target: ?Value = null,
        created_kind: ?AsyncIteratorKind = null,
        last_interface: PropertyKey = "",
        last_name: PropertyKey = "",
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn platform(userdata: *anyopaque, _: Value) Error!bool {
            const value_state = state(userdata);
            value_state.platform_calls += 1;
            return value_state.platform;
        }
        fn implements(userdata: *anyopaque, _: Value, identifier: PropertyKey) Error!bool {
            const value_state = state(userdata);
            value_state.interface_calls += 1;
            value_state.last_interface = identifier;
            return value_state.implements;
        }
        fn security(userdata: *anyopaque, _: Value, identifier: PropertyKey, operation: SecurityOperation) Error!void {
            const value_state = state(userdata);
            value_state.security_calls += 1;
            value_state.last_name = identifier;
            if (operation != .method) return error.TypeError;
        }
        fn createAsyncIterator(userdata: *anyopaque, target: Value, kind: AsyncIteratorKind) Error!Value {
            const value_state = state(userdata);
            value_state.create_calls += 1;
            value_state.created_target = target;
            value_state.created_kind = kind;
            return value_state.iterator;
        }
        fn realm(userdata: *anyopaque, value: Value) Error!Value {
            const value_state = state(userdata);
            if (sameValue(value, value_state.object)) return value_state.target_realm;
            if (sameValue(value, value_state.iterator)) {
                return if (value_state.cross_realm) value_state.foreign_realm else value_state.target_realm;
            }
            return error.TypeError;
        }
    };

    var markers: [5]u8 = .{ 0, 1, 2, 3, 4 };
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .primitive = .{ .handle = @ptrCast(&markers[1]) },
        .iterator = .{ .handle = @ptrCast(&markers[2]) },
        .target_realm = .{ .handle = @ptrCast(&markers[3]) },
        .foreign_realm = .{ .handle = @ptrCast(&markers[4]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .isPlatformObject = Host.platform,
        .implementsInterface = Host.implements,
        .securityCheck = Host.security,
        .createDefaultAsyncIterator = Host.createAsyncIterator,
        .getRealm = Host.realm,
    };
    const descriptor = AsyncIteratorMethodDescriptor{
        .interface_identifier = "AsyncCollection",
        .method_identifier = "keys",
        .kind = .key,
    };

    const iterator = try prepareDefaultAsyncIteratorMethod(&adapter, state.object, descriptor);
    try std.testing.expect(sameValue(state.object, iterator.target));
    try std.testing.expectEqual(AsyncIteratorKind.key, iterator.kind);
    try std.testing.expectEqual(@as(usize, 1), state.platform_calls);
    try std.testing.expectEqual(@as(usize, 1), state.interface_calls);
    try std.testing.expectEqual(@as(usize, 1), state.security_calls);
    try std.testing.expectEqualStrings("AsyncCollection", state.last_interface);
    try std.testing.expectEqualStrings("keys", state.last_name);

    const created = try createDefaultAsyncIterator(&adapter, state.object, descriptor);
    try std.testing.expect(sameValue(state.iterator, created.object));
    try std.testing.expect(sameValue(state.object, created.state.target));
    try std.testing.expectEqual(AsyncIteratorKind.key, created.state.kind);
    try std.testing.expectEqual(@as(usize, 1), state.create_calls);
    try std.testing.expect(sameValue(state.object, state.created_target.?));
    try std.testing.expectEqual(AsyncIteratorKind.key, state.created_kind.?);

    state.cross_realm = true;
    try std.testing.expectError(error.TypeError, createDefaultAsyncIterator(&adapter, state.object, descriptor));
    try std.testing.expectEqual(@as(usize, 2), state.create_calls);

    state.platform = false;
    try std.testing.expectError(error.TypeError, prepareDefaultAsyncIteratorMethod(&adapter, state.object, descriptor));
    try std.testing.expectEqual(@as(usize, 4), state.platform_calls);
    try std.testing.expectEqual(@as(usize, 3), state.interface_calls);
    try std.testing.expectEqual(@as(usize, 3), state.security_calls);

    try std.testing.expectError(error.TypeError, createDefaultAsyncIterator(&adapter, state.object, descriptor));
    try std.testing.expectEqual(@as(usize, 2), state.create_calls);

    state.platform = true;
    state.implements = false;
    try std.testing.expectError(error.TypeError, prepareDefaultAsyncIteratorMethod(&adapter, state.object, descriptor));
    try std.testing.expectEqual(@as(usize, 6), state.platform_calls);
    try std.testing.expectEqual(@as(usize, 4), state.interface_calls);
    try std.testing.expectEqual(@as(usize, 4), state.security_calls);

    try std.testing.expectError(error.TypeError, prepareDefaultAsyncIteratorMethod(&adapter, state.primitive, descriptor));
    try std.testing.expectEqual(@as(usize, 6), state.platform_calls);
    try std.testing.expectError(error.TypeError, prepareDefaultAsyncIteratorMethod(&adapter, state.object, .{
        .interface_identifier = "",
        .method_identifier = "keys",
        .kind = .key,
    }));
}

test "runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d #L4941-L4957 (inventory algorithm-line-5391/5401) QuotaExceededError serialization delegates DOMException and preserves nullable slots" {
    const State = struct {
        object: Value,
        primitive: Value,
        payload: Value,
        stored: QuotaExceededErrorState = .{},
        order: [4]u8 = undefined,
        order_len: usize = 0,
        serialize_calls: usize = 0,
        deserialize_calls: usize = 0,
        set_calls: usize = 0,
        release_calls: usize = 0,

        fn push(self: *@This(), marker: u8) void {
            self.order[self.order_len] = marker;
            self.order_len += 1;
        }
    };
    const Host = struct {
        fn state(userdata: *anyopaque) *State {
            return @ptrCast(@alignCast(userdata));
        }
        fn typeOf(userdata: *anyopaque, value: Value) Error!ValueKind {
            return if (sameValue(value, state(userdata).primitive)) .number else .object;
        }
        fn number(_: *anyopaque, _: Value) Error!f64 {
            return 0;
        }
        fn string(_: *anyopaque, _: Value, _: std.mem.Allocator) Error![]u16 {
            return &.{};
        }
        fn get(_: *anyopaque, _: Value, _: PropertyKey) Error!Value {
            return error.Unsupported;
        }
        fn call(_: *anyopaque, _: Value, _: Value, _: []const Value) Error!Value {
            return error.Unsupported;
        }
        fn serialize(userdata: *anyopaque, value: Value) Error!SerializedDomException {
            const current = state(userdata);
            if (!sameValue(value, current.object)) return error.TypeError;
            current.serialize_calls += 1;
            current.push('S');
            return .{ .payload = current.payload, .lifetime = .owned, .release = release };
        }
        fn release(userdata: *anyopaque, _: *const SerializedDomException) void {
            state(userdata).release_calls += 1;
        }
        fn getState(userdata: *anyopaque, value: Value) Error!QuotaExceededErrorState {
            const current = state(userdata);
            if (!sameValue(value, current.object)) return error.TypeError;
            current.push('G');
            return current.stored;
        }
        fn deserialize(userdata: *anyopaque, payload: Value, value: Value) Error!void {
            const current = state(userdata);
            if (!sameValue(payload, current.payload) or !sameValue(value, current.object)) return error.TypeError;
            current.deserialize_calls += 1;
            current.push('D');
        }
        fn setState(userdata: *anyopaque, value: Value, next: QuotaExceededErrorState) Error!void {
            const current = state(userdata);
            if (!sameValue(value, current.object)) return error.TypeError;
            current.set_calls += 1;
            current.push('T');
            current.stored = next;
        }
    };

    var markers: [4]u8 = undefined;
    var state = State{
        .object = .{ .handle = @ptrCast(&markers[0]) },
        .primitive = .{ .handle = @ptrCast(&markers[1]) },
        .payload = .{ .handle = @ptrCast(&markers[2]) },
    };
    const adapter = Adapter{
        .userdata = @ptrCast(&state),
        .typeOf = Host.typeOf,
        .toNumber = Host.number,
        .toStringUtf16 = Host.string,
        .get = Host.get,
        .call = Host.call,
        .serializeDomException = Host.serialize,
        .deserializeDomException = Host.deserialize,
        .getQuotaExceededErrorState = Host.getState,
        .setQuotaExceededErrorState = Host.setState,
    };

    state.stored = .{ .quota = 10, .requested = 20 };
    var serialized = try serializeQuotaExceededError(&adapter, state.object);
    try std.testing.expectEqual(@as(?f64, 10), serialized.quota);
    try std.testing.expectEqual(@as(?f64, 20), serialized.requested);
    try std.testing.expect(sameValue(state.payload, serialized.dom_exception.payload));
    try std.testing.expectEqualSlices(u8, "SG", state.order[0..state.order_len]);
    releaseQuotaExceededSerialization(&adapter, &serialized);
    releaseQuotaExceededSerialization(&adapter, &serialized);
    try std.testing.expectEqual(@as(usize, 1), state.release_calls);

    state.order_len = 0;
    try deserializeQuotaExceededError(&adapter, &.{
        .dom_exception = .{ .payload = state.payload },
        .quota = null,
        .requested = 7,
    }, state.object);
    try std.testing.expectEqualSlices(u8, "DT", state.order[0..state.order_len]);
    try std.testing.expectEqual(@as(?f64, null), state.stored.quota);
    try std.testing.expectEqual(@as(?f64, 7), state.stored.requested);

    state.order_len = 0;
    state.stored = .{ .quota = 10, .requested = 9 };
    try std.testing.expectError(error.RangeError, serializeQuotaExceededError(&adapter, state.object));
    try std.testing.expectEqual(@as(usize, 2), state.release_calls);
    try std.testing.expectEqualSlices(u8, "SG", state.order[0..state.order_len]);
    try std.testing.expectError(error.RangeError, deserializeQuotaExceededError(&adapter, &.{
        .dom_exception = .{ .payload = state.payload },
        .quota = 10,
        .requested = 9,
    }, state.object));
    try std.testing.expectEqual(@as(usize, 1), state.deserialize_calls);
    try std.testing.expectEqual(@as(usize, 1), state.set_calls);
    try std.testing.expectError(error.TypeError, serializeQuotaExceededError(&adapter, state.primitive));
    try std.testing.expectError(error.RangeError, validateQuotaExceededErrorState(.{ .quota = -1 }));
}
