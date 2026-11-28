#!/usr/bin/env python3
"""Write the files the tests read. `pattern.bin` holds a byte the tests can compute from its offset."""
import pathlib
import sys

PATTERN_SIZE = 3 * 1024 * 1024 + 123


def pattern(size: int) -> bytes:
    return bytes((i ^ (i >> 8) ^ (i >> 16)) & 0xFF for i in range(size))


def main() -> None:
    root = pathlib.Path(sys.argv[1])
    (root / "movies" / "季").mkdir(parents=True, exist_ok=True)
    (root / "empty").mkdir(exist_ok=True)
    (root / "movies" / "pattern.bin").write_bytes(pattern(PATTERN_SIZE))
    (root / "movies" / "notes.txt").write_bytes(b"hello smb\n")
    (root / "movies" / "季" / "第一集.mkv").write_bytes(pattern(4096))


if __name__ == "__main__":
    main()
