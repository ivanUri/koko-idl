# Koko-IDL release audit — 2026-12-17

## Scope and method

This is a release-readiness audit performed at commit
`b1242ab` (`test: harden optimized runtime fixture and release workflow`).  `AGENTS.md`,
all files under `conformance/`, the source-pinned JSON ledgers, and the
conformance scripts were inspected.

The audit does not promote any row to `PASS` without row-specific evidence.
The release ledger gate and its unit tests are checked in, and
`conformance/workflow.py test` was run with the pinned Zig 0.17.1 toolchain.
The 27 rows that remain `UNTESTED` are intentionally preserved.

The following targeted checks were run with the pinned Zig 0.17.1 toolchain:

| Check | Observed result |
| --- | --- |
| `py -m unittest conformance/test_inventory.py -v` | 3 tests exited 0 |
| `py conformance/test_grammar_alternatives.py` | reported 312 alternatives across 117 productions |
| `py conformance/test_parser_reference.py` | reported 31 accepted and 6 rejected |
| `py conformance/test_semantic_reference.py` | reported 21 accepted and 55 rejected |
| `py conformance/test_conversion_reference.py` | exited 0; scalar conversion and string test commands completed |
| `py conformance/workflow.py test` | exited 0; pinned parser, grammar, semantic, conversion, runtime/composite, IR/codegen and release-ledger gates completed |
| `py conformance/test_stability_reference.py` | passed: malformed 2000, mutation 256, generated 3 fixtures / 12 optimization variants, benchmark 2 runs / 6 stages |
| `zig test src/root.zig -OReleaseFast/-OReleaseSmall` | 385/385 passed in each optimized mode |

These results verify the commands and checked-in corpora above.  They are not
an independent certification of every inventory row.

## Denominator and status reconciliation

The ledgers use two related denominators:

| Source | Rows | Recorded status |
| --- | ---: | --- |
| `inventory.json` actual entries | 719 | 692 `PASS`, 27 `UNTESTED`, 0 `FAILED`, 0 `BLOCKED` |
| `progress.json` requirement keys | 724 | 697 `PASS`, 27 `UNTESTED`, 0 `FAILED`, 0 `BLOCKED` |

The 719 actual inventory rows are:

* 561 `whatwg_structural` rows;
* 158 `gecko_bootstrap` rows, of which 81 are `gecko.parser` and 77 are
  preserved cross-cutting bootstrap rows (conversion, attributes, maplike and
  setlike).

The additional five progress/map keys are integrity rows, not additional
behavior rows:

* `inventory.whatwg_source_pin`
* `inventory.gecko_source_pin`
* `inventory.structural_classification`
* `inventory.package_assignment`
* `inventory.independent_checks`

All 719 actual inventory IDs are present in progress, and their status labels
are aligned.  Therefore `724` is the current ledger denominator, while the
behavioral/structural inventory itself contains `719` rows.  `report.py`
reports the latter denominator.

### Package reconciliation

| Package | Total | Recorded `PASS` | `UNTESTED` | `IMPLEMENTED` | `UNAUDITED` |
| --- | ---: | ---: | ---: | ---: | ---: |
| conversion | 140 | 140 | 0 | 77 | 63 |
| lexer | 7 | 7 | 0 | 7 | 0 |
| parser | 117 | 117 | 0 | 117 | 0 |
| runtime | 206 | 193 | 13 | 32 | 174 |
| semantic | 249 | 235 | 14 | 101 | 148 |
| **actual inventory** | **719** | **692** | **27** | **334** | **385** |

There are 271 actual rows recorded as `PASS` while still marked
`implementation_status: UNAUDITED`.  This is a release-audit risk, not a
reason to change their status in this report.

## Duplicate and false-positive audit

Structural IDs are unique: 719 inventory IDs have 719 unique values.  The
grammar corpus also has 312 unique case IDs and 312 unique
`production/alternative` pairs.  The accepted/rejected parser and semantic
reference arrays contain no duplicate source strings.

The main duplication is evidence provenance rather than row identity:

* one grammar evidence string is reused by 117 rows;
* one full-workflow evidence string is reused by 69 rows;
* 231 recorded `PASS` rows contain the sentence
  `Source regression also passed at commit 9626b77.` four times.

`test_inventory.py`, `report.py`, and `workflow.py validate` check status
shape, mapping, non-empty commands/commits/evidence, source pins and counts.
They do not execute each row's declared test command or prove that the
evidence actually exercises that row's normative behavior.  Consequently,
the recorded status is useful ledger state but is not by itself independent
behavioral evidence.

There are also 88 recorded `PASS` rows whose review class is
`SCOPE_ANCHOR`.  Those rows establish inventory scope and should not be
interpreted as 88 standalone behavior tests.  The 158
`BOOTSTRAP_PRESERVED` rows likewise represent preserved reference/bootstrap
coverage; this audit did not execute upstream Gecko parser tests.

## Grammar corpus (312 alternatives)

