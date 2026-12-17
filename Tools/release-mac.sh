#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds a Developer ID DMG of the Mac app from the Release configuration, has Apple notarize it,
# staples the ticket to it and adds it to the Sparkle appcast in release/. What's left to do by
# hand (publishing, tagging) is printed at the end.
#
# Needs, once per Mac:
#   - a Developer ID Application certificate in the login keychain
#   - an App Store Connect API key for notarization: AuthKey_<key ID>.p8 in
#     ~/.appstoreconnect/private_keys, and ~/.appstoreconnect/takeup.env setting ASC_KEY_ID and
#     ASC_ISSUER_ID. A key file, not a keychain profile, because a profile saved from Terminal isn't
#     always readable by scripts started elsewhere.
#   - Sparkle's private key in the login keychain (generate_keys), and its public key set as
#     SPARKLE_PUBLIC_ED_KEY in project.yml
#   - uv, which fetches dmgbuild: brew install uv
#   - the Sentry CLI, signed in (see Tools/upload-dsyms.sh)
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
build=$project/build/release
# Kept between releases: generate_appcast lists every archive here and makes deltas from them.
releases=$project/release
app=$build/export/Takeup.app
# release/ is replaced whole once everything has worked. Outside $build, which each run deletes.
next=$project/build/release-next
previous=$project/build/release-previous

restore() { if [[ ! -e $releases && -d $previous ]]; then mv $previous $releases; fi }
trap restore EXIT
trap 'exit 1' HUP INT TERM

cd $project
restore
source ~/.appstoreconnect/takeup.env
notary=(--key ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8 --key-id $ASC_KEY_ID --issuer $ASC_ISSUER_ID)
changes=$(git status --porcelain)
if [[ -n $changes ]]; then
    echo "Commit everything first, as crash reports are read against the tagged commit:" >&2
    echo "$changes" >&2
    exit 1
fi
# Build numbers are counts of commits, which only main keeps from being given twice.
if ! git merge-base --is-ancestor HEAD main; then
    echo "Only what's on main can be shipped, as other branches' build numbers can repeat main's." >&2
    exit 1
fi
xcodegen generate
rm -rf $build
xcodebuild archive -project Takeup.xcodeproj -scheme Takeup -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath $build/dd -archivePath $build/Takeup.xcarchive -allowProvisioningUpdates -quiet
xcodebuild -exportArchive -archivePath $build/Takeup.xcarchive -exportOptionsPlist Tools/ExportOptions.plist \
    -exportPath $build/export -allowProvisioningUpdates -quiet

info() { /usr/libexec/PlistBuddy -c "Print $1" $app/Contents/Info.plist }
if [[ ! -d $build/Takeup.xcarchive/dSYMs/Takeup.app.dSYM ]]; then
    echo "The archive has no dSYM, so this build's crash reports couldn't be read." >&2
    exit 1
fi
Tools/upload-dsyms.sh $build/Takeup.xcarchive
version=$(info CFBundleShortVersionString)
build_number=$(info CFBundleVersion)
if [[ -z $(info SUPublicEDKey) ]]; then
    echo "SPARKLE_PUBLIC_ED_KEY isn't set in project.yml, so this build couldn't update itself." >&2
    exit 1
fi
# Test Mode and the sandbox are compiled out of Release (Shared/Support/Sandbox.swift). SANDCARD
# itself can't be looked for: Swift keeps strings of up to 15 bytes inside the code, where
# `strings` doesn't see them. These longer ones go with it.
if strings -a $app/Contents/MacOS/Takeup | grep -E 'TAKEUP_SANDBOX|Test Mode'; then
    echo "The Release build includes Test Mode." >&2
    exit 1
fi
# Without both, the app can't share the NAS with the user's other devices, or doesn't open at all.
if [[ ! -f $app/Contents/embedded.provisionprofile ]] || ! codesign -d --entitlements - --xml $app 2>/dev/null | grep -q keychain-access-groups; then
    echo "The app isn't signed for iCloud Keychain: it needs a Developer ID profile with Keychain Sharing." >&2
    exit 1
fi
# Downloads are cached as never changing, and Sparkle tells updates apart by build number.
name=Takeup-$version.dmg
if [[ -f $releases/$name ]]; then
    echo "$version is already in release/; raise MARKETING_VERSION in project.yml." >&2
    exit 1
fi
if [[ -f $releases/appcast.xml ]] && grep -q "<sparkle:version>$build_number</sparkle:version>" $releases/appcast.xml; then
    echo "Build $build_number is already in release/appcast.xml." >&2
    exit 1
fi
dmg=$build/$name
# The window's layout and background are in Tools/dmg.
uv tool run --from dmgbuild==2.0.0 dmgbuild -s Tools/dmg/settings.py -D app=$app Takeup $dmg
codesign --sign "Developer ID Application" --timestamp $dmg
echo "Waiting for notarization…"
notarized=$(xcrun notarytool submit $dmg --wait $notary --output-format json)
if [[ $(plutil -extract status raw - <<< $notarized) != Accepted ]]; then
    echo "Notarization failed: $notarized" >&2
    echo "Apple's log: xcrun notarytool log $(plutil -extract id raw - <<< $notarized) ${notary[*]}" >&2
    exit 1
fi
xcrun stapler staple $dmg
spctl --assess --type open --context context:primary-signature -v $dmg

rm -rf $next $previous
mkdir -p $next
if [[ -d $releases ]]; then ditto $releases $next; fi
mv $dmg $next/$name
# A crash report can be matched to source only with the dSYMs of the very build it came from.
symbols=dSYMs/$version
mkdir -p $next/$symbols
ditto $build/Takeup.xcarchive/dSYMs $next/$symbols

# The download links use the address in the app's SUFeedURL.
$build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast $next

if [[ -d $releases ]]; then mv $releases $previous; fi
mv $next $releases
rm -rf $previous || true

cat <<END

Takeup $version ($build_number) is in $releases/$name, and release/appcast.xml lists it.
Its dSYMs are in $releases/$symbols. Keep them, to read crash reports.
Still to do:
  1. Try the DMG on a Mac that has never run Takeup.
  2. Publish it: Tools/publish-mac.sh
  3. Tag the commit: git tag v$version
  4. Raise MARKETING_VERSION in project.yml for the next release.
END
