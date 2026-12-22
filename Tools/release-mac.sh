#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds a Developer ID DMG of the Mac app from the Release configuration, has Apple notarize it,
# staples the ticket to it and adds it to the Sparkle appcast in release/. Then it tags the commit
# v<version>-<build>, pushes that tag and drafts a GitHub release with the DMG. What's left to do by
# hand, publishing among it, is printed at the end.
#
#   Tools/release-mac.sh
#   Tools/release-mac.sh --critical   # an update Sparkle doesn't let anyone skip
#
# Ships only the commit GitHub's main is at, once CI has passed for it (Tools/release-common.sh).
# What's new comes from CHANGELOG.md's section for the version, which Sparkle shows before updating.
#
# Needs, once per Mac:
#   - a Developer ID Application certificate in the login keychain
#   - an App Store Connect API key for signing and notarization: AuthKey_<key ID>.p8 in
#     ~/.appstoreconnect/private_keys, and ~/.appstoreconnect/takeup.env setting ASC_KEY_ID and
#     ASC_ISSUER_ID. A key file, not a keychain profile, because a profile saved from Terminal isn't
#     always readable by scripts started elsewhere.
#   - Sparkle's private key in the login keychain (generate_keys), and its public key set as
#     SPARKLE_PUBLIC_ED_KEY in project.yml
#   - uv, which fetches dmgbuild: brew install uv
#   - the Sentry CLI, signed in (see Tools/upload-dsyms.sh)
#   - the GitHub CLI, signed in: gh auth login
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
build=$project/build/release
packages=/tmp/takeup-packages
# Kept between releases: generate_appcast lists every archive here and makes deltas from them.
releases=$project/release
app=$build/export/Takeup.app
# release/ is replaced whole once everything has worked. Outside $build, which each run deletes.
next=$project/build/release-next
previous=$project/build/release-previous

restore() { if [[ ! -e $releases && -d $previous ]]; then mv $previous $releases; fi }
trap restore EXIT
trap 'exit 1' HUP INT TERM

appcast_options=(--embed-release-notes)
case "$*" in
    "") ;;
    # With no version named, the update is critical for every earlier build.
    --critical) appcast_options+=(--critical-update-version "") ;;
    *) echo "Usage: Tools/release-mac.sh [--critical]" >&2; exit 1 ;;
esac

cd $project
restore
source Tools/release-common.sh
source ~/.appstoreconnect/takeup.env
key=~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
auth=(-authenticationKeyPath $key -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID)
notary=(--key $key --key-id $ASC_KEY_ID --issuer $ASC_ISSUER_ID)
team=$(sed -nE 's/^ *DEVELOPMENT_TEAM: *//p' project.yml)
# Chosen by its hash, as "Developer ID Application" alone also names a renewed certificate, or
# another team's.
identities=(${(f)"$(security find-identity -v -p codesigning | grep "\"Developer ID Application: .*($team)\"" || true)"})
if (( ${#identities} != 1 )); then
    echo "The keychain should have one Developer ID Application certificate for team $team, not ${#identities}:" >&2
    print -l $identities >&2
    exit 1
fi
identity=${${=identities[1]}[2]}
check_shippable

xcodegen generate
rm -rf $build
# The packages are cloned outside the home folder, as Sentry's code keeps its source files' paths
# in the app.
xcodebuild archive -project Takeup.xcodeproj -scheme Takeup -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath $build/dd -clonedSourcePackagesDirPath $packages \
    -archivePath $build/Takeup.xcarchive -allowProvisioningUpdates $auth -quiet
xcodebuild -exportArchive -archivePath $build/Takeup.xcarchive -exportOptionsPlist Tools/ExportOptions.plist \
    -exportPath $build/export -allowProvisioningUpdates $auth -quiet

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
check_no_home_paths $app $app/Contents/MacOS/Takeup
# Without both, the app can't share the NAS with the user's other devices, or doesn't open at all.
if [[ ! -f $app/Contents/embedded.provisionprofile ]] || ! codesign -d --entitlements - --xml $app 2>/dev/null | grep -q keychain-access-groups; then
    echo "The app isn't signed for iCloud Keychain: it needs a Developer ID profile with Keychain Sharing." >&2
    exit 1
fi
# Downloads are cached as never changing, and Sparkle tells updates apart by build number.
name=Takeup-$version.dmg
if [[ -f $releases/$name || -f $releases/withdrawn/$name ]]; then
    echo "$version is already in release/, or was withdrawn; raise MARKETING_VERSION in project.yml." >&2
    exit 1
fi
if [[ -f $releases/appcast.xml ]] && grep -q "<sparkle:version>$build_number</sparkle:version>" $releases/appcast.xml; then
    echo "Build $build_number is already in release/appcast.xml." >&2
    exit 1
fi
dmg=$build/$name
# The window's layout and background are in Tools/dmg.
uv tool run --from dmgbuild==2.0.0 dmgbuild -s Tools/dmg/settings.py -D app=$app Takeup $dmg
codesign --sign $identity --timestamp $dmg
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
# generate_appcast takes the file named as the DMG is for its release notes.
notes=${name:r}.md
release_notes $version > $next/$notes
# A crash report can be matched to source only with the dSYMs of the very build it came from.
symbols=dSYMs/$version-$build_number
mkdir -p $next/$symbols
ditto $build/Takeup.xcarchive/dSYMs $next/$symbols

# The download links use the address in the app's SUFeedURL.
$packages/artifacts/sparkle/Sparkle/bin/generate_appcast "${appcast_options[@]}" $next

if [[ -d $releases ]]; then mv $releases $previous; fi
mv $next $releases
rm -rf $previous || true

record_release $version $build_number $releases/$notes $releases/$name

cat <<END

Takeup $version ($build_number) is in $releases/$name, and release/appcast.xml lists it.
Its dSYMs are in $releases/$symbols. Keep them, to read crash reports.
The commit is tagged v$version-$build_number, and GitHub has the tag and a draft release with the DMG.
Still to do:
  1. Try the DMG on a Mac that has never run Takeup.
  2. Publish it: Tools/publish-mac.sh
  3. Publish the draft release on GitHub.
  4. Raise MARKETING_VERSION in project.yml for the next release, and start its section in CHANGELOG.md.
If the build turns out to be bad: Tools/publish-mac.sh --withdraw $version
END
