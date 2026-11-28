#!/bin/sh
# Create the fixture account from the environment, then run smbd in the foreground.
set -eu
addgroup -S krill 2>/dev/null || true
adduser -S -D -H -G krill "$SMB_USER" 2>/dev/null || true
printf '%s\n%s\n' "$SMB_PASSWORD" "$SMB_PASSWORD" | smbpasswd -s -a "$SMB_USER" > /dev/null
exec smbd --foreground --no-process-group --debug-stdout
