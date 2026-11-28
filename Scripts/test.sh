#!/bin/bash
# Check the vendored tree, start Samba, run the tests against it, stop it.
# With kr installed the tests queue through it (`kr lock light`); without it they run directly.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
python3 "$root/Scripts/check-vendor.py"
"$root/Scripts/samba.sh" up
trap '"$root/Scripts/samba.sh" down > /dev/null 2>&1' EXIT
run=(swift test --package-path "$root")
if command -v kr > /dev/null; then
    run=(kr lock light --task "KrillSMB tests" -- "${run[@]}")
fi
"${run[@]}"
