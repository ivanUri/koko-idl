# koko-core integration

`koko-idl` does not import `koko-core` and keeps the dependency direction:

```text
koko-core -> koko-idl -> no browser runtime
```

The `koko-core` audit identified existing V8-coupled integer, float, string,
dictionary, sequence, union, overload and callback pilots. They remain
reference behavior and migration inputs; no source was copied. `koko-idl` now
contains the corresponding pure numeric/string algorithms, canonical IR
metadata, iterator-backed sequence policy and union branch contract. The next
safe step is a separate integration branch that adapts one representative
interface through `runtime.Adapter`, compares observable behavior, and runs
native/V8 regression gates before removing any legacy path.

Current status: `BLOCKED` until those native prerequisites and licensing gates
are available in a verified integration branch.
