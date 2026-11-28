#!/usr/bin/env python3
"""Refuse an XCFramework that is not fit to publish.

Usage: Scripts/check-artifact.py <KrillSMB.xcframework>

Every file in it is read as bytes (binaries, dSYMs, .abi.json, .swiftinterface, plists). It fails when
- a file carries code-coverage instrumentation (`__llvm_prf*` or `__llvm_cov*` sections, `__profc_`
  counters): a process that loads such a library writes `default.profraw` when it exits;
- a file contains a home directory path (`/Users/`, `/home/`, or this machine's own home): the build
  must not leave the builder's account name in what it publishes;
- one of the five slices is missing.
"""
import os
import pathlib
import sys

SLICES = [
    "ios-arm64",
    "ios-arm64_x86_64-simulator",
    "tvos-arm64",
    "tvos-arm64_x86_64-simulator",
    "macos-arm64_x86_64",
]
COVERAGE = [b"__llvm_prf", b"__llvm_cov", b"__profc_", b"__llvm_profile_runtime"]
HOMES = [b"/Users/", b"/home/"]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    root = pathlib.Path(sys.argv[1])
    if not (root / "Info.plist").is_file():
        sys.exit(f"{root} is not an XCFramework")
    homes = list(HOMES)
    own = os.path.expanduser("~").encode()
    if own not in (b"", b"/"):
        homes.append(own)

    problems = [f"slice {name} is missing" for name in SLICES if not (root / name).is_dir()]
    checked = 0
    for path in sorted(p for p in root.rglob("*") if p.is_file() and not p.is_symlink()):
        data = path.read_bytes()
        checked += 1
        where = path.relative_to(root).as_posix()
        found = [m.decode() for m in COVERAGE if m in data]
        if found:
            problems.append(f"{where}: coverage instrumentation ({', '.join(found)})")
        if any(home in data for home in homes):
            problems.append(f"{where}: contains a home directory path")
    if problems:
        print("\n".join(problems), file=sys.stderr)
        sys.exit(f"FAIL {len(problems)} problems in {checked} files of {root.name}")
    print(f"PASS {checked} files of {root.name}: no coverage instrumentation, no home directory path")


if __name__ == "__main__":
    main()
