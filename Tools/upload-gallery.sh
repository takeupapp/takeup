#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Takes a picture of every state of the import and upload UI, and writes a contact sheet of them.
#
#   Tools/upload-gallery.sh                        # Mac, iPad and iPhone, into build/gallery
#   Tools/upload-gallery.sh ipad                   # or mac, or iphone
#   Tools/upload-gallery.sh all build/gallery-new  # into another folder, to compare the two
set -euo pipefail
cd "$(dirname "$0")/.."

case ${1:-all} in
    all) platforms=(mac ipad iphone) ;;
    mac|ipad|iphone) platforms=($1) ;;
    *) print -u2 "usage: $0 [mac|ipad|iphone|all] [output-folder]"; exit 2 ;;
esac
out=${2:-build/gallery}
mkdir -p $out
out=${out:A}

failed=()
for platform in $platforms; do
    mkdir -p $out/$platform
    rm -f $out/$platform/*.png(N) $out/$platform/captions.tsv
    TEST_RUNNER_TAKEUP_SCREENSHOTS=$out Tools/test.sh $platform TakeupTests/UploadGalleryTests || failed+=($platform)
    [[ -s $out/$platform/captions.tsv ]] || failed+=("$platform (no pictures)")
done

thumbs=$(mktemp -d)
trap 'rm -rf $thumbs' EXIT
index=$out/index.html
{
    cat <<'HTML'
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<title>Takeup: import and upload states</title>
<style>
body { font: 13px -apple-system, sans-serif; margin: 24px; background: #e9e9e7; color: #222; }
h2 { margin: 32px 0 12px; }
.grid { display: grid; gap: 16px; grid-template-columns: repeat(auto-fill, minmax(360px, 1fr)); }
.iphone .grid { grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); }
figure { margin: 0; background: #fff; border-radius: 8px; padding: 8px; }
img { display: block; width: 100%; height: auto; }
figcaption { margin-top: 6px; }
code { color: #777; }
</style>
</head>
<body>
HTML
    for platform label in mac Mac ipad iPad iphone iPhone; do
        [[ -s $out/$platform/captions.tsv ]] || continue
        print "<section class=\"$platform\"><h2>$label</h2><div class=\"grid\">"
        LC_ALL=C sort $out/$platform/captions.tsv | while IFS=$'\t' read -r file caption; do
            caption=${caption//&/&amp;}; caption=${caption//</&lt;}; caption=${caption//>/&gt;}
            sips -Z 900 -s format jpeg -s formatOptions 70 $out/$platform/$file --out $thumbs/thumb.jpg >/dev/null
            print "<figure><a href=\"$platform/$file\"><img alt=\"\" src=\"data:image/jpeg;base64,$(base64 -i $thumbs/thumb.jpg)\"></a><figcaption>$caption<br><code>$file</code></figcaption></figure>"
        done
        print "</div></section>"
    done
    print "</body>\n</html>"
} > $index

print "$index"
if (( $#failed )); then
    print -u2 "Failed: ${(j:, :)failed}"
    exit 1
fi
