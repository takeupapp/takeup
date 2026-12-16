#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs the unit tests in a throwaway sandbox, one run at a time across every checkout: they share
# /tmp/takeup-tests and the simulator.
#
#   Tools/test.sh                              # the Mac's tests, then the iPad's
#   Tools/test.sh mac                          # or ipad, or iphone
#   Tools/test.sh mac TakeupTests/ImportTests  # only these (Swift Testing needs the test's "()")
set -euo pipefail
cd "$(dirname "$0")/.."

lock=/tmp/takeup-xcode.lock
if [[ -z ${TAKEUP_TEST_LOCKED:-} ]]; then
    TAKEUP_TEST_LOCKED=1 exec lockf $lock "$PWD/Tools/test.sh" "$@"
fi

platform=all
case ${1:-} in mac|ipad|iphone|all) platform=$1; shift ;; esac
xcodegen generate -q
name=$(basename "$PWD")-$(print -rn -- "$PWD" | md5 -q | cut -c1-6)
derived=/tmp/takeup-dd-$name
# Packages are the same in every checkout, and the lock keeps two runs from resolving at once.
packages=/tmp/takeup-packages
failed=0
# TAKEUP_XCODEBUILD_ARGS adds build settings, as CI does to sign without the maintainer's team.

# Each cache is 5-9 GB and agents make a checkout per task: keep the 3 most recently used, and drop
# any whose checkout is gone.
mkdir -p $derived
print -r -- "$PWD" > $derived/checkout
touch $derived
for cache in /tmp/takeup-dd-*(N/om[4,-1]); do rm -rf $cache; done
for cache in /tmp/takeup-dd-*(N/); do
    [[ -f $cache/checkout && -d $(<$cache/checkout) ]] || rm -rf $cache
done

run() {
    local label=$1 scheme=$2 target=$3 destination=$4; shift 4
    local log=/tmp/takeup-test-$name-$label.log result=0 build=$label
    # The iPad's build serves the iPhone too.
    [[ $label == iphone ]] && build=ipad
    if ! grep -q 'key = "TAKEUP_SANDBOX"' Takeup.xcodeproj/xcshareddata/xcschemes/$scheme.xcscheme; then
        echo "$scheme doesn't set TAKEUP_SANDBOX, so its tests would use real data." >&2
        exit 1
    fi
    rm -rf /tmp/takeup-tests
    xcodebuild test -project Takeup.xcodeproj -scheme $scheme -destination $destination \
        -derivedDataPath $derived/$build -clonedSourcePackagesDirPath $packages -packageAuthorizationProvider netrc \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
        ${@/#/-only-testing:$target/} ${=TAKEUP_XCODEBUILD_ARGS:-} > $log 2>&1 || result=$?
    grep -aE "error:|recorded an issue|Test run with|Executed .* tests?" $log | sort -u | cut -c1-300 | head -30 || true
    # A filter that matches nothing passes.
    if (( result == 0 )) && ! grep -aqE "Test run with [1-9]|Executed [1-9]" $log; then
        echo "No tests ran."
        result=1
    fi
    (( result == 0 )) && echo "$label passed ($log)" || { echo "$label FAILED ($log)"; failed=1; }
}

# A suite may be named with its target or without, as `Suite/test()` has a slash of its own.
only=("${@#(TakeupTests|TakeupPadTests)/}")
[[ $platform == ipad || $platform == iphone ]] || run mac Takeup TakeupTests 'platform=macOS,arch=arm64' "${only[@]}"
# TAKEUP_TEST_SIMULATOR names another iPad by its UDID, as Tools/test-destinations.sh does its clone.
ipad=${TAKEUP_TEST_SIMULATOR:+id=$TAKEUP_TEST_SIMULATOR}
[[ $platform == mac || $platform == iphone ]] || run ipad TakeupPadTests TakeupPadTests "platform=iOS Simulator,${ipad:-name=iPad Pro 11-inch (M5)}" "${only[@]}"
# Only run when asked for.
[[ $platform == iphone ]] && run iphone TakeupPadTests TakeupPadTests 'platform=iOS Simulator,name=iPhone 17' "${only[@]}"
exit $failed
