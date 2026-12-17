#!/usr/bin/env python3
"""Refuse a framework zip that is not fit to publish.

Usage: Scripts/check-artifact.py <KrillSMB-<version>.xcframework.zip>
       Scripts/check-artifact.py --canaries   runs the check on made-up zips it must block and pass

It checks the zip that is published, not the directory it was made from: every member is read as
bytes (binaries, dSYMs, .abi.json, .swiftinterface, plists, where a symlink points). It fails when
- a member carries code-coverage instrumentation (`__llvm_prf*` or `__llvm_cov*` sections,
  `__profc_` counters): a process that loads such a library writes `default.profraw` when it exits;
- a member contains a path on the builder's machine: a home directory (`/Users/`, `/home/`, this
  machine's own home), a per-user temporary directory (`/var/folders/`, `/private/var/folders/`) or
  a mounted volume (`/Volumes/`); or the builder's account name on its own. Each is looked for as
  UTF-8, with JSON's `\\/` for `/` (how `.abi.json` writes paths) and as UTF-16 in either byte order.
  An account name shorter than 4 characters is too common to look for alone; the check says so;
- a member is macOS metadata (`._*`, `__MACOSX/`, `.DS_Store`), or lies outside KrillSMB.xcframework/;
- one of the five slices is missing, or its framework has no Mach-O binary.
"""
import getpass
import io
import os
import stat
import sys
import tempfile
import zipfile

