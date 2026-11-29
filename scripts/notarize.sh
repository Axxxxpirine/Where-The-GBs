#!/bin/zsh
# Builds the universal release, notarizes it with the Apple account signed in to Xcode
# (no notarytool profile needed) and writes dist/WhereTheGBs.zip.
set -euo pipefail

project_root="${0:A:h:h}"
cd "$project_root"
app_name="Where The GBs.app"
work="$project_root/build/release"

scripts/build-app.sh --release

# Capture outputs first: with pipefail, `| head` would end the script with SIGPIPE.
signature="$(codesign -dvv "dist/$app_name" 2>&1)"
identity_name="$(print -r -- "$signature" | awk -F= '/^Authority=Developer ID Application/ && !found {print $2; found=1}')"
team="$(print -r -- "$signature" | awk -F= '/^TeamIdentifier=/ {print $2}')"
identities="$(security find-identity -v -p codesigning)"
certificate="$(print -r -- "$identities" | awk -v n="$identity_name" 'index($0, n) && !found {print $2; found=1}')"
plist=Support/Info.plist
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"

archive="$work/WhereTheGBs.xcarchive"
rm -rf "$work"
mkdir -p "$archive/Products/Applications"
ditto "dist/$app_name" "$archive/Products/Applications/$app_name"
cat > "$archive/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>ApplicationProperties</key><dict>
    <key>ApplicationPath</key><string>Applications/$app_name</string>
    <key>Architectures</key><array><string>arm64</string><string>x86_64</string></array>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>SigningIdentity</key><string>$identity_name</string>
    <key>Team</key><string>$team</string>
  </dict>
  <key>ArchiveVersion</key><integer>2</integer>
  <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
  <key>Name</key><string>WhereTheGBs</string>
  <key>SchemeName</key><string>WhereTheGBs</string>
</dict></plist>
PLIST
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$certificate</string>
</dict></plist>
PLIST

print "Submitting for notarization..."
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
    -exportPath "$work/export" -allowProvisioningUpdates

print "Waiting for Apple (up to 30 minutes)..."
for attempt in {1..60}; do
    if result="$(xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$work/notarized" 2>&1)"; then
        break
    fi
    if [[ $result == *"No Accounts"* ]]; then
        print -u2 "Xcode has no signed-in Apple account: sign in under Xcode > Settings > Accounts, then run:"
        print -u2 "  xcodebuild -exportNotarizedApp -archivePath \"$archive\" -exportPath \"$work/notarized\""
        exit 1
    fi
    (( attempt == 60 )) && { print -u2 "Not notarized yet: run xcodebuild -exportNotarizedApp again later."; exit 1; }
    sleep 30
done

rm -rf "dist/$app_name"
ditto "$work/notarized/$app_name" "dist/$app_name"
xcrun stapler validate "dist/$app_name"
spctl --assess --type execute --verbose "dist/$app_name"
rm -f dist/WhereTheGBs.zip
ditto -c -k --keepParent "dist/$app_name" dist/WhereTheGBs.zip
print "Ready: $project_root/dist/WhereTheGBs.zip"
