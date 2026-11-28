#!/bin/bash
# Copy libsmb2 at the commit in libsmb2.lock into Sources/CLibSMB2/libsmb2 and record the tree's digest.
# Only what the Apple build needs is copied: the library sources, the public headers, the Apple
# config and the licence. To move to another release, edit `tag` and `commit` in the lock, then run this.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
value() { sed -n "s/^$1 = //p" "$root/libsmb2.lock"; }
repository="$(value repository)"; tag="$(value tag)"; commit="$(value commit)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git clone --quiet --depth 1 --branch "$tag" "$repository" "$work/src"
actual="$(git -C "$work/src" rev-parse HEAD)"
if [ "$actual" != "$commit" ]; then
    echo "tag $tag is at $actual, the lock says $commit" >&2
    exit 1
fi

dest="$root/Sources/CLibSMB2/libsmb2"
rm -rf "$dest"
mkdir -p "$dest/lib" "$dest/include/smb2" "$dest/include/apple"
cp "$work/src"/lib/*.c "$work/src"/lib/*.h "$dest/lib/"
cp "$work/src"/include/*.h "$dest/include/"
cp "$work/src"/include/smb2/*.h "$dest/include/smb2/"
cp "$work/src"/include/apple/config.h "$dest/include/apple/"
cp "$work/src/LICENCE-LGPL-2.1.txt" "$work/src/COPYING" "$dest/"

digest="$(python3 "$root/Scripts/check-vendor.py" --print)"
sed -i '' "s/^sha256 = .*/sha256 = $digest/" "$root/libsmb2.lock"
python3 "$root/Scripts/check-vendor.py"
