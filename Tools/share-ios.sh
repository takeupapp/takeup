#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the iOS app's Internal configuration for every registered iPhone and iPad and puts it on
# this Mac's tailnet address, where Safari on either device installs it from any network. For when
# the device isn't on the Mac's Wi-Fi, where Tools/install-ios.sh can't reach it.
#
#   Tools/share-ios.sh           # prints the install page's address
#   Tools/share-ios.sh --stop    # stops serving it, and removes the page and the build on it
#
# The page is served from the main checkout's build/ota by a LaunchAgent this script installs, as
# the Standalone Tailscale app can serve a port but not a folder. The device needs Tailscale on.
# Both stay up, across restarts too, until --stop.
# Signing uses the App Store Connect API key, as in install-ios.sh.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
main=$(cd "$(git -C $project rev-parse --path-format=absolute --git-common-dir)/.." && pwd)
site=$main/build/ota
work=$project/build/share
port=8787
agent=com.keeganjones.takeup-ota

case "$*" in
    "") ;;
    --stop)
        launchctl bootout gui/$UID/$agent 2>/dev/null || true
        rm -f ~/Library/LaunchAgents/$agent.plist
        # Only this path: `tailscale serve reset` would end whatever else this Mac serves.
        tailscale serve --https=443 --set-path /takeup off >/dev/null 2>&1 || true
        rm -rf $site
        if tailscale serve status 2>/dev/null | grep -q "/takeup "; then
            echo "Tailscale still serves /takeup; see tailscale serve status." >&2
            exit 1
        fi
        echo "Stopped: nothing serves the install page, and its build is deleted."
        exit ;;
    *) echo "Usage: Tools/share-ios.sh [--stop]" >&2; exit 1 ;;
esac

source ~/.appstoreconnect/takeup.env
auth=(-authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
    -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID)

host=$(tailscale status --json | plutil -extract Self.DNSName raw -)
host=${host%.}
base=https://$host/takeup

cd $project
xcodegen generate
rm -rf $work
mkdir -p $work
xcodebuild archive -project Takeup.xcodeproj -scheme TakeupPad -configuration Internal \
    -destination 'generic/platform=iOS' -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages \
    -archivePath $work/Takeup.xcarchive \
    -allowProvisioningUpdates $auth -quiet

plutil -create xml1 $work/ExportOptions.plist
plutil -insert method -string debugging $work/ExportOptions.plist
plutil -insert signingStyle -string automatic $work/ExportOptions.plist
plutil -insert thinning -string '<none>' $work/ExportOptions.plist
plutil -insert manifest -dictionary $work/ExportOptions.plist
plutil -insert manifest.appURL -string $base/Takeup.ipa $work/ExportOptions.plist
plutil -insert manifest.displayImageURL -string $base/icon-57.png $work/ExportOptions.plist
plutil -insert manifest.fullSizeImageURL -string $base/icon-512.png $work/ExportOptions.plist
xcodebuild -exportArchive -archivePath $work/Takeup.xcarchive -exportOptionsPlist $work/ExportOptions.plist \
    -exportPath $work/export -allowProvisioningUpdates $auth -quiet

app=$work/Takeup.xcarchive/Products/Applications/Takeup.app
version=$(plutil -extract CFBundleShortVersionString raw $app/Info.plist)
number=$(plutil -extract CFBundleVersion raw $app/Info.plist)
expires=$(security cms -D -i $app/embedded.mobileprovision | plutil -extract ExpirationDate raw -)
commit=$(git rev-parse --short HEAD)
[[ -z $(git status --porcelain) ]] || commit="$commit with uncommitted changes"

mkdir -p $site
icon=iOS/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
sips -z 57 57 $icon --out $site/icon-57.png >/dev/null
sips -z 512 512 $icon --out $site/icon-512.png >/dev/null
# The manifest last, so a device never reads one that names a package not yet in place.
cp $work/export/Takeup.ipa $site/Takeup.ipa.new
mv $site/Takeup.ipa.new $site/Takeup.ipa
cat > $site/index.html <<END
<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Install Takeup</title>
<style>
  :root { color-scheme: light dark; font: 17px -apple-system, system-ui, sans-serif; }
  body { margin: 0 auto; padding: 48px 16px; max-width: 28rem; text-align: center; }
  img { width: 96px; border-radius: 22px; }
  a.install { display: block; margin: 24px 0; padding: 14px; border-radius: 12px; background: #0a84ff; color: #fff; text-decoration: none; font-weight: 600; }
  p { color: GrayText; font-size: 15px; }
</style>
<img src="icon-512.png" alt="">
<h1>Takeup $version ($number)</h1>
<a class="install" href="itms-services://?action=download-manifest&amp;url=$base/manifest.plist">Install</a>
<p>Built $(date '+%-d %B at %H:%M') from $commit. Internal configuration.</p>
<p>Opens until ${expires%%T*}.</p>
END
cp $work/export/manifest.plist $site/manifest.plist.new
mv $site/manifest.plist.new $site/manifest.plist

plist=~/Library/LaunchAgents/$agent.plist
cat > $plist.new <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$agent</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>$main/Tools/ota-server.py</string>
        <string>$site</string>
        <string>$port</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
END
if ! cmp -s $plist.new $plist || ! launchctl print gui/$UID/$agent >/dev/null 2>&1; then
    mv $plist.new $plist
    launchctl bootout gui/$UID/$agent 2>/dev/null || true
    launchctl bootstrap gui/$UID $plist
else
    rm $plist.new
fi
tailscale serve --bg --set-path /takeup http://127.0.0.1:$port >/dev/null

for attempt in {1..10}; do
    curl -fsS -o /dev/null $base/manifest.plist 2>/dev/null && break
    (( attempt < 10 )) || { echo "$base doesn't answer; see tailscale serve status." >&2; exit 1; }
    sleep 1
done
rm -rf $work
echo "Takeup $version ($number) is ready to install: $base/"
echo "Open it in Safari on the iPhone or iPad, with Tailscale on."
