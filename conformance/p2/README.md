# P2 integration inventory

This directory contains the source-derived P2 integration ledger for
`koko-idl` and `koko-core`. The denominator is discovered from the current
tracked checkout and checked-in compatibility artifacts; it is not a fixed
target and must not be changed to improve completion percentages.

Run from the `koko-idl` repository:

```sh
python3 conformance/p2/workflow_p2.py extract
python3 conformance/p2/workflow_p2.py validate
python3 conformance/p2/workflow_p2.py test
python3 conformance/p2/workflow_p2.py status
python3 conformance/p2/workflow_p2.py next
python3 conformance/p2/workflow_p2.py report
python3 conformance/p2/workflow_p2.py checkpoint \
  --package p2_01_inventory \
  --note "Record the validated batch and remaining blockers"
```

`IMPLEMENTED` means a source surface was discovered, not that its browser
behavior is verified. Real-engine, WPT, WHATWG, Gecko and WebIDL2 evidence
must be recorded separately; unavailable comparison checkouts remain warnings
or blockers.
