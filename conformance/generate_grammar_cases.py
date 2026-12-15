#!/usr/bin/env python3
"""Generate one parser fixture for every pinned WHATWG grammar alternative.

The generator consumes the pinned ``index.bs`` source and expands the grammar
independently of koko-idl.  It deliberately exercises one selected alternative
at a time while using the shortest derivation for surrounding non-terminals.
"""

import argparse
import html
import json
import re
from pathlib import Path


COMMIT = "99ebca57cfef5f0e751c4171e46bff011b52278d"
TOKEN = re.compile(r'"[^"]*"|[A-Za-z][A-Za-z0-9_]*|\u03b5')
EPSILON = "ε"
LEXICAL = {
    "integer": "1",
    "decimal": "1.5",
    "identifier": "X",
    "string": '"x"',
    "other": "/",
}


def load_rules(source: str) -> dict[str, list[str]]:
    rules: dict[str, list[str]] = {}
    pattern = re.compile(r'<pre class="grammar" id="prod-([^"]+)">(.*?)</pre>', re.S)
    for name, body in pattern.findall(source):
        lines = [re.sub(r"<[^>]+>", "", line).strip() for line in body.splitlines()]
        rules[name] = [line for line in lines[2:] if line]
    return rules


def generate_cases(source: str) -> list[dict[str, object]]:
    rules = load_rules(source)
    names = set(rules)
    edges = {name: set() for name in rules}
    for name, alternatives in rules.items():
        for alternative in alternatives:
            edges[name].update(symbol for symbol in TOKEN.findall(alternative) if symbol in names)

    def reaches(start: str, target: str) -> bool:
        seen: set[str] = set()
        pending = [start]
        while pending:
            current = pending.pop()
            if current == target:
                return True
            if current in seen:
                continue
            seen.add(current)
            pending.extend(edges[current])
        return False

    cost = {name: 10**9 for name in names}
    for _ in range(1000):
        changed = False
        for name, alternatives in rules.items():
            for alternative in alternatives:
                symbols = [symbol for symbol in TOKEN.findall(alternative) if symbol != EPSILON]
                if any(symbol in names and cost[symbol] >= 10**9 for symbol in symbols):
                    continue
                value = sum(cost[symbol] if symbol in names else 1 for symbol in symbols)
                if value < cost[name]:
                    cost[name] = value
                    changed = True
        if not changed:
            break

    def terminal(symbol: str) -> str:
        if symbol.startswith('"'):
            return html.unescape(symbol[1:-1])
        return LEXICAL[symbol]

    def make_case(target: str, selected: int) -> str:
        selected_once = False

        def choose(name: str, force_path: bool, active: tuple[str, ...]) -> int:
            candidates: list[tuple[int, int]] = []
            for index, alternative in enumerate(rules[name]):
                symbols = [symbol for symbol in TOKEN.findall(alternative) if symbol != EPSILON]
                children = [symbol for symbol in symbols if symbol in names]
                if any(child in active for child in children):
                    continue
                has_path = force_path and any(reaches(child, target) for child in children)
                if not force_path or has_path:
                    value = sum(cost[symbol] if symbol in names else 1 for symbol in symbols)
                    candidates.append((value, index))
            if not candidates:
                candidates = [
                    (sum(cost[symbol] if symbol in names else 1 for symbol in TOKEN.findall(alternative) if symbol != EPSILON), index)
                    for index, alternative in enumerate(rules[name])
                ]
            return min(candidates)[1]

        def expand(symbol: str, force_path: bool = False, active: tuple[str, ...] = ()) -> str:
            nonlocal selected_once
            if symbol not in names:
                return terminal(symbol)
            if symbol == target and not selected_once:
                index = selected
                selected_once = True
            else:
                index = choose(symbol, force_path and not selected_once, active)
            output = []
            for child in TOKEN.findall(rules[symbol][index]):
                if child == EPSILON:
                    continue
                if child in names:
                    output.append(expand(child, not selected_once and reaches(child, target), active + (symbol,)))
                else:
                    output.append(terminal(child))
            return " ".join(output)

        return expand("Definitions", True)

    cases = []
    for production, alternatives in rules.items():
        for index, alternative in enumerate(alternatives):
            cases.append(
                {
                    "id": f"{production}:{index}",
                    "production": production,
                    "alternative": index,
                    "rhs": alternative,
                    "source": make_case(production, index),
                }
            )
    return cases


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path, help="pinned WHATWG WebIDL index.bs")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    cases = generate_cases(args.source.read_text(encoding="utf-8"))
    output = {
        "reference": {
            "repository": "https://github.com/whatwg/webidl",
            "commit": COMMIT,
            "path": "index.bs",
        },
        "generator": "conformance/generate_grammar_cases.py",
        "counts": {"productions": len({case["production"] for case in cases}), "alternatives": len(cases)},
        "cases": cases,
    }
    args.output.write_text(json.dumps(output, indent=2) + "\n", encoding="utf-8")
    print(f"generated {output['counts']['alternatives']} alternatives from {output['counts']['productions']} productions")


if __name__ == "__main__":
    main()
