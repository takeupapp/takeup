#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs the iOS app in the iPad or iPhone simulator against a throwaway sandbox (see
# Shared/Support/Sandbox.swift): its own data folder, log and stand-in NAS folder, and a card folder
# SANDCARD1 holding a copy of the camera folder given. The UI driver (TakeupPadUITests/Driver.swift)
# then carries out steps sent with `send`, so the app can be tried without a Simulator window.
#
#   Tools/ios-sandbox.sh /Volumes/SOMECARD         # on the iPad: fresh sandbox, build, start the driver, launch
#   Tools/ios-sandbox.sh iphone /Volumes/SOMECARD  # the same on the iPhone
#   Tools/ios-sandbox.sh send "tap Open SANDCARD1" "wait 3" "shot /tmp/shot.png"
#   Tools/ios-sandbox.sh --clean                   # stop the driver, shut the simulator, delete the sandbox
#
# Add TAKEUP_TEST_SMB=host:port to a `launch` step to use a throwaway SMB server instead of
# the stand-in folder. TAKEUP_SIMULATOR names another simulator.
set -euo pipefail
root=/tmp/takeup-ios-sandbox
driver=/tmp/takeup-driver
project=$(cd "$(dirname "$0")/.." && pwd)

case ${1:-} in
    iphone) device=${TAKEUP_SIMULATOR:-"iPhone 17"}; shift ;;
    ipad) device=${TAKEUP_SIMULATOR:-"iPad Pro 13-inch (M5)"}; shift ;;
    # The one the driver was started on.
    send|--clean) [[ -f $driver/device ]] && device=$(<$driver/device) || device="iPad Pro 13-inch (M5)" ;;
    *) device=${TAKEUP_SIMULATOR:-"iPad Pro 13-inch (M5)"} ;;
esac

send() {
    rm -f $driver/done.txt
    printf "%s\n" "$@" > $driver/steps.tmp && mv $driver/steps.tmp $driver/steps.txt
    until [[ -f $driver/done.txt ]]; do
        # The driver ends with the app, as when it crashes or another build is installed over it.
        if grep -Eq "Test Suite 'Selected tests' (passed|failed)" $driver/driver.log 2>/dev/null; then
            echo "The driver has stopped; see $driver/driver.log" >&2
            return 1
        fi
        sleep 0.25
    done
    cat $driver/done.txt
}

running() { [[ -f $driver/pid ]] && kill -0 $(<$driver/pid) 2>/dev/null }

case ${1:-} in
send)
    shift
    if ! running; then
        echo "The driver isn't running. Start it with: Tools/ios-sandbox.sh [iphone|ipad] <camera card>" >&2
        exit 1
    fi
    send "$@"
    ;;
--clean)
    running && send quit >/dev/null || true
    xcrun simctl shutdown "$device" 2>/dev/null || true
    rm -rf $root $driver
    ;;
?*)
    rm -rf $root $driver
    mkdir -p $root/NAS/Camera $root/SANDCARD1 $driver
    print -r -- $device > $driver/device
    rsync -a --exclude '._*' "$1/DCIM" $root/SANDCARD1/
    (cd $project && xcodegen generate -q)
    # The driver test skips itself without this, so that running the scheme's tests in Xcode ends.
    export TEST_RUNNER_TAKEUP_DRIVER_RUN=1
    xcrun simctl boot "$device" 2>/dev/null || true
    xcrun simctl bootstatus "$device" -b >/dev/null
    destination="platform=iOS Simulator,name=$device"
    cd $project
    xcodebuild -project Takeup.xcodeproj -scheme TakeupPad -destination "$destination" -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages build-for-testing -quiet
    nohup xcodebuild -project Takeup.xcodeproj -scheme TakeupPad -destination "$destination" -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages \
        test-without-building -only-testing:TakeupPadUITests/Driver/testServe > $driver/driver.log 2>&1 &
    print $! > $driver/pid
    started() { grep -q "testServe\]' started" $driver/driver.log 2>/dev/null }
    # Ten minutes, as a simulator that has just booted is slow to start its first UI test.
    for _ in {1..1200}; do
        if started || ! running; then break; fi
        sleep 0.5
    done
    if ! started; then
        kill $(<$driver/pid) 2>/dev/null || true
        echo "The driver didn't start. The end of $driver/driver.log:" >&2
        tail -n 30 $driver/driver.log >&2
        exit 1
    fi
    send "launch $root" "wait 2"
    ;;
*)
    sed -n '2,17p' "$0"
    ;;
esac
