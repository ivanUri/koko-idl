# V8 adapter boundary

`koko-idl` intentionally does not import V8. The standalone `runtime.Adapter`
exposes the minimum engine-neutral operations required by generated/runtime
policies: type inspection, numeric and UTF-16 string coercion, property access,
function calls, optional boolean/iterator operations and exception observation.
Borrowed values carry an explicit lifetime classification.

The V8 implementation remains in `koko-core/src/core/js/` and `koko-v8`. The
following are not verified by the standalone repository:

- V8 version, pointer-compression profile and wrapper ABI;
- persistent/temporary handle ownership and garbage collection;
- execution realms, context teardown, thread affinity and reentrant callbacks;
- ArrayBuffer detachment/shared memory and Promise/microtask scheduling;
- actual generated binding invocation through JavaScript.

The next gate is a separate optional adapter/integration job, not a dependency
of the compiler core.
