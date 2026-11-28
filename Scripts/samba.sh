#!/bin/bash
# Start or stop the Samba container the tests talk to: `Scripts/samba.sh up|down`.
# The port is KRILL_SMB_PORT (default 14451), bound to 127.0.0.1 only.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
compose=(docker compose -f "$root/Tests/samba/compose.yaml")
port="${KRILL_SMB_PORT:-14451}"

case "${1:-}" in
up)
    rm -rf "$root/build/media"
    mkdir -p "$root/build/media"
    python3 "$root/Tests/samba/make-media.py" "$root/build/media"
    "${compose[@]}" up --build --detach --wait
    for _ in $(seq 1 60); do
        if nc -z 127.0.0.1 "$port" 2>/dev/null; then exit 0; fi
        sleep 0.5
    done
    echo "Samba did not open port $port" >&2
    exit 1
    ;;
down)
    "${compose[@]}" down --volumes --rmi local
    rm -rf "$root/build/media"
    ;;
*)
    echo "usage: $0 up|down" >&2
    exit 2
    ;;
esac
