#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the iOS app's Internal configuration into build/ and installs it on a connected iPhone or iPad.
#
#   Tools/install-ios.sh             # the only connected iPhone or iPad
#   Tools/install-ios.sh iphone      # the only connected iPhone (or ipad)
#   Tools/install-ios.sh <UDID>      # one of several (xcrun devicectl list devices)
#
# Signing uses the App Store Connect API key from ~/.appstoreconnect (see release-mac.sh), so Xcode
# can add capabilities to the profile, and register a new device, without an Xcode account signed in.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
app=$project/build/Build/Products/Internal-iphoneos/Takeup.app
source ~/.appstoreconnect/takeup.env

device=${1:-}
case $device in
    iphone) kinds="'iPhone'" ;;
    ipad) kinds="'iPad'" ;;
    *) kinds="'iPhone', 'iPad'" ;;
esac
if [[ -z $device || $device == iphone || $device == ipad ]]; then
    devices=(${(f)"$(xcrun devicectl list devices --hide-default-columns --columns Identifier --filter "hardwareProperties.deviceType IN {$kinds} AND hardwareProperties.reality == 'physical'" --hide-headers 2>/dev/null | grep -v '^No matching')"})
    if (( ${#devices} != 1 )); then
        # With Developer Mode off, a device doesn't report its type, so the filter misses it.
        echo "If yours is listed below, turn on Developer Mode in its Settings > Privacy & Security, or pass its identifier." >&2
        echo "Found ${#devices} connected devices; pass iphone, ipad or one's identifier." >&2
        xcrun devicectl list devices >&2
        exit 1
    fi
    device=${devices[1]%% *}
fi

cd $project
number=$(Tools/build-number.sh)
xcodegen generate
xcodebuild build -project Takeup.xcodeproj -scheme TakeupPad -configuration Internal \
    -destination "platform=iOS,id=$device" -derivedDataPath build CURRENT_PROJECT_VERSION=$number \
    -clonedSourcePackagesDirPath /tmp/takeup-packages -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8 \
    -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID -quiet
expires=$(security cms -D -i $app/embedded.mobileprovision | plutil -extract ExpirationDate raw -)

xcrun devicectl device install app --device $device $app
echo "Installed build $number."
echo "It stops opening when its profile expires, on ${expires%%T*}. Install it again before then."
