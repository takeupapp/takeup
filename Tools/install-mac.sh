#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the Mac app's Internal configuration (Release optimisation with Test Mode; see project.yml)
# into build/ and installs it in /Applications, backing up the one there to ~/Backups first. The
# running app is asked to quit, so it can say if uploads are unfinished, and is opened again after.
#
#   Tools/install-mac.sh
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
app=$project/build/Build/Products/Internal/Takeup.app
installed=/Applications/Takeup.app

cd $project
number=$(Tools/build-number.sh)
xcodegen generate
xcodebuild build -project Takeup.xcodeproj -scheme Takeup -configuration Internal \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath build CURRENT_PROJECT_VERSION=$number \
    -clonedSourcePackagesDirPath /tmp/takeup-packages -allowProvisioningUpdates -quiet
# It shares the NAS through iCloud Keychain, which takes a profile that lasts a year.
expires=$(security cms -D -i $app/Contents/embedded.provisionprofile | plutil -extract ExpirationDate raw -)

# By its path, as test hosts and the iPad app in the simulator have the same name.
is_running() { pgrep -qf "^$installed/Contents/MacOS/Takeup( |\$)" }

# On the same volume as the installed app, so that swapping them is only two renames.
new=/Applications/.takeup-installing
old=/Applications/.takeup-replaced
backup=~/Backups/Takeup-$(date +%Y%m%d-%H%M%S).app
was_running=false

tidy() {
    # `set -e` doesn't apply where this is called with ||, and $old mustn't be deleted if it's still needed.
    if [[ ! -e $installed && -d $old ]]; then mv $old $installed || return 1; fi
    rm -rf $new $old
}
finish() {
    tidy || echo "Couldn't tidy up $new and $old." >&2
    if $was_running && ! is_running; then open $installed; fi
}
trap finish EXIT
trap 'exit 1' HUP INT TERM

tidy
ditto $app $new

if is_running; then
    was_running=true
    osascript -e "quit app \"$installed\""
    for _ in {1..60}; do is_running || break; sleep 1; done
    if is_running; then
        echo "Takeup is still running; quit it and try again." >&2
        exit 1
    fi
fi
if [[ -d $installed ]]; then
    mkdir -p ~/Backups
    if ! ditto $installed $backup; then
        echo "Couldn't back up the installed app, so it was left as it is. $backup isn't whole." >&2
        exit 1
    fi
    mv $installed $old
fi
mv $new $installed
echo "Installed $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $installed/Contents/Info.plist) ($(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' $installed/Contents/Info.plist)) in /Applications"
echo "It stops opening when its profile expires, on ${expires%T*}. Install it again before then."
