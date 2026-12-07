#!/usr/bin/env python3
"""Fail if the product's name from before it became Krill appears anywhere in the repository.

Usage: Scripts/check-old-name.py [<dir>]    checks <dir> (default: the repository root)
       Scripts/check-old-name.py --canaries runs the check on cases it must block and cases it must pass

In a git checkout it checks the files `git ls-files -co --exclude-standard` lists (tracked, and new
ones that are not ignored); elsewhere every file under <dir>. Case-insensitive, with one space,
underscore or hyphen allowed between the two words, it looks at:
  - each path (every directory name and the file name), and where a symlink points;
  - the raw bytes of each file, text or binary;
  - the name and unpacked contents of every member of a zip (compressed bytes hide the name);
  - the bytes decoded from runs of 16 or more base64 characters, and the members of a zip among them.
Prints `checked=<file count>` and exits 0 when clean; otherwise prints each hit and exits 1.

The canaries are written into a temporary directory at run time, so the name never sits in the tree.
"""
import base64
import binascii
import io
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

# Spelt in pieces so this file does not carry the name it blocks.
OLD = "krill" + "pl" + "ayer"
OLD_NAME = re.compile(rb"krill[ _-]?" + b"pl" + rb"ayer", re.I)
# JSON writes / as \/ inside base64; long base64 in source is often split into string literals that
# only quotes, commas, plus signs and whitespace separate: join them so a name across a break is found.
BASE64_PIECE = rb"(?:[A-Za-z0-9+/]|\\/){16,}={0,2}"
BASE64_RUN = re.compile(rb"%s(?:[\"',+\s]{1,40}%s)*" % (BASE64_PIECE, BASE64_PIECE))
SEPARATORS = re.compile(rb"[\"',+\s]")


def listed(root: Path) -> list[str]:
    if (root / ".git").exists():
        out = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "-co", "--exclude-standard"],
            check=True, capture_output=True,
        ).stdout
        return [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]
    return sorted(
        str(Path(dirpath, name).relative_to(root))
        for dirpath, _, names in os.walk(root)
        for name in names
    )


def zip_hits(source) -> list[str]:
    hits = []
    try:
        with zipfile.ZipFile(source) as archive:
            for info in archive.infolist():
                if OLD_NAME.search(info.filename.encode("utf-8", "surrogateescape")):
                    hits.append(f"zip member name {info.filename}")
                elif not info.is_dir() and OLD_NAME.search(archive.read(info)):
                    hits.append(f"zip member {info.filename}")
    except zipfile.BadZipFile:
        pass
    return hits


def base64_hits(data: bytes) -> list[str]:
    hits = []
    for match in BASE64_RUN.finditer(data):
        run = SEPARATORS.sub(b"", match.group(0)).replace(b"\\/", b"/")
        if len(run) < 16:
            continue
        try:
            decoded = base64.b64decode(run + b"=" * (-len(run) % 4), validate=True)
        except (binascii.Error, ValueError):
            continue
        if OLD_NAME.search(decoded):
            hits.append(f"base64 at byte {match.start()}")
        elif decoded[:4] == b"PK\x03\x04":
            hits.extend(f"base64 at byte {match.start()}, {hit}" for hit in zip_hits(io.BytesIO(decoded)))
    return hits


def check(root: Path) -> tuple[list[str], int]:
    errors = []
    files = listed(root)
    for rel in files:
        if OLD_NAME.search(rel.encode("utf-8", "surrogateescape")):
            errors.append(f"{rel}: the path")
        path = root / rel
        if path.is_symlink():
            if OLD_NAME.search(os.readlink(path).encode("utf-8", "surrogateescape")):
                errors.append(f"{rel}: the symlink's target")
            continue
        if not path.is_file():
            continue
        data = path.read_bytes()
        if OLD_NAME.search(data):
            errors.append(f"{rel}: the content")
        if data[:4] == b"PK\x03\x04":
            errors.extend(f"{rel}: {hit}" for hit in zip_hits(path))
        errors.extend(f"{rel}: {hit}" for hit in base64_hits(data))
    return errors, len(files)


def canaries() -> int:
    """Each case is a directory of its own; every `block` case must fail the check, every `pass` case pass it."""
    camel, upper = "Krill" + "Player", OLD.upper()
    zipped = io.BytesIO()
    with zipfile.ZipFile(zipped, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("plugin.js", f"{upper}.http.request();" * 50)
    cases = {
        "block/content": {"agent.txt": f"User-Agent: {camel}/1.0\n"},
        "block/spaced": {"page.html": f"Krill {OLD[5:].capitalize()} page\n"},
        "block/hyphen": {"README.md": f"github.com/owner/krill-{OLD[5:]}-smb\n"},
        "block/path": {f"{OLD}-cases/case.json": "{}\n"},
        "block/bundle-id": {"build.sh": f'plutil -replace CFBundleIdentifier -string "{OLD}.KrillSMB"\n'},
        "block/zip": {"plugin.zip": zipped.getvalue()},
        "block/base64": {"blob.json": '{"data": "%s"}\n' % base64.b64encode(f"name={camel}".encode()).decode()},
        "pass/new-name": {
            "agent.txt": "User-Agent: Krill/1.0\nkrill.KrillSMB github.com/owner/krill-smb /private/tmp/krill-smb-build\n",
        },
    }
    failed = 0
    with tempfile.TemporaryDirectory(prefix="krill-smb-old-name.") as tmp:
        for case, files in cases.items():
            root = Path(tmp, case)
            for rel, content in files.items():
                path = root / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                if isinstance(content, str):
                    content = content.encode()
                path.write_bytes(content)
            errors, _ = check(root)
            if case.startswith("block/") and not errors:
                print(f"error: canary {case} was not blocked", file=sys.stderr)
                failed = 1
            elif case.startswith("pass/") and errors:
                print(f"error: canary {case} was blocked: {errors}", file=sys.stderr)
                failed = 1
    if not failed:
        print(f"canaries={len(cases)}")
    return failed


def main() -> int:
    if sys.argv[1:] == ["--canaries"]:
        return canaries()
    root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent).resolve()
    errors, count = check(root)
    for error in errors:
        print(f"error: the old product name is in {error}", file=sys.stderr)
    if errors:
        print("hint: the product is now Krill; regenerate binaries with the repository's scripts, do not patch bytes",
              file=sys.stderr)
        return 1
    print(f"checked={count}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
