#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Takes the pictures and the demo clip for an announcement: the app itself in the simulator, in its
# sandbox, with the sample shots, driven by Tools/ios-sandbox.sh. The status bar reads 9:41.
#
#   Tools/promo.sh iphone        # pictures and clip into build/promo/iphone
#   Tools/promo.sh ipad          # the same on the 13-inch iPad, in landscape
#   Tools/promo.sh iphone clip   # only the clip, or `stills` for only the pictures
#
# The sample import is over within seconds, too soon to catch with a screenshot, so the clip's frames
# through it are saved as progress-NN.png: keep the one that shows the import best. If it took under
# six seconds the clip plays it slowed to last that long. Needs ffmpeg for the clip.
#
# The Mac's pictures come from TEST_RUNNER_TAKEUP_PROMO=$PWD/build/promo/mac Tools/test.sh mac PromoShotsTests.
set -euo pipefail
zmodload zsh/datetime
cd "$(dirname "$0")/.."

platform=${1:-}
what=${2:-all}
case $platform in
    iphone) device="iPhone 17" ;;
    ipad) device="iPad Pro 13-inch (M5)" ;;
    *) sed -n '6,15p' "$0"; exit 2 ;;
esac
out=$PWD/build/promo/$platform
mkdir -p $out
sandbox=/tmp/takeup-ios-sandbox

send() { Tools/ios-sandbox.sh send "$@" | { grep FAILED >&2 && exit 1 || true } }
shot() { xcrun simctl io $udid screenshot $out/$1.png >/dev/null 2>&1 }
fresh() {
    # The tip over the grid shows again.
    find $sandbox -maxdepth 3 -name Tips -exec rm -rf {} +
    send "launch $sandbox TAKEUP_SETUP=1" "wait 3"
    [[ $platform == ipad ]] && send "rotate landscape" "wait 2"
    true
}

recorder=
finish() {
    [[ -n $recorder ]] && kill -INT $recorder 2>/dev/null
    xcrun simctl status_bar $udid clear 2>/dev/null
    xcrun simctl ui $udid appearance light 2>/dev/null
    Tools/ios-sandbox.sh --clean
}

Tools/ios-sandbox.sh $platform "Sample Shots" >/dev/null
udid=$(xcrun simctl list devices booted | grep -F "    $device (" | grep -oE '[0-9A-F-]{36}' | head -1)
trap finish EXIT
xcrun simctl status_bar $udid override --time "9:41" --batteryState discharging --batteryLevel 100 \
    --cellularBars 4 --wifiBars 3 --cellularMode active --dataNetwork wifi --wifiMode active
xcrun simctl ui $udid appearance light

# Rejects on the grid, and opens a shot full screen.
cull=("tapin DSC_0113 xmark" "wait 0.8" "tapin DSC_0106 xmark" "wait 1.2" "tap DSC_0112" "wait 1.5")
# The full-screen close button has the same name as every tile's reject button.
if [[ $platform == iphone ]]; then close="tapxy 31 90"; else close="tapxy 32 62"; fi

if [[ $what != clip ]]; then
    fresh
    # On the iPad the sandbox's own badge shows behind the welcome.
    [[ $platform == iphone ]] && shot 00-welcome
    send "tap Try with Sample Shots" "wait 5"
    send "tap xmark.circle.fill" "wait 1" $cull
    send "tap Keep" "wait 1.2" "tap Keep" "wait 1.2" "tap Reject" "wait 1.5"
    shot 02-full-screen
    send "tap Keep" "wait 1.2" $close "wait 2"
    # Coming back leaves the iPad's grid a little way down.
    [[ $platform == ipad ]] && send "swipe 700 350 700 700" "wait 1.5"
    shot 01-grid
    xcrun simctl ui $udid appearance dark
    sleep 2
    shot 01-grid-dark
    send "tap DSC_0111" "wait 2"
    shot 02-full-screen-pears
    send $close "wait 1.5"
    xcrun simctl ui $udid appearance light
    sleep 2
    send "tap Import" "wait 2.5"
    shot 03-plan
    send "taplowest Import" "waitfor Safe to remove" "wait 2"
    shot 05-safe-to-remove
    xcrun simctl ui $udid appearance dark
    sleep 2
    shot 05-safe-to-remove-dark
    xcrun simctl ui $udid appearance light
fi

if [[ $what != stills ]]; then
    fresh
    # The iPad's clip begins with the sample card open, as the sandbox's own badge shows behind the welcome.
    opens=("wait 1.5" "tap Try with Sample Shots" "wait 3")
    if [[ $platform == ipad ]]; then
        send "tap Try with Sample Shots" "wait 4"
        opens=("wait 2")
    fi
    raw=$out/clip-raw.mov
    rm -f $raw
    # A script's background jobs ignore the interrupt that ends a recording, so it's let through again.
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' xcrun simctl io $udid recordVideo --codec h264 --force $raw 2> $out/record.log &
    recorder=$!
    until grep -q "Recording started" $out/record.log; do sleep 0.1; done
    began=$EPOCHREALTIME
    send $opens "tap xmark.circle.fill" "wait 0.8" $cull \
        "tap Keep" "wait 1" "tap Keep" "wait 1" "tap Reject" "wait 1.2" "tap Keep" "wait 1" $close "wait 1.8" \
        "tap Import" "wait 2.5"
    pressed=$(( EPOCHREALTIME - began ))
    send "taplowest Import" "waitfor Safe to remove"
    safe=$(( EPOCHREALTIME - began ))
    # A recording ends with the screen's last change, so the clip holds its last frame instead.
    send "wait 2"
    kill -INT $recorder
    wait $recorder 2>/dev/null || true
    recorder=
    rm -f $out/record.log

    # The sample import can be over within a second, so from Import being pressed until the card is safe
    # to remove the clip is slowed to last six seconds, if it took less.
    took=$(( safe - pressed ))
    slow=$(( took < 6 ? 6 / took : 1 ))
    filter="[0:v]fps=30,split=3[a][b][c];\
[a]trim=0:$pressed,setpts=PTS-STARTPTS[a1];\
[b]trim=$pressed:$safe,setpts=$slow*(PTS-STARTPTS)[b1];\
[c]trim=start=$safe,setpts=PTS-STARTPTS[c1];\
[a1][b1][c1]concat=n=3:v=1,fps=30,tpad=stop_mode=clone:stop_duration=3,format=yuv420p[v]"
    ffmpeg -v error -y -i $raw -filter_complex $filter -map "[v]" -c:v libx264 -crf 20 -preset slow -movflags +faststart -an $out/takeup-demo-$platform.mp4
    print "The import took $took seconds, played at 1/$slow of its speed."
    rm -f $out/progress-*.png(N)
    ffmpeg -v error -y -ss $pressed -t $took -i $raw -vf "fps=10" $out/progress-%02d.png
    width=360
    [[ $platform == ipad ]] && width=640
    ffmpeg -v error -y -i $out/takeup-demo-$platform.mp4 \
        -vf "fps=10,scale=$width:-2:flags=lanczos,split[p][q];[p]palettegen=stats_mode=full[pal];[q][pal]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
        $out/takeup-demo-$platform.gif
    rm -f $raw
fi
print $out
