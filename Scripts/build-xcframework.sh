#!/bin/bash
# Build KrillSMB.xcframework: libsmb2 and the Swift wrapper as one dynamic framework, with slices for
# iOS, the iOS simulator, tvOS, the tvOS simulator and macOS. Usage: Scripts/build-xcframework.sh <version>
# Output: build/KrillSMB-<version>.xcframework.zip and the SHA-256 an app pins it by.
# With kr installed every xcodebuild call queues through it (`kr lock build`).
set -euo pipefail
version="${1:?usage: $0 <version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
derived="$root/build/derived"
stage="$root/build/stage"
output="$root/build/KrillSMB.xcframework"
archive="$root/build/KrillSMB-$version.xcframework.zip"

python3 "$root/Scripts/check-vendor.py"

xcb() {
    if command -v kr > /dev/null; then
        kr lock build --task "KrillSMB xcframework" -- xcodebuild "$@"
    else
        xcodebuild "$@"
    fi
}

# destination | products directory
slices=(
    "generic/platform=iOS|Release-iphoneos"
    "generic/platform=iOS Simulator|Release-iphonesimulator"
    "generic/platform=tvOS|Release-appletvos"
    "generic/platform=tvOS Simulator|Release-appletvsimulator"
    "generic/platform=macOS|Release"
)

rm -rf "$derived" "$stage" "$output" "$archive"
mkdir -p "$stage"
arguments=()
cd "$root"
for slice in "${slices[@]}"; do
    destination="${slice%%|*}"
    products="$derived/Build/Products/${slice##*|}"
    xcb build -scheme KrillSMB -destination "$destination" -derivedDataPath "$derived" \
        -configuration Release -quiet \
        BUILD_LIBRARY_FOR_DISTRIBUTION=YES DEBUG_INFORMATION_FORMAT=dwarf-with-dsym SKIP_INSTALL=NO

    # xcodebuild leaves the Swift module beside the framework; a framework others link carries it inside.
    framework="$stage/${slice##*|}/KrillSMB.framework"
    mkdir -p "$(dirname "$framework")"
    cp -R "$products/PackageFrameworks/KrillSMB.framework" "$framework"
    if [ -d "$framework/Versions/A" ]; then
        contents="$framework/Versions/A"
        plist="$contents/Resources/Info.plist"
        ln -s Versions/Current/Modules "$framework/Modules"
    else
        contents="$framework"
        plist="$framework/Info.plist"
    fi
    modules="$contents/Modules/KrillSMB.swiftmodule"
    mkdir -p "$modules"
    for interface in "$products"/KrillSMB.swiftmodule/*.swiftinterface; do
        case "$interface" in *.private.swiftinterface | *.package.swiftinterface) continue ;; esac
        base="${interface%.swiftinterface}"
        cp "$interface" "$base.swiftdoc" "$base.abi.json" "$modules/"
    done
    printf 'framework module KrillSMB {\n}\n' > "$contents/Modules/module.modulemap"
    plutil -replace CFBundleIdentifier -string "krillplayer.KrillSMB" "$plist"
    plutil -replace CFBundleShortVersionString -string "$version" "$plist"
    plutil -replace CFBundleVersion -string "$version" "$plist"
    arguments+=(-framework "$framework" -debug-symbols "$products/KrillSMB.framework.dSYM")
done

xcb -create-xcframework "${arguments[@]}" -output "$output"
# The licence travels with the binary (LGPL 2.1, section 6).
cp "$root/Sources/CLibSMB2/libsmb2/LICENCE-LGPL-2.1.txt" "$root/NOTICE.md" "$output/"
(cd "$root/build" && ditto -c -k --keepParent KrillSMB.xcframework "$archive")
rm -rf "$stage" "$derived"
echo "$archive"
echo "sha256 $(shasum -a 256 "$archive" | cut -d' ' -f1)"