The JSON is internally consistent: 312 cases, 117 productions, unique case
IDs and unique production/alternative pairs.  The targeted parser run exited
successfully and reported all 312 generated cases accepted.

There are 17 cases with an empty `source` field:

* 3 epsilon alternatives: `Definitions`, `Identifiers`, and `Integers`;
* 14 non-epsilon alternatives in `ExtendedAttribute*`, `IdentifierList`,
  `Identifiers`, `IntegerList`, and `Integers` continuation productions.

The generator constructs one complete `Definitions` derivation per selected
alternative.  For the 14 non-epsilon empty cases, the checked-in fixture is
only a comment and therefore does not contain tokens demonstrating the
selected RHS.  The aggregate parser invocation can still accept that input
through the empty `Definitions` path.  Thus the command proves corpus count
and aggregate parser acceptance, but does not independently prove those 14
alternative behaviors.  No grammar JSON was changed.

## WHATWG anchors

The 561 WHATWG rows all have in-range source lines, and every URL `#L...`
fragment agrees with the recorded line.  Of 169 rows with explicit anchors,
166 have the anchor on the recorded line.  Three rows have a stale line
number while their explicit `id` anchor still resolves in the pinned
`99ebca57cfef5f0e751c4171e46bff011b52278d/index.bs`:

| Requirement | Recorded line | Anchor line in pinned source |
| --- | ---: | ---: |
| `whatwg.algorithm_blocks.js-to-float` | 7029 | 7676 |
| `whatwg.algorithm_blocks.js-to-unrestricted-float` | 7060 | 7709 |
| `whatwg.algorithm_blocks.unrestricted-float-to-js` | 7084 | 7736 |

The line fragments therefore point at stale/non-algorithm lines even though
the named anchors identify the intended blocks.  Evidence text that cites
these line numbers should be reconciled before a release-grade anchor audit.

The WHATWG source pin is consistent between `inventory.json` and
`implementation-map.json` (`99ebca57cfef5f0e751c4171e46bff011b52278d`).  The
Gecko pin is also consistent (`e2c6354c87ff8366ceaea959a7726221ca630341`),
but the lightweight checks here exercise Koko's checked-in semantic fixtures,
not the upstream Gecko files at that pin.

## Conversion audit

The ledger records all 140 conversion rows as `PASS`, with 77 marked
`IMPLEMENTED` and 63 `UNAUDITED`.  111 rows have a direct
`src/conversion.zig` or `src/strings.zig` test anchor; 29 rely on generic or
indirect evidence in their declared test fields.

`test_conversion_reference.py` deliberately runs only the runtime-neutral
scalar sources `src/conversion.zig` and `src/strings.zig`.  Its successful
result is useful evidence for those helpers, but it does not prove JavaScript
engine coercion, host object behavior, or all runtime binding contracts.

## Conclusion and follow-up

The implementation and optimized-test batches are green, but the strict
release gate correctly remains closed at `697/724`: no new ledger `PASS` was
asserted for the remaining anchors.  The most actionable follow-up items are:

1. split or contextualize the 14 non-epsilon empty grammar fixtures so each
   selected alternative consumes witness tokens;
2. refresh the three stale WHATWG line fields/evidence while retaining the
   canonical anchors;
3. replace repeated generic evidence with row-specific command/evidence
   provenance, especially for `SCOPE_ANCHOR` and `BOOTSTRAP_PRESERVED` rows;
4. independently audit the 271 `PASS` + `UNAUDITED` rows before treating the
   724-key ledger as release completion.

## P1 continuation checkpoint

After this P0 audit, the standalone P1 batch added `compiler.compileIR`, the
runtime-neutral executable binding ABI, and the `binding_codegen` wrapper
backend. The batch was committed and pushed as `839f750` and checkpointed in
`progress.json` at `a0cfea2`; the stability cache-execution fix was pushed as
`2ae27c4` and documented at `03b0549`.
The follow-up overload batch was pushed as `baf65d8` and checkpointed at
`2c9a11e`.

Observed evidence for the continuation:

- `src/binding.zig`: 4/4 direct ABI tests, including arity-based overload
  selection and ambiguity rejection;
- `src/binding_codegen.zig`: 130/130 tests, including constructor, method,
  attribute and overload wrapper generation plus explicit unsupported-shape
  rejection;
- `conformance/test_binding_codegen.py`: the CLI-generated calculator wrapper
  was formatted, compiled and invoked against a native callback harness;
- integrated `zig test src/root.zig -OReleaseFast`: 393/393;
- `conformance/workflow.py test`: exit 0, release gate `697 PASS / 27
  UNTESTED`;
- `conformance/test_p1_stability.py`: executable checks PASS for toolchain,
  stress, full regression, generated contracts and benchmark; real-engine
  differential remains BLOCKED because Node detection is not a pinned WebIDL
  bridge.

These P1 results do not promote conformance rows. The strict ledger remains
intentionally closed at `697/724` until row-specific normative or engine
evidence is available.
