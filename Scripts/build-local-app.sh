#!/bin/bash
# Build a self-contained, locally signed distribution without publishing it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
work=${PGTOOLS_WORK:-"$HOME/Library/Caches/SequelPG/pg-tools"}
derived=${DERIVED_DATA_PATH:-"$root/build/pg-tools-derived"}
out=${1:-"$root/build/pg-tools-local"}
if [[ -e "$out/SequelPG.app" ]]; then
    echo "Choose a new output directory: $out/SequelPG.app already exists." >&2
    exit 1
fi
Scripts/build-pg-tools.sh
xcodebuild -scheme SequelPG -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" CODE_SIGN_IDENTITY=- build
mkdir -p "$out"
staging=$(mktemp -d "$out/.package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/SequelPG.app"
ditto "$derived/Build/Products/Release/SequelPG.app" "$app"
(cd "$staging" && du -sk SequelPG.app) > "$staging/size-before-kib.txt"
ditto "$work/Contents" "$app/Contents"
codesign --force --sign - --options runtime --entitlements SequelPGApp/Resources/SequelPGApp.entitlements "$app"
codesign --verify --deep --strict "$app"
(cd "$staging" && du -sk SequelPG.app) > "$staging/size-after-kib.txt"
for binary in "$work"/Contents/Helpers/*; do
    file=${binary#"$work/Contents/"}
    (cd "$staging" && otool -L "SequelPG.app/Contents/$file")
done > "$staging/otool.txt"
for binary in "$app"/Contents/Helpers/*; do env -i PATH=/usr/bin:/bin "$binary" --version; done
mv "$staging"/* "$out/"
