#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
output_root="$project_root/dist"
app_bundle="$output_root/Where The GBs.app"

cd "$project_root"
swift build -c release
binary_directory="$(swift build -c release --show-bin-path)"

case "$app_bundle" in
    "$project_root/dist/"*) ;;
    *)
        print -u2 "Chemin de sortie inattendu : $app_bundle"
        exit 1
        ;;
esac

rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$binary_directory/WhereTheGBs" "$app_bundle/Contents/MacOS/WhereTheGBs"
cp "$project_root/Support/Info.plist" "$app_bundle/Contents/Info.plist"
cp "$project_root/Support/AppIcon.icns" "$app_bundle/Contents/Resources/AppIcon.icns"
# Hardened runtime: this app holds full disk access, so it must refuse injected
# libraries (DYLD_INSERT_LIBRARIES) that would otherwise inherit that access.
codesign --force --options runtime --sign - --timestamp=none "$app_bundle"

print "$app_bundle"
