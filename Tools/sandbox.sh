#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs a Debug build of Takeup against a throwaway sandbox (see Shared/Support/Sandbox.swift): its own
# data folder, log and stand-in NAS, and a disk-image card named SANDCARD1, mounted hidden in the
# sandbox's folder so that no other copy of Takeup opens it, holding a copy of the camera folder given. Nothing real is read from or written to apart from that folder.
#
#   Tools/sandbox.sh /Volumes/SOMECARD     # build, set up a fresh sandbox and launch
#   Tools/sandbox.sh "Sample Shots"        # the same, without a card: any folder with a DCIM in it
#   Tools/sandbox.sh                       # build, and launch the existing sandbox again
#   Tools/sandbox.sh --clean               # eject the card and delete the sandbox
set -euo pipefail
root=/tmp/takeup-sandbox
card=$root/SANDCARD1
project=$(cd "$(dirname "$0")/.." && pwd)
app=$project/build/Build/Products/Debug/Takeup.app

if [[ ${1:-} == --clean ]]; then
    hdiutil detach $card 2>/dev/null || true
    rm -rf $root
    exit
fi
# Absolute, as the build runs from the project's folder.
camera=${1:+${1:a}}
if [[ -n $camera && ! -d $camera/DCIM ]]; then
    echo "$camera has no DCIM folder." >&2
    exit 1
fi
if [[ -z $camera && ! -d $root ]]; then
    echo "There's no sandbox yet. Give a camera card, or any folder with a DCIM folder in it." >&2
    exit 1
fi

cd $project
xcodegen generate -q
if ! xcodebuild build -project Takeup.xcodeproj -scheme Takeup -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages \
    CURRENT_PROJECT_VERSION=$(Tools/build-number.sh) -quiet; then
    echo "The build failed, so nothing was launched." >&2
    exit 1
fi

if [[ -n $camera ]]; then
    hdiutil detach $card 2>/dev/null || true
    rm -rf $root
    mkdir -p $root/NAS/Camera $root/images
    # Room for the camera folder, and a tenth and 256 MB over for exFAT's own records and what the app writes.
    kilobytes=$(du -sk $camera/DCIM | cut -f1)
    hdiutil create -size $(( kilobytes + kilobytes / 10 + 256 * 1024 ))k -fs ExFAT -volname SANDCARD1 -type UDIF $root/images/sandcard1.dmg >/dev/null
    mkdir -p $card
    hdiutil attach -nobrowse -mountpoint $card $root/images/sandcard1.dmg >/dev/null
    if ! rsync -a --exclude '._*' $camera/DCIM $card/; then
        hdiutil detach $card 2>/dev/null || true
        rm -rf $root
        echo "Couldn't copy $camera/DCIM, so the sandbox was deleted." >&2
        exit 1
    fi
fi
open -n "$app" --env TAKEUP_SANDBOX=$root
