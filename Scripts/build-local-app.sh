#!/bin/bash
# Build a self-contained, locally signed distribution without publishing it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
work=${PGTOOLS_WORK:-"$HOME/Library/Caches/SequelPG/pg-tools"}
derived=${DERIVED_DATA_PATH:-"$root/build/pg-tools-derived"}
out=${1:-"$root/build/pg-tools-local"}
if [[ -e "$out/FSPG.app" ]]; then
    echo "Choose a new output directory: $out/FSPG.app already exists." >&2
    exit 1
fi
Scripts/build-pg-tools.sh
xcodebuild -scheme SequelPG -configuration Release ENABLE_CODE_COVERAGE=NO -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" CODE_SIGN_IDENTITY=- build
mkdir -p "$out"
staging=$(mktemp -d "$out/.package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/FSPG.app"
ditto "$derived/Build/Products/Release/SequelPG.app" "$app"
(cd "$staging" && du -sk FSPG.app) > "$staging/size-before-kib.txt"
ditto "$work/Contents" "$app/Contents"
# The ad-hoc host has no Apple Team ID for library validation against Sparkle.
# Keep this exception confined to local packages, never the Developer ID entitlements.
local_entitlements="$staging/local-signing.plist"
cp SequelPGApp/Resources/SequelPGApp.entitlements "$local_entitlements"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$local_entitlements"
codesign --force --sign - --options runtime --entitlements "$local_entitlements" "$app"
rm "$local_entitlements"
codesign --verify --deep --strict "$app"
bash Scripts/check-release-size.sh "$app"
(cd "$staging" && du -sk FSPG.app) > "$staging/size-after-kib.txt"
for binary in "$work"/Contents/Helpers/*; do
    file=${binary#"$work/Contents/"}
    (cd "$staging" && otool -L "FSPG.app/Contents/$file")
done > "$staging/otool.txt"
for binary in "$app"/Contents/Helpers/*; do env -i PATH=/usr/bin:/bin "$binary" --version; done
mv "$staging"/* "$out/"
