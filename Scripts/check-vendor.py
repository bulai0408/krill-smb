#!/usr/bin/env python3
"""Compare the vendored libsmb2 tree with libsmb2.lock.

The digest is the SHA-256 of one line per file, sorted by path:
`<sha256 of the file>  <path relative to the vendored tree>\n`.
`--print` prints the digest of the tree instead of comparing.
"""
import hashlib
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TREE = ROOT / "Sources" / "CLibSMB2" / "libsmb2"
LOCK = ROOT / "libsmb2.lock"


def tree_digest() -> str:
    lines = []
    for path in sorted(p for p in TREE.rglob("*") if p.is_file()):
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        lines.append(f"{digest}  {path.relative_to(TREE).as_posix()}\n")
    if not lines:
        sys.exit(f"no files under {TREE}")
    return hashlib.sha256("".join(lines).encode()).hexdigest()


def lock_value(key: str) -> str:
    for line in LOCK.read_text().splitlines():
        name, _, value = line.partition("=")
        if name.strip() == key:
            return value.strip()
    sys.exit(f"{LOCK.name} has no `{key}`")


def main() -> None:
    actual = tree_digest()
    if sys.argv[1:] == ["--print"]:
        print(actual)
        return
    expected = lock_value("sha256")
    if actual != expected:
        sys.exit(f"vendored libsmb2 does not match {LOCK.name}: tree {actual}, lock {expected}")
    print(f"vendored libsmb2 matches {LOCK.name} ({lock_value('tag')}, {lock_value('commit')[:12]})")


if __name__ == "__main__":
    main()
