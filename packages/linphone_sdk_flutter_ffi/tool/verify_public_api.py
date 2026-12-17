#!/usr/bin/env python3
"""Verify generated C function coverage and compare optional native export lists."""

import argparse
import json
import re
from pathlib import Path

PACKAGE = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--generated", type=Path,
        default=PACKAGE / "lib/src/generated/liblinphone_bindings.dart",
    )
    parser.add_argument(
        "--catalog", type=Path, default=PACKAGE / "lib/src/generated/public_api.json",
    )
    parser.add_argument(
        "--exports", action="append", default=[], metavar="PLATFORM=FILE",
        help="one exact exported symbol per line, SDK and companion libraries combined",
    )
    parser.add_argument("--report", type=Path, help="write comparison report JSON")
    args = parser.parse_args()

    catalog = json.loads(args.catalog.read_text())
    public = set(catalog["public_c_functions"])
    exclusions = set(catalog["excluded_functions"])
    companions = set(catalog["bctoolbox_companions"])
    expected = (public - exclusions) | companions
    source = args.generated.read_text()
    # Exactly one lazy native-pointer lookup per generated API, including old
    # lsd_player_* public declarations that have no linphone_ prefix.
    names = re.findall(
        r"_lookup<\s*ffi\.NativeFunction<.*?>\s*>\s*"
        r"\(\s*['\"]([A-Za-z_][A-Za-z0-9_]*)['\"]\s*,?\s*\)",
        source,
        flags=re.S,
    )
    actual = set(names)
    if actual != expected or len(names) != len(actual):
        raise SystemExit(
            f"Expected {len(expected)}, generated {len(actual)}; "
            f"missing {sorted(expected - actual)}; extra {sorted(actual - expected)}; "
            f"duplicate count {len(names) - len(actual)}"
        )
    print(
        f"PASS {len(public)} declared public C functions, {len(exclusions)} documented "
        f"ABI exclusions, {len(companions)} companion functions, {len(actual)} "
        "generated mappings with unique lazy native symbol lookups.",
    )

    results = {}
    for item in args.exports:
        label, separator, file = item.partition("=")
        if not separator or not label:
            parser.error("--exports expects PLATFORM=FILE")
        # Mach-O nm prints a leading underscore for the same symbol queried by dlsym.
        exported = {line.strip().removeprefix("_") for line in Path(file).read_text().splitlines()}
        missing = sorted(expected - exported)
        results[label] = {
            "generated_symbols": len(expected), "found": len(expected) - len(missing),
            "missing": missing,
        }
        print(f"{label}: {len(expected) - len(missing)}/{len(expected)} symbols found.")
        if missing:
            print("  Absent from this artifact:", ", ".join(missing))
    if args.report:
        args.report.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