TOP = "KrillSMB.xcframework"
SLICES = [
    "ios-arm64",
    "ios-arm64_x86_64-simulator",
    "tvos-arm64",
    "tvos-arm64_x86_64-simulator",
    "macos-arm64_x86_64",
]
# On macOS the binary is Versions/A/KrillSMB, which this symlink reaches through Versions/Current.
BINARY = "KrillSMB.framework/KrillSMB"
MACHO = [b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"]
COVERAGE = [b"__llvm_prf", b"__llvm_cov", b"__profc_", b"__llvm_profile_runtime"]
MACHINE_PATHS = ["/Users/", "/home/", "/var/folders/", "/Volumes/"]
SHORTEST_ACCOUNT = 4


def spellings(text: str) -> list[bytes]:
    """The ways a build writes a string into a file: UTF-8, JSON with `\\/`, UTF-16 both ways."""
    forms = {text.encode(), text.replace("/", "\\/").encode(), text.encode("utf-16-le"), text.encode("utf-16-be")}
    return sorted(forms)


def needles(home: str, accounts: list[str]) -> tuple[list[tuple[str, bytes]], list[str]]:
    """What to look for, each with the name it is reported by, and the account names left out."""
    found = [(path, form) for path in MACHINE_PATHS for form in spellings(path)]
    if home not in ("", "/"):
        found += [("this machine's home", form) for form in spellings(home)]
    skipped = []
    for account in sorted(set(accounts)):
        if len(account) < SHORTEST_ACCOUNT:
            skipped.append(account)
        else:
            found += [("the builder's account name", form) for form in spellings(account)]
    return found, skipped


def is_symlink(info: zipfile.ZipInfo) -> bool:
    return stat.S_ISLNK(info.external_attr >> 16)


def resolve(members: dict[str, zipfile.ZipInfo], archive: zipfile.ZipFile, name: str) -> str | None:
    """The file a path names once symlinks inside the zip are followed; None if it leads nowhere."""
    pending = name.split("/")
    done: list[str] = []
    hops = 0
    while pending:
        part = pending.pop(0)
        if part in ("", "."):
            continue
        if part == "..":
            if not done:
                return None
            done.pop()
            continue
        done.append(part)
        info = members.get("/".join(done))
        if info is not None and is_symlink(info):
            hops += 1
            target = archive.read(info).decode("utf-8", "replace")
            if hops > 40 or target.startswith("/"):
                return None
            done.pop()
            pending = target.split("/") + pending
    joined = "/".join(done)
    info = members.get(joined)
    return joined if info is not None and not info.is_dir() else None


def check(source, home: str, accounts: list[str]) -> tuple[list[str], int, list[str]]:
    """Problems found in a zip (a path or a file object), how many members were read, account names left out."""
    looked_for, skipped = needles(home, accounts)
    problems = []
    with zipfile.ZipFile(source) as archive:
        infos = [info for info in archive.infolist() if not info.is_dir()]
        members = {info.filename.rstrip("/"): info for info in archive.infolist()}
        if f"{TOP}/Info.plist" not in members:
            problems.append(f"{TOP}/Info.plist is missing: not an XCFramework zip")
        for info in infos:
            name = info.filename
            parts = name.split("/")
            if "__MACOSX" in parts or parts[-1].startswith("._") or parts[-1] == ".DS_Store":
                problems.append(f"{name}: macOS metadata")
            elif parts[0] != TOP:
                problems.append(f"{name}: outside {TOP}/")
            data = archive.read(info)
            found = [m.decode() for m in COVERAGE if m in data]
            if found:
                problems.append(f"{name}: coverage instrumentation ({', '.join(found)})")
            hits = sorted({label for label, form in looked_for if form in data})
            if hits:
                problems.append(f"{name}: contains {', '.join(hits)}")
        for slice_name in SLICES:
            if f"{TOP}/{slice_name}" not in members and not any(n.startswith(f"{TOP}/{slice_name}/") for n in members):
                problems.append(f"slice {slice_name} is missing")
                continue
            binary = resolve(members, archive, f"{TOP}/{slice_name}/{BINARY}")
            if binary is None or archive.read(members[binary])[:4] not in MACHO:
                problems.append(f"slice {slice_name} has no Mach-O binary at {BINARY}")
    return problems, len(infos), skipped


def main_check(path: str) -> int:
    home = os.path.expanduser("~")
    accounts = [getpass.getuser(), os.path.basename(home.rstrip("/"))]
    problems, checked, skipped = check(path, home, [a for a in accounts if a])
    for account in skipped:
        print(f"note: the account name {account!r} is shorter than {SHORTEST_ACCOUNT} characters; not looked for alone")
    name = os.path.basename(path)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        print(f"FAIL {len(problems)} problems in {checked} files of {name}", file=sys.stderr)
        return 1
    print(f"PASS {checked} files of {name}: five slices with binaries, no coverage instrumentation, "
          "no builder's path or account name, no macOS metadata")
    return 0


# Canaries: made-up zips that look like the published one, built in memory.
CANARY_HOME = "/srv/build-home"
CANARY_ACCOUNTS = ["canary-builder", "ab"]
THIN = b"\xcf\xfa\xed\xfe" + b"\0" * 60
FAT = b"\xca\xfe\xba\xbe" + b"\0" * 60


def canary_members() -> dict[str, bytes | tuple[str]]:
    """A clean framework zip: a tuple is a symlink to that target, as `ditto` stores one."""
    files: dict[str, bytes | tuple[str]] = {f"{TOP}/Info.plist": b"<plist><dict/></plist>\n"}
    for slice_name in SLICES:
        base = f"{TOP}/{slice_name}/KrillSMB.framework"
        binary = THIN if slice_name in ("ios-arm64", "tvos-arm64") else FAT
        if slice_name.startswith("macos"):
            files[f"{base}/Versions/A/KrillSMB"] = binary
            files[f"{base}/Versions/Current"] = ("A",)
            files[f"{base}/KrillSMB"] = ("Versions/Current/KrillSMB",)
            modules = f"{base}/Versions/A/Modules"
        else:
            files[f"{base}/KrillSMB"] = binary
            modules = f"{base}/Modules"
        files[f"{modules}/KrillSMB.swiftmodule/arm64.abi.json"] = b'{"path": "\\/private\\/tmp\\/krill-smb-build\\/x"}\n'
        files[f"{TOP}/{slice_name}/dSYMs/KrillSMB.framework.dSYM/Contents/Resources/DWARF/KrillSMB"] = binary + b"/private/tmp/krill-smb-build\0"
    files[f"{TOP}/NOTICE.md"] = b"KrillSMB contains libsmb2 by Ronnie Sahlberg; see /usr/share and https://github.com/\n"
    return files


def canary_zip(files: dict[str, bytes | tuple[str]]) -> io.BytesIO:
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, content in files.items():
            info = zipfile.ZipInfo(name)
            if isinstance(content, tuple):
                info.external_attr = (stat.S_IFLNK | 0o755) << 16
                archive.writestr(info, content[0])
            else:
                info.external_attr = (stat.S_IFREG | 0o644) << 16
                archive.writestr(info, content)
    out.seek(0)
    return out


def canaries() -> int:
    abi = f"{TOP}/ios-arm64/KrillSMB.framework/Modules/KrillSMB.swiftmodule/arm64.abi.json"
    dwarf = f"{TOP}/tvos-arm64/dSYMs/KrillSMB.framework.dSYM/Contents/Resources/DWARF/KrillSMB"
    plist = f"{TOP}/Info.plist"

    def changed(**edits) -> dict[str, bytes | tuple[str]]:
        files = canary_members()
        for name, content in edits.get("put", {}).items():
            files[name] = content
        for name in edits.get("drop", []):
            del files[name]
        return files

    cases = {
        "block/users": changed(put={dwarf: THIN + b"/Users/someone/src/x.swift\0"}),
        "block/home": changed(put={dwarf: THIN + b"/home/someone/x\0"}),
        "block/json-users": changed(put={abi: b'{"path": "\\/Users\\/someone\\/x.swift"}\n'}),
        "block/var-folders": changed(put={dwarf: THIN + b"/var/folders/xy/abc/T/x.o\0"}),
        "block/private-var-folders": changed(put={abi: b'{"p": "/private/var/folders/xy/abc/C/clang"}'}),
        "block/volumes": changed(put={dwarf: THIN + b"/Volumes/Work/krill-smb/x.c\0"}),
        "block/utf16-le-users": changed(put={plist: "<string>/Users/x</string>".encode("utf-16-le")}),
        "block/utf16-be-users": changed(put={plist: b"bplist00" + "/Users/x".encode("utf-16-be")}),
        "block/own-home": changed(put={abi: CANARY_HOME.replace("/", "\\/").encode()}),
        "block/account-alone": changed(put={dwarf: THIN + b"built by canary-builder\0"}),
        "block/coverage": changed(put={dwarf: THIN + b"__llvm_prf_cnts\0"}),
        "block/apple-double": changed(put={f"{TOP}/ios-arm64/KrillSMB.framework/._KrillSMB": b"\0\5\26\7"}),
        "block/macosx-dir": changed(put={f"__MACOSX/{TOP}/._Info.plist": b"\0\5\26\7"}),
        "block/ds-store": changed(put={f"{TOP}/.DS_Store": b"\0\0\0\1Bud1"}),
        "block/outside": changed(put={"stray.txt": b"x"}),
        "block/no-plist": changed(drop=[plist]),
        "block/slice-missing": changed(drop=[n for n in canary_members() if n.startswith(f"{TOP}/tvos-arm64/")]),
        "block/binary-missing": changed(drop=[f"{TOP}/ios-arm64_x86_64-simulator/KrillSMB.framework/KrillSMB"]),
        "block/macos-binary-missing": changed(drop=[f"{TOP}/macos-arm64_x86_64/KrillSMB.framework/Versions/A/KrillSMB"]),
        "block/not-macho": changed(put={f"{TOP}/tvos-arm64/KrillSMB.framework/KrillSMB": b"#!/bin/sh\n"}),
        "pass/clean": changed(),
        # The fixed build path and a two-letter account name (too short to look for alone) are fine.
        "pass/short-account": changed(put={dwarf: THIN + b"ab /private/tmp/krill-smb-build\0"}),
    }
    failed = 0
    for case, files in cases.items():
        problems, _, _ = check(canary_zip(files), CANARY_HOME, CANARY_ACCOUNTS)
        if case.startswith("block/") and not problems:
            print(f"error: canary {case} was not blocked", file=sys.stderr)
            failed = 1
        elif case.startswith("pass/") and problems:
            print(f"error: canary {case} was blocked: {problems}", file=sys.stderr)
            failed = 1
    # The command line reads a zip from disk the same way.
    with tempfile.TemporaryDirectory(prefix="krill-smb-artifact.") as tmp:
        path = os.path.join(tmp, "KrillSMB-0.0.0.xcframework.zip")
        with open(path, "wb") as file:
            file.write(canary_zip(cases["pass/clean"]).getvalue())
        if check(path, CANARY_HOME, CANARY_ACCOUNTS)[0]:
            print("error: canary pass/clean was blocked when read from disk", file=sys.stderr)
            failed = 1
    if not failed:
        print(f"canaries={len(cases)}")
    return failed


def main() -> int:
    if sys.argv[1:] == ["--canaries"]:
        return canaries()
    if len(sys.argv) != 2 or not sys.argv[1].endswith(".zip"):
        sys.exit(__doc__)
    return main_check(sys.argv[1])


if __name__ == "__main__":
    sys.exit(main())
