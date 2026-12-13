#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Fills a spare SD card with a copy of a camera card's photos and videos, for the iPad's Test Mode
# (Settings → Test Mode), which only opens cards named SANDCARD…. Run it again to refill the card
# after an import erases it. Name the card in Disk Utility first; this doesn't format anything.
#
#   Tools/make-sandcard.sh /Volumes/TESTCARD2 /Volumes/SANDCARD1
set -euo pipefail
source=${1:?usage: make-sandcard.sh <camera card> <SANDCARD volume>}
card=${2:?usage: make-sandcard.sh <camera card> <SANDCARD volume>}

if [[ $(basename "$card") != SANDCARD* ]]; then
    echo "$card isn't named SANDCARD…; rename it in Disk Utility first." >&2
    exit 1
fi
if [[ ! -d $source/DCIM ]]; then
    echo "$source has no DCIM folder." >&2
    exit 1
fi
if ! diskutil info "$card" | grep -q "Removable Media: *Removable"; then
    echo "$card isn't removable media." >&2
    exit 1
fi

rsync -a --delete --exclude '._*' "$source/DCIM" "$card/"
# Sony keeps video, and a thumbnail and XML file for each clip, under PRIVATE/M4ROOT.
for folder in CLIP THMBNL; do
    if [[ -d $source/PRIVATE/M4ROOT/$folder ]]; then
        mkdir -p "$card/PRIVATE/M4ROOT"
        rsync -a --delete --exclude '._*' "$source/PRIVATE/M4ROOT/$folder" "$card/PRIVATE/M4ROOT/"
    fi
done
find "$card/DCIM" "$card/PRIVATE" -name '._*' -delete 2>/dev/null || true
echo "$(find "$card/DCIM" "$card/PRIVATE/M4ROOT/CLIP" -type f 2>/dev/null | wc -l | tr -d ' ') files on $(basename "$card")"
diskutil eject "$card"
