#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Measures full screen's open, close and step transitions on the iPhone simulator: builds the
# Internal configuration once, then runs each sequence of TakeupPadUITests/TransitionBench while
# recording the screen. The app's FrameProbe writes a line per transition (see
# Shared/TestMode/FrameProbe.swift). Results go in build/bench/<label>: a .jsonl and .mp4 per
# sequence, summary.tsv, and video-findings.tsv with a strip of frames around each finding.
#
#   Tools/bench-transitions.sh                    # sim, labelled with the short commit
#   Tools/bench-transitions.sh sim baseline       # labelled baseline
#   Tools/bench-transitions.sh compare baseline after
#   Tools/bench-transitions.sh analyse baseline   # summary and video findings again
#
# TAKEUP_BENCH_ONLY="open-close clip" runs only those; TAKEUP_SIMULATOR picks another simulator by id.
set -euo pipefail
zmodload zsh/datetime
cd "$(dirname "$0")/.."
project=$PWD

sequences=(open-close landing landing-stacks interrupt clip step step-during-open end-of-card big grid-step grid-scroll swipe-close swipe-step)
typeset -A tests=(
    open-close testOpenClose landing testLanding landing-stacks testLandingStacks interrupt testInterrupt clip testClip step testStep
    step-during-open testStepDuringOpen end-of-card testEndOfCard big testBig grid-step testGridStep grid-scroll testGridScroll
    swipe-close testSwipeDownToClose swipe-step testSwipeToStep
)

analyse() {
    python3 Tools/TransitionBench/analyse.py summary $1
    python3 Tools/TransitionBench/video.py $1
}

case ${1:-sim} in
compare)
    exec python3 Tools/TransitionBench/analyse.py compare build/bench/${2:?label} build/bench/${3:?label}
    ;;
analyse)
    analyse build/bench/${2:?label}
    exit
    ;;
device)
    # Not done yet, for want of the phone to try it on. What's missing:
    # - the sandbox: TAKEUP_SANDBOX must be inside the app's container on a device, and the UI test
    #   can't write there, so the app would make its own (e.g. under Library/Caches) when
    #   TAKEUP_FRAME_PROBE is set, and TransitionBench would stop waiting on files and wait on an
    #   element the app shows instead when the script is done;
    # - the cards, which TransitionScript already makes when they're missing, more slowly there;
    # - fetching the results: xcrun devicectl device copy from --device <id> --domain-type
    #   appDataContainer --domain-identifier com.keeganjones.Takeup --source <sandbox>/frames.jsonl;
    # - the video: simctl can't record a phone; QuickTime or Control Centre's recording instead.
    # The signposts (category "transitions") already work in Instruments on a device.
    echo "device mode isn't finished; see the comment in $0." >&2
    exit 2
    ;;
sim) ;;
*)
    sed -n '6,18p' "$0"
    exit 1
    ;;
esac

lock=/tmp/takeup-xcode.lock
if [[ -z ${TAKEUP_BENCH_LOCKED:-} ]]; then
    TAKEUP_BENCH_LOCKED=1 exec lockf $lock "$project/Tools/bench-transitions.sh" "$@"
fi

# There are two simulators named iPhone 17; this is the one on iOS 27.2.
udid=${TAKEUP_SIMULATOR:-D7FC2F0D-7079-48BA-8BA9-1042E08BCC6A}
label=${2:-$(git rev-parse --short HEAD)$([[ -n $(git status --porcelain) ]] && echo -dirty)}
out=$project/build/bench/$label
# Kept from run to run, and made again once what goes on them changes.
cards=/tmp/takeup-bench/cards-$(git hash-object Shared/TestMode/TestCardContents.swift | cut -c1-10)
bench=/tmp/takeup-bench/$label
only=(${=TAKEUP_BENCH_ONLY:-$sequences})
destination="platform=iOS Simulator,id=$udid"
common=(-project Takeup.xcodeproj -scheme TakeupPad -configuration Internal -destination $destination
        -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages)

rm -rf $out $bench
mkdir -p $out $bench
started=$SECONDS
xcodegen generate -q
booted=0
if ! xcrun simctl list devices booted | grep -q $udid; then
    xcrun simctl boot $udid
    booted=1
fi
xcrun simctl bootstatus $udid -b >/dev/null

# Release optimisation with Test Mode compiled in, as the owner's own builds have.
echo "Building…"
if ! xcodebuild build-for-testing $common -quiet > $out/build.log 2>&1; then
    grep -E "error:" $out/build.log | head -20
    echo "The build failed; see $out/build.log" >&2
    exit 1
fi

print -r -- "$(git rev-parse HEAD)$([[ -n $(git status --porcelain) ]] && echo ' (with uncommitted changes)')" > $out/commit.txt
print -r -- "$(xcrun simctl list devices | grep $udid | sed 's/^ *//')" > $out/device.txt
: > $out/tests.tsv
for sequence in $only; do
    test=${tests[$sequence]:?no test for $sequence}
    echo "Running $sequence…"
    video=$out/$sequence.mp4
    xcrun simctl io $udid recordVideo --codec=h264 --force $video > $out/$sequence-recording.log 2>&1 &
    recorder=$!
    # When the first frame was recorded, on the clock the app's probe writes its times by.
    until grep -q "Recording started" $out/$sequence-recording.log 2>/dev/null; do sleep 0.05; done
    print -r -- $EPOCHREALTIME > $out/$sequence-video-start.txt
    sleep 1
    result=passed
    TEST_RUNNER_TAKEUP_BENCH_DIR=$bench TEST_RUNNER_TAKEUP_BENCH_CARDS=$cards \
        xcodebuild test-without-building $common -only-testing:TakeupPadUITests/TransitionBench/$test \
        > $out/$sequence-test.log 2>&1 || result=failed
    # SIGINT is how simctl is told to finish the file.
    kill -INT $recorder 2>/dev/null || true
    wait $recorder 2>/dev/null || true
    [[ -f $bench/$sequence/frames.jsonl ]] && cp $bench/$sequence/frames.jsonl $out/$sequence.jsonl
    grep -aE "error:|XCTAssert|failed -" $out/$sequence-test.log | cut -c1-200 | head -5 || true
    print -r -- "$sequence	$result" >> $out/tests.tsv
    echo "$sequence $result"
done
# Each run's sandboxes; the cards are kept for the next run.
rm -rf $bench
(( booted )) && xcrun simctl shutdown $udid

analyse $out
echo "Took $(( (SECONDS - started) / 60 )) min $(( (SECONDS - started) % 60 )) s. Results in $out"
