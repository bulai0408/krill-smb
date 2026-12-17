#!/bin/bash
# Check that the old product name is gone (with its canaries), the artifact check's canaries and the vendored tree, start Samba, run the tests against it, stop it.
#   Scripts/test.sh              tests the sources
#   Scripts/test.sh --artifact   checks build/KrillSMB-<version>.xcframework.zip and tests build/KrillSMB.xcframework,
#                                what Scripts/build-xcframework.sh made: the same tests, linked against the built
#                                framework instead of the sources
# With kr installed the tests queue through it (`kr lock light`); without it they run directly.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
python3 -I "$root/Scripts/check-old-name.py" --canaries
python3 -I "$root/Scripts/check-old-name.py" "$root"
python3 -I "$root/Scripts/check-artifact.py" --canaries
python3 "$root/Scripts/check-vendor.py"
run=(swift test --package-path "$root")
case "${1:-}" in
"") ;;
--artifact)
    zips=("$root"/build/KrillSMB-*.xcframework.zip)
    if [ "${#zips[@]}" -ne 1 ] || [ ! -f "${zips[0]}" ]; then
        echo "expected one build/KrillSMB-<version>.xcframework.zip; run Scripts/build-xcframework.sh <version>" >&2
        exit 1
    fi
    python3 -I "$root/Scripts/check-artifact.py" "${zips[0]}"
    consumer="$root/build/artifact-test"
    rm -rf "$consumer"
    mkdir -p "$consumer/Tests"
    cp "$root/Tests/artifact/Package.swift" "$consumer/"
    ln -s "$root/Tests/KrillSMBTests" "$consumer/Tests/KrillSMBTests"
    run=(swift test --package-path "$consumer")
    ;;
*)
    echo "usage: $0 [--artifact]" >&2
    exit 2
    ;;
esac
"$root/Scripts/samba.sh" up
trap '"$root/Scripts/samba.sh" down > /dev/null 2>&1' EXIT
if command -v kr > /dev/null; then
    run=(kr lock light --task "KrillSMB tests" -- "${run[@]}")
fi
"${run[@]}"
