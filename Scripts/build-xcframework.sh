#!/bin/bash
# Build KrillSMB.xcframework: libsmb2 and the Swift wrapper as one dynamic framework, with slices for
# iOS, the iOS simulator, tvOS, the tvOS simulator and macOS. Usage: Scripts/build-xcframework.sh <version>
# Output: build/KrillSMB.xcframework, build/KrillSMB-<version>.xcframework.zip and the SHA-256 an app pins it by.
#
# The build runs on a copy of the committed tree (HEAD) at a fixed path outside any home directory,
# so nothing it embeds (debug info, .abi.json, the package name) depends on where the checkout is or
# who built it. Code coverage is off: the scheme Xcode makes for a package turns it on for `build`,
# and an instrumented library writes default.profraw from every process that loads it.
# Scripts/check-artifact.py refuses the zip if either slipped through, or if it carries macOS metadata files.
# With kr installed every xcodebuild call queues through it (`kr lock build`). One build at a time per machine.
set -euo pipefail
version="${1:?usage: $0 <version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="/private/tmp/krill-smb-build"
source="$work/krill-smb"
derived="$work/derived"
stage="$work/stage"
output="$work/KrillSMB.xcframework"
archive="$work/KrillSMB-$version.xcframework.zip"

if [ -n "$(git -C "$root" status --porcelain)" ]; then
    echo "the working tree has changes; commit them first: the build is made from HEAD" >&2
    exit 1
fi

rm -rf "$work"
trap 'rm -rf "$work"' EXIT
mkdir -p "$source" "$stage"
git -C "$root" archive HEAD | tar -x -C "$source"
python3 "$source/Scripts/check-vendor.py"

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

arguments=()
cd "$source"
for slice in "${slices[@]}"; do
    destination="${slice%%|*}"
    products="$derived/Build/Products/${slice##*|}"
    xcb build -scheme KrillSMB -destination "$destination" -derivedDataPath "$derived" \
        -configuration Release -quiet \
        CLANG_ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO \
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
    plutil -replace CFBundleIdentifier -string "krill.KrillSMB" "$plist"
    plutil -replace CFBundleShortVersionString -string "$version" "$plist"
    plutil -replace CFBundleVersion -string "$version" "$plist"
    arguments+=(-framework "$framework" -debug-symbols "$products/KrillSMB.framework.dSYM")
done

xcb -create-xcframework "${arguments[@]}" -output "$output"
# The licence and the notice travel with the binary. They sit at the XCFramework's root, which is not
# copied into an application: the application shows them itself.
cp "$source/Sources/CLibSMB2/libsmb2/LICENCE-LGPL-2.1.txt" "$source/NOTICE.md" "$output/"
# No resource forks or extended attributes: without these two flags the zip carries a `._*` AppleDouble
# file beside every file. The check reads the zip itself, which is what gets published.
(cd "$work" && ditto -c -k --norsrc --noextattr --keepParent KrillSMB.xcframework "$archive")
python3 "$source/Scripts/check-artifact.py" "$archive"

mkdir -p "$root/build"
rm -rf "$root/build/KrillSMB.xcframework" "$root"/build/KrillSMB-*.xcframework.zip
cp -R "$output" "$root/build/"
cp "$archive" "$root/build/"
echo "$root/build/$(basename "$archive")"
echo "sha256 $(shasum -a 256 "$archive" | cut -d' ' -f1)"
