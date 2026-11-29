#!/bin/zsh
# Adds new user-facing strings from the sources to Support/Localizable.xcstrings
# (English keys) and marks removed ones as stale. Translate new entries in Xcode
# or by editing the catalog, then rebuild.
set -euo pipefail
project_root="${0:A:h:h}"
cd "$project_root"
work="$(mktemp -d -t wherethegbs-strings)"
trap 'rm -rf "$work"' EXIT
swift build --product WhereTheGBs --scratch-path "$work/build" \
    -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$work/strings" >/dev/null
stringsdata=(${(f)"$(find "$work/build" -name '*.stringsdata')"})
xcrun xcstringstool sync Support/Localizable.xcstrings --stringsdata "${stringsdata[@]}"
untranslated="$(python3 - <<'PY'
import json
strings = json.load(open("Support/Localizable.xcstrings"))["strings"]
print("\n".join(k for k, v in strings.items()
                if v.get("shouldTranslate", True) and "fr" not in v.get("localizations", {})))
PY
)"
if [[ -n $untranslated ]]; then
    print "Strings without a French translation:"
    print -r -- "$untranslated"
else
    print "Every string has a French translation."
fi
