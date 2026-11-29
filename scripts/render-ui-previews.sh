#!/bin/zsh
# Renders the app's views with synthetic data, without showing any window:
# English in the output directory, French in its fr/ subdirectory.
# Usage: scripts/render-ui-previews.sh [output directory]   (default: docs/screenshots)
set -euo pipefail
project_root="${0:A:h:h}"
cd "$project_root"
output="${1:-$project_root/docs/screenshots}"
mkdir -p "$output/fr"
preview_build="$(mktemp -d -t wherethegbs-ui)"
trap 'rm -rf "$preview_build"' EXIT
sources=(Sources/WhereTheGBs/*.swift)
sources=(${sources:#*WhereTheGBsApp.swift})
swiftc -parse-as-library -swift-version 5 -I Sources/CSQLite "${sources[@]}" scripts/render-ui-previews.swift -o "$preview_build/render-ui"
# The renderer is not a bundle: its localizations sit next to the executable.
xcrun xcstringstool compile Support/Localizable.xcstrings --output-directory "$preview_build"
mkdir -p "$preview_build/en.lproj"
"$preview_build/render-ui" "${output:A}" -AppleLanguages '(en)' -AppleLocale en_US
"$preview_build/render-ui" "${output:A}/fr" -AppleLanguages '(fr)' -AppleLocale fr_CH
