#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the iOS app's Release configuration and uploads it to App Store Connect for TestFlight.
# Apple takes a few minutes to process it before it shows in the TestFlight app. Then it keeps the
# build's dSYMs in release/dSYMs, tags the commit v<version>-<build>, pushes that tag and drafts a
# GitHub release, unless the Mac release of the same commit already has.
#
#   Tools/testflight-ios.sh
#
# Ships only the commit GitHub's main is at, once CI has passed for it (Tools/release-common.sh).
# What's new comes from CHANGELOG.md's section for the version, and is printed at the end to paste
# into TestFlight's What to Test.
#
# Needs the App Store Connect API key (see release-mac.sh), with the Admin or App Manager role so it
# can make the distribution certificate and profile, and the Sentry and GitHub CLIs, signed in.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
work=$project/build/testflight
source ~/.appstoreconnect/takeup.env
auth=(-authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
    -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID)

cd $project
source Tools/release-common.sh
check_shippable

xcodegen generate
rm -rf $work
xcodebuild archive -project Takeup.xcodeproj -scheme TakeupPad -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages \
    -archivePath $work/Takeup.xcarchive \
    -allowProvisioningUpdates $auth -quiet

app=$work/Takeup.xcarchive/Products/Applications/Takeup.app
if [[ ! -d $work/Takeup.xcarchive/dSYMs/Takeup.app.dSYM ]]; then
    echo "The archive has no dSYM, so this build's crash reports couldn't be read." >&2
    exit 1
fi
# As in release-mac.sh: Test Mode is compiled out of Release.
if strings -a $app/Takeup | grep -E 'TAKEUP_SANDBOX|Test Mode'; then
    echo "The Release build includes Test Mode." >&2
    exit 1
fi
check_no_home_paths $app $app/Takeup
Tools/upload-dsyms.sh $work/Takeup.xcarchive
xcodebuild -exportArchive -archivePath $work/Takeup.xcarchive -exportOptionsPlist Tools/ExportOptions-TestFlight.plist \
    -exportPath $work/export -allowProvisioningUpdates $auth -quiet

version=$(plutil -extract CFBundleShortVersionString raw $app/Info.plist)
number=$(plutil -extract CFBundleVersion raw $app/Info.plist)
# A crash report can be matched to source only with the dSYMs of the very build it came from.
symbols=release/dSYMs/$version-$number-ios
mkdir -p $symbols
ditto $work/Takeup.xcarchive/dSYMs $symbols
echo "Takeup $version ($number) from $(git rev-parse --short HEAD) is uploaded. It shows in TestFlight once Apple has processed it."
echo "Its dSYMs are in $symbols. Keep them, to read crash reports."

notes=$work/notes.md
release_notes $version > $notes
record_release $version $number $notes

cat <<END

The commit is tagged v$version-$number, and GitHub has the tag and a draft release.
Still to do, in App Store Connect once the build is processed: paste this into its What to Test.

$(<$notes)
END
rm -rf $work
