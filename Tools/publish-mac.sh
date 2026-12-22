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
# Takes a bad build back, so no one else is offered it or can download it:
#
#   Tools/publish-mac.sh --withdraw 0.1.1 --dry-run
#   Tools/publish-mac.sh --withdraw 0.1.1
#
# That takes the version out of the appcast and publishes the appcast, deletes its DMG and the deltas
# to it from the bucket, and moves them to release/withdrawn, where the next release won't list them
# again. Its dSYMs stay. Copies of the DMG in Cloudflare's cache are purged by hand, as the script
# says at the end. A Mac that already has the build keeps it, and Sparkle never goes back to an
# older one: the cure there is a new release, with Tools/release-mac.sh --critical.
#
# Needs, once per Mac: npx wrangler@4 login
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
releases=$project/release
appcast=$releases/appcast.xml
bucket=takeup-downloads
address=https://downloads.takeupapp.com

usage() { echo "Usage: Tools/publish-mac.sh [--withdraw <version>] [--dry-run]" >&2; exit 1 }
dry_run=false
withdraw=
while (( $# )); do
    case $1 in
        --dry-run) dry_run=true ;;
        --withdraw) (( $# > 1 )) || usage; withdraw=$2; shift ;;
        *) usage ;;
    esac
    shift
done

fail() { echo "$1" >&2; exit 1 }
# The address of every DMG and delta an appcast lists, or those of the items an XPath picks.
downloads() { xmllint --xpath "${2:-}//enclosure/@url" $1 | sed -E 's/^ *url="(.*)"$/\1/' }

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
edited=$(mktemp)
trap 'rm -f $live $edited' EXIT
published=true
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
    404)
        published=false
        echo "Nothing is published yet." ;;
    *) fail "$address/appcast.xml answered $answer, so what's published can't be checked." ;;
esac

upload() {
    echo "upload $1"
    if $dry_run; then return; fi
    npx wrangler@4 r2 object put $bucket/$1 --remote --file $2 --content-type $3 --cache-control $4
}
remove() {
    echo "delete $1"
    if $dry_run; then return; fi
    npx wrangler@4 r2 object delete $bucket/$1 --remote
}

if [[ -n $withdraw ]]; then
    item="//item[*[local-name()='shortVersionString']='$withdraw']"
    gone=(${(f)"$(downloads $appcast $item 2>/dev/null || true)"})
    (( ${#gone} )) || fail "release/appcast.xml doesn't list $withdraw."
    gone=(${gone:t})

    # Sparkle has no tool that takes an item out, so its lines are cut from the file as it stands.
    python3 - $appcast $withdraw > $edited <<'END'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
version = f"<sparkle:shortVersionString>{sys.argv[2]}</sparkle:shortVersionString>"
sys.stdout.write(re.sub(r"[ \t]*<item>.*?</item>\n?", lambda item: "" if version in item[0] else item[0], text, flags=re.S))
END
    xmllint --noout $edited
    [[ -z $(xmllint --xpath $item $edited 2>/dev/null || true) ]] || fail "$withdraw couldn't be taken out of the appcast."

    if $published; then
        # First, so no one is offered a file that's about to go.
        upload appcast.xml $edited application/xml no-cache
        for file in $gone; do remove $file; done
    fi
    for file in $gone; do
        echo "move release/$file to release/withdrawn"
        if [[ $file == *.dmg && -f $releases/${file:r}.md ]]; then echo "move release/${file:r}.md to release/withdrawn"; fi
    done
    if $dry_run; then
        echo "Nothing was changed: this was a dry run."
        exit
    fi
    mkdir -p $releases/withdrawn
    for file in $gone; do
        mv $releases/$file $releases/withdrawn/
        if [[ $file == *.dmg && -f $releases/${file:r}.md ]]; then mv $releases/${file:r}.md $releases/withdrawn/; fi
    done
    cp $edited $appcast

    echo
    echo "Takeup $withdraw is withdrawn. Still to do:"
    if $published; then
        cat <<END
  - Purge Cloudflare's copies, which wrangler can't: dash.cloudflare.com > takeupapp.com > Caching >
    Configuration > Purge Cache > Custom Purge > URL, with these:
$(for file in $gone appcast.xml; do echo "      $address/$file"; done)
    Then each DMG and delta should answer 404: curl -sI $address/${gone[1]}
END
    fi
    cat <<END
  - Take the DMG off its GitHub release, or delete the release: gh release list --repo takeupapp/takeup
  - Take any link to it off the website.
  - Ship the fix as a new version: Tools/release-mac.sh --critical
END
    exit
fi

for file in $files; do
    case $file in
        *.dmg) type=application/x-apple-diskimage ;;
        *) type=application/octet-stream ;;
    esac
    upload $file $releases/$file $type "public, max-age=31536000, immutable"
done
# Last, so it never lists a file that isn't there yet.
upload appcast.xml $appcast application/xml no-cache

if $dry_run; then
    echo "Nothing was uploaded: this was a dry run."
else
    echo "Published at $address."
fi
