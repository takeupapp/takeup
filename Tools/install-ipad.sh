#!/bin/zsh
# Builds the iPad app's Internal configuration into build/ and installs it on a connected iPad.
#
#   Tools/install-ipad.sh            # the only connected iPad
#   Tools/install-ipad.sh <UDID>     # one of several (xcrun devicectl list devices)
#
# Signing uses the App Store Connect API key from ~/.appstoreconnect (see release-mac.sh), so Xcode
# can add capabilities to the profile without an Xcode account signed in.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
app=$project/build/Build/Products/Internal-iphoneos/Takeup.app
source ~/.appstoreconnect/takeup.env

device=${1:-}
if [[ -z $device ]]; then
    devices=(${(f)"$(xcrun devicectl list devices --hide-default-columns --columns Identifier --filter "hardwareProperties.deviceType == 'iPad' AND hardwareProperties.reality == 'physical'" --hide-headers 2>/dev/null)"})
    if (( ${#devices} != 1 )); then
        echo "Found ${#devices} connected iPads; pass one's identifier." >&2
        xcrun devicectl list devices >&2
        exit 1
    fi
    device=${devices[1]%% *}
fi

cd $project
xcodegen generate
xcodebuild build -project Takeup.xcodeproj -scheme TakeupPad -configuration Internal \
    -destination 'generic/platform=iOS' -derivedDataPath build \
    -clonedSourcePackagesDirPath /tmp/takeup-packages -allowProvisioningUpdates \
    -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8 \
    -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID -quiet
expires=$(security cms -D -i $app/embedded.mobileprovision | plutil -extract ExpirationDate raw -)

xcrun devicectl device install app --device $device $app
echo "It stops opening when its profile expires, on ${expires%%T*}. Install it again before then."
