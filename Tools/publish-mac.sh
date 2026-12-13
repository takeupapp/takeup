#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Uploads the Mac release in release/ to downloads.takeupapp.com, a Cloudflare R2 bucket. The website
# is separate, in the takeup-site repo.
#
#   Tools/publish-mac.sh --dry-run
#   Tools/publish-mac.sh
#
# Needs, once per Mac: npx wrangler@4 login
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
releases=$project/release
appcast=$releases/appcast.xml
bucket=takeup-downloads
address=https://downloads.takeupapp.com

dry_run=false
case "$*" in
    "") ;;
    --dry-run) dry_run=true ;;
    *) echo "Usage: Tools/publish-mac.sh [--dry-run]" >&2; exit 1 ;;
esac

fail() { echo "$1" >&2; exit 1 }
# The address of every DMG and delta an appcast lists.
downloads() { xmllint --xpath '//enclosure/@url' $1 | sed -E 's/^ *url="(.*)"$/\1/' }

[[ -f $appcast ]] || fail "There's no release/appcast.xml. Run Tools/release-mac.sh first."
urls=(${(f)"$(downloads $appcast)"})
files=()
for url in $urls; do
    file=${url#$address/}
    [[ $url == $address/* && $file != */* ]] || fail "The appcast lists $url, which isn't at $address."
    [[ -f $releases/$file ]] || fail "The appcast lists $file, which isn't in release/."
    files+=$file
done

live=$(mktemp)
trap 'rm -f $live' EXIT
# The query gets past any cached copy.
answer=$(curl -sS -o $live -w '%{http_code}' "$address/appcast.xml?$(date +%s)") || fail "Couldn't reach $address."
case $answer in
    200)
        # A folder without the earlier releases makes an appcast without them, and without deltas.
        for url in ${(f)"$(downloads $live)"}; do
            file=${url:t}
            [[ $file == *.dmg ]] || continue
            [[ -f $releases/$file || -f $releases/old_updates/$file ]] \
                || fail "$file is published but isn't in release/. Publish from the folder the releases were made in."
        done ;;
    404) echo "Nothing is published yet, so this is the first release." ;;
    *) fail "$address/appcast.xml answered $answer, so what's published can't be checked." ;;
esac

upload() {
    echo "$1"
    if $dry_run; then return; fi
    npx wrangler@4 r2 object put $bucket/$1 --remote --file $releases/$1 --content-type $2 --cache-control $3
}

for file in $files; do
    case $file in
        *.dmg) type=application/x-apple-diskimage ;;
        *) type=application/octet-stream ;;
    esac
    upload $file $type "public, max-age=31536000, immutable"
done
# Last, so it never lists a file that isn't there yet.
upload appcast.xml application/xml no-cache

if $dry_run; then
    echo "Nothing was uploaded: this was a dry run."
else
    echo "Published at $address."
fi
