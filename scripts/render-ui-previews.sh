#!/bin/zsh
set -euo pipefail
project_root="${0:A:h:h}"
cd "$project_root"
preview_build="$(mktemp -d -t wherethegbs-ui)"
trap 'rm -rf "$preview_build"' EXIT
sources=(Sources/WhereTheGBs/*.swift)
sources=(${sources:#*WhereTheGBsApp.swift})
swiftc -parse-as-library -swift-version 5 -I Sources/CSQLite "${sources[@]}" scripts/render-ui-previews.swift -o "$preview_build/render-ui"
"$preview_build/render-ui" "$project_root/.impeccable/review" -AppleLanguages '(fr)' -AppleLocale fr_CH
