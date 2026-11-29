#!/bin/zsh
# Assembles dist/Where The GBs.app.
#   scripts/build-app.sh            native architecture, ad hoc signature, for this Mac
#   scripts/build-app.sh --release  universal binary (arm64 + x86_64), Developer ID signature, ready for notarization
set -euo pipefail

project_root="${0:A:h:h}"
output_root="$project_root/dist"
app_bundle="$output_root/Where The GBs.app"
mode="${1:-local}"

cd "$project_root"
if [[ $mode == --release ]]; then
    build=(swift build -c release --arch arm64 --arch x86_64)
else
    build=(swift build -c release)
fi
"${build[@]}"
binary_directory="$("${build[@]}" --show-bin-path)"

case "$app_bundle" in
    "$project_root/dist/"*) ;;
    *)
        print -u2 "Unexpected output path: $app_bundle"
        exit 1
        ;;
esac

rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$binary_directory/WhereTheGBs" "$app_bundle/Contents/MacOS/WhereTheGBs"
cp "$project_root/Support/Info.plist" "$app_bundle/Contents/Info.plist"
cp "$project_root/Support/AppIcon.icns" "$app_bundle/Contents/Resources/AppIcon.icns"
# English is the source language; French comes from the string catalog.
xcrun xcstringstool compile "$project_root/Support/Localizable.xcstrings" --output-directory "$app_bundle/Contents/Resources"
mkdir -p "$app_bundle/Contents/Resources/en.lproj"
print "/* English is the development language: keys are the English strings. */" > "$app_bundle/Contents/Resources/en.lproj/Localizable.strings"

# Hardened runtime: this app holds full disk access, so it must refuse injected
# libraries (DYLD_INSERT_LIBRARIES) that would otherwise inherit that access.
if [[ $mode == --release ]]; then
    # SIGN_IDENTITY (SHA-1 or name), otherwise the valid Developer ID Application
    # certificate that expires last.
    identity="${SIGN_IDENTITY:-}"
    if [[ -z $identity ]]; then
        identities="$(security find-identity -v -p codesigning)"
        latest=0
        for hash in ${(f)"$(print -r -- "$identities" | awk '/Developer ID Application/ {print $2}')"}; do
            [[ -n $hash ]] || continue
            pem="$(security find-certificate -a -Z -p -c "Developer ID Application" | awk -v h="$hash" '
                /SHA-1 hash:/ { keep = ($3 == h) } keep { print } /END CERTIFICATE/ { keep = 0 }')"
            end="$(print -r -- "$pem" | openssl x509 -noout -enddate | cut -d= -f2)"
            seconds="$(date -j -f '%b %e %T %Y %Z' "$end" +%s)"
            if (( seconds > latest )); then
                latest=$seconds
                identity=$hash
            fi
        done
    fi
    [[ -n $identity ]] || { print -u2 "No Developer ID Application identity found."; exit 1; }
    codesign --force --options runtime --timestamp --sign "$identity" "$app_bundle"
else
    codesign --force --options runtime --sign - --timestamp=none "$app_bundle"
fi
codesign --verify --strict "$app_bundle"

print "$app_bundle"
