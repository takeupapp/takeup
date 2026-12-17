#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the iOS app's Release configuration and uploads it to App Store Connect for TestFlight.
# Apple takes a few minutes to process it before it shows in the TestFlight app.
#
#   Tools/testflight-ios.sh
#
# Needs the App Store Connect API key (see release-mac.sh), with the Admin or App Manager role so it
# can make the distribution certificate and profile, and the Sentry CLI, signed in.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
work=$project/build/testflight
source ~/.appstoreconnect/takeup.env
auth=(-authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
    -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID)

cd $project
changes=$(git status --porcelain)
if [[ -n $changes ]]; then
    echo "Commit everything first, as crash reports are read against the commit:" >&2
    echo "$changes" >&2
    exit 1
fi
# Build numbers are counts of commits, which only main keeps from being given twice.
if ! git merge-base --is-ancestor HEAD main; then
    echo "Only what's on main can be shipped, as other branches' build numbers can repeat main's." >&2
    exit 1
fi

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
Tools/upload-dsyms.sh $work/Takeup.xcarchive
xcodebuild -exportArchive -archivePath $work/Takeup.xcarchive -exportOptionsPlist Tools/ExportOptions-TestFlight.plist \
    -exportPath $work/export -allowProvisioningUpdates $auth -quiet

version=$(plutil -extract CFBundleShortVersionString raw $app/Info.plist)
number=$(plutil -extract CFBundleVersion raw $app/Info.plist)
rm -rf $work
echo "Takeup $version ($number) from $(git rev-parse --short HEAD) is uploaded. It shows in TestFlight once Apple has processed it."
