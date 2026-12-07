#!/bin/zsh
# Runs a Debug build of Takeup against a throwaway sandbox (see Shared/Support/Sandbox.swift): its own
# data folder, log and stand-in NAS, and a disk-image card named SANDCARD1, mounted hidden in the
# sandbox's folder so that no other copy of Takeup opens it, holding a copy of the camera folder given. Nothing real is read from or written to apart from that folder.
#
#   Tools/sandbox.sh /Volumes/SOMECARD     # set up a fresh sandbox and launch
#   Tools/sandbox.sh                       # launch the existing sandbox again
#   Tools/sandbox.sh --clean               # eject the card and delete the sandbox
set -euo pipefail
root=/tmp/takeup-sandbox
card=$root/SANDCARD1
app=$(cd "$(dirname "$0")/.." && pwd)/build/Build/Products/Debug/Takeup.app

if [[ ${1:-} == --clean ]]; then
    hdiutil detach $card 2>/dev/null || true
    rm -rf $root
    exit
fi
if [[ -n ${1:-} ]]; then
    hdiutil detach $card 2>/dev/null || true
    rm -rf $root
    mkdir -p $root/NAS/Camera $root/images
    hdiutil create -size 2g -fs ExFAT -volname SANDCARD1 -type UDIF $root/images/sandcard1.dmg >/dev/null
    mkdir -p $card
    hdiutil attach -nobrowse -mountpoint $card $root/images/sandcard1.dmg >/dev/null
    rsync -a --exclude '._*' "$1/DCIM" $card/
fi
open -n "$app" --env TAKEUP_SANDBOX=$root
