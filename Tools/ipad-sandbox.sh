#!/bin/zsh
# Runs the iPad app in the simulator against a throwaway sandbox (see Shared/Support/Sandbox.swift):
# its own data folder, log and stand-in NAS folder, and a card folder SANDCARD1 holding a copy
# of the camera folder given. The UI driver (TakeupPadUITests/Driver.swift) then carries out
# steps sent with `send`, so the app can be tried without a Simulator window.
#
#   Tools/ipad-sandbox.sh /Volumes/SOMECARD    # fresh sandbox, build, start the driver, launch
#   Tools/ipad-sandbox.sh send "tap Open SANDCARD1" "wait 3" "shot /tmp/shot.png"
#   Tools/ipad-sandbox.sh --clean              # stop the driver, shut the simulator, delete the sandbox
#
# Add TAKEUP_TEST_SMB=host:port to a `launch` step to use a throwaway SMB server instead of
# the stand-in folder.
set -euo pipefail
root=/tmp/takeup-pad-sandbox
driver=/tmp/takeup-driver
device=${TAKEUP_SIMULATOR:-"iPad Pro 13-inch (M5)"}
project=$(cd "$(dirname "$0")/.." && pwd)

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

case ${1:-} in
send)
    shift
    send "$@"
    ;;
--clean)
    [[ -d $driver ]] && send quit >/dev/null || true
    xcrun simctl shutdown "$device" 2>/dev/null || true
    rm -rf $root $driver
    ;;
?*)
    rm -rf $root $driver
    mkdir -p $root/NAS/Camera $root/SANDCARD1 $driver
    rsync -a --exclude '._*' "$1/DCIM" $root/SANDCARD1/
    xcrun simctl boot "$device" 2>/dev/null || true
    xcrun simctl bootstatus "$device" -b >/dev/null
    destination="platform=iOS Simulator,name=$device"
    cd $project
    xcodebuild -project Takeup.xcodeproj -scheme TakeupPad -destination "$destination" -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages build-for-testing -quiet
    nohup xcodebuild -project Takeup.xcodeproj -scheme TakeupPad -destination "$destination" -derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages \
        test-without-building -only-testing:TakeupPadUITests/Driver/testServe > $driver/driver.log 2>&1 &
    until grep -q "testServe\]' started" $driver/driver.log 2>/dev/null; do sleep 0.5; done
    send "launch $root" "wait 2"
    ;;
*)
    sed -n '2,13p' "$0"
    ;;
esac
