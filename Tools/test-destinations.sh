#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Whole imports through the app's own code to real destinations on this Mac: an SMB server in a
# throwaway container, with Tools/fault-proxy.py in front of it for faults; disk images standing in
# for drives; and the Photos library of a cloned simulator. Only 127.0.0.1 is ever contacted, and
# everything the run makes is removed at the end, however it ends. CI doesn't run this.
#
#   Tools/test-destinations.sh               # mac, ipad and photos
#   Tools/test-destinations.sh mac ipad      # any of them: mac (drives, and the share as mount_smbfs
#                                            # mounts it), ipad (SMB with the iPad's own client),
#                                            # photos (the iPad's import to Photos, in a clone)
#   Tools/test-destinations.sh --keep mac    # leaves the server, mounts and clone up to look at
#   Tools/test-destinations.sh --clean       # removes what a kept or stopped run left
#
# It needs Docker Desktop, which it starts if it isn't running and stops again after, and pulls the
# server's image if it isn't here, which it then removes again. The tests run through Tools/test.sh,
# so they queue behind other checkouts' tests.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD

image=dockurr/samba:4.23.10@sha256:2a0452a12b7a244a22f18d0f233101bb8d4952b5500ae263905e3b9dad3bf2ae
base=/tmp/takeup-destinations
label=takeup-destinations
clone_prefix="Takeup Destinations"
bundle=com.keeganjones.Takeup

keep=0 clean=0 platforms=()
for argument in "$@"; do
    case $argument in
        mac|ipad|photos) platforms+=$argument ;;
        --keep) keep=1 ;;
        --clean) clean=1 ;;
        *) echo "Usage: $0 [mac] [ipad] [photos] [--keep] | --clean" >&2; exit 2 ;;
    esac
done
(( ${#platforms} )) || platforms=(mac ipad photos)
wants() { (( ${platforms[(Ie)$1]} )) }

docker_up() { docker info >/dev/null 2>&1 }

# Disk images attached from under a folder, by device.
attached_under() {
    hdiutil info -plist | python3 -I -c '
import plistlib, sys
prefix = sys.argv[1]
for image in plistlib.loads(sys.stdin.buffer.read()).get("images", []):
    if image.get("image-path", "").startswith(prefix):
        devices = [e["dev-entry"] for e in image.get("system-entities", []) if "dev-entry" in e]
        if devices: print(min(devices, key=len))' "$1"
}

# Simulators this script cloned, by UDID.
clones() {
    xcrun simctl list devices -j | python3 -I -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for device in devices:
        if device["name"].startswith(sys.argv[1] + " "): print(device["udid"])' "$clone_prefix"
}

# Everything a run made, by what it recorded in its folder; and with --clean, anything else of
# this script's, found by its label, name or folder.
clean_run() {
    local dir=$1 real=${1:A}
    if [[ -f $dir/proxy.pid ]] && ps -p "$(<$dir/proxy.pid)" -o command= 2>/dev/null | grep -q fault-proxy.py; then
        kill "$(<$dir/proxy.pid)" 2>/dev/null || true
    fi
    for point in ${(f)"$(mount | sed -n "s|.* on \\($real/[^ ]*\\) (.*|\\1|p" || true)"}; do
        umount "$point" 2>/dev/null || diskutil unmount force "$point" >/dev/null 2>&1 || echo "Couldn't unmount $point" >&2
    done
    for device in ${(f)"$(attached_under $real/)"}; do
        hdiutil detach -force "$device" -quiet || echo "Couldn't detach $device" >&2
    done
    if [[ -f $dir/container ]] && docker_up; then
        docker rm -f "$(<$dir/container)" >/dev/null 2>&1 || true
    fi
    if [[ -f $dir/clone ]]; then
        xcrun simctl shutdown "$(<$dir/clone)" >/dev/null 2>&1 || true
        xcrun simctl delete "$(<$dir/clone)" || echo "Couldn't delete the simulator $(<$dir/clone)" >&2
    fi
    [[ -f $dir/pulled-image ]] && touch $base/remove-image
    [[ -f $dir/started-docker ]] && touch $base/stop-docker
    chmod -R u+w $dir 2>/dev/null || true
    rm -rf $dir
}

finish_docker() {
    if [[ -f $base/remove-image ]] && docker_up; then
        docker rmi "$image" >/dev/null 2>&1 || echo "Couldn't remove $image" >&2
    fi
    rm -f $base/remove-image
    if [[ -f $base/stop-docker ]]; then
        docker desktop stop >/dev/null 2>&1 || echo "Couldn't stop Docker Desktop" >&2
    fi
    rm -f $base/stop-docker
    rmdir $base 2>/dev/null || true
}

leftovers() {
    local real=${base:A} found=()
    docker_up && found+=(${(f)"$(docker ps -aq --filter label=$label | sed 's/^/container /' || true)"})
    found+=(${(f)"$(mount | grep " on $real/" | sed 's/^/mount /' || true)"})
    found+=(${(f)"$(attached_under $real/ | sed 's/^/disk image /' || true)"})
    found+=(${(f)"$(clones | sed 's/^/simulator /' || true)"})
    found+=(${(f)"$(pgrep -fl "$repo/Tools/fault-proxy.py" | sed 's/^/proxy /' || true)"})
    [[ -e $base ]] && found+=("folder $base")
    found=(${found:#})
    echo "Left behind:"
    if (( ${#found} )); then printf '  %s\n' "${found[@]}"; else echo "  nothing (containers, mounts, disk images, simulator clones, proxies, $base)"; fi
    if docker_up; then echo "  Docker Desktop is running"; else echo "  Docker Desktop is stopped"; fi
}

if (( clean )); then
    for dir in $base/*(N/); do clean_run $dir; done
    docker_up && for id in ${(f)"$(docker ps -aq --filter label=$label)"}; do docker rm -f $id >/dev/null; done
    for udid in ${(f)"$(clones)"}; do xcrun simctl shutdown $udid >/dev/null 2>&1 || true; xcrun simctl delete $udid; done
    pkill -f "$repo/Tools/fault-proxy.py" 2>/dev/null || true
    finish_docker
    leftovers
    exit 0
fi

run=$(date +%Y%m%d-%H%M%S)-$$
dir=$base/$run
mkdir -p $dir
started=$SECONDS

finish() {
    local result=$?
    trap - EXIT INT TERM
    if (( keep )); then
        echo "Kept in $dir; remove it all with: Tools/test-destinations.sh --clean"
    else
        clean_run $dir
        finish_docker
    fi
    leftovers
    echo "Took $(( (SECONDS - started) / 60 ))m $(( (SECONDS - started) % 60 ))s"
    exit $result
}
trap finish EXIT
trap 'exit 130' INT TERM

ports=(${(f)"$(python3 -I -c '
import socket
sockets = [socket.socket() for _ in range(3)]
for s in sockets: s.bind(("127.0.0.1", 0))
for s in sockets: print(s.getsockname()[1])')"})
smb=127.0.0.1:${ports[1]} proxy=127.0.0.1:${ports[2]} control=127.0.0.1:${ports[3]}

if wants mac || wants ipad; then
    if ! docker_up; then
        echo "Starting Docker Desktop…"
        touch $dir/started-docker
        docker desktop start --timeout 300 >/dev/null
    fi
    if ! docker image inspect $image >/dev/null 2>&1; then
        touch $dir/pulled-image
        docker pull -q $image >/dev/null
    fi

    # A share for imports, a small one that fills up, and one that can't be written to.
    cat > $dir/samba.sh <<'EOF'
set -e
cat > /etc/samba/smb.conf <<'CONF'
[global]
  server role = standalone server
  map to guest = never
  smb ports = 445
  disable netbios = yes
  load printers = no
  log file = /dev/stdout
[Photos]
  path = /share
  writable = yes
  valid users = test
[Small]
  path = /small
  writable = yes
  valid users = test
[Locked]
  path = /locked
  read only = yes
  valid users = test
CONF
adduser -D -H -s /sbin/nologin test
printf 'test\ntest\n' | smbpasswd -a -s test >/dev/null
mkdir -p /share/Camera/2026 /small/Camera /locked/Camera
printf 'mine' > /share/Camera/2026/Mine.JPG
chown -R test /share /small
echo ready
exec smbd --foreground --no-process-group --debug-stdout
EOF
    container=$label-$run
    print -r -- $container > $dir/container
    docker run -d --rm --name $container --label $label -p $smb:445 \
        --tmpfs /share:size=1g,mode=0777 --tmpfs /small:size=40m,mode=0777 --tmpfs /locked:size=1m,mode=0777 \
        -v $dir/samba.sh:/samba.sh:ro --entrypoint sh $image /samba.sh >/dev/null
    for _ in {1..60}; do docker logs $container 2>&1 | grep -q "smbd version" && break; sleep 0.5; done
    docker logs $container 2>&1 | grep -q "smbd version" || { docker logs $container >&2; exit 1; }

    python3 -I $repo/Tools/fault-proxy.py --listen ${proxy#*:} --target ${smb#*:} --control ${control#*:} --container $container > $dir/proxy.log 2>&1 &
    print -r -- $! > $dir/proxy.pid
    for _ in {1..20}; do print stats | nc 127.0.0.1 ${control#*:} >/dev/null 2>&1 && break; sleep 0.25; done
    export TEST_RUNNER_TAKEUP_TEST_FAULTS=$control TEST_RUNNER_TAKEUP_TEST_SMB_PROXY=$proxy
fi

failed=0
if wants mac; then
    # The mount points can't be written to, so nothing lands in one while its share isn't mounted.
    for share in Photos Small; do
        mkdir -p $dir/mounts/$share
        chmod 555 $dir/mounts/$share
    done
    mount_smbfs -N -o nobrowse //test:test@$proxy/Photos $dir/mounts/Photos
    mount_smbfs -N -o nobrowse //test:test@$smb/Small $dir/mounts/Small
    mkdir -p $dir/drives
    TEST_RUNNER_TAKEUP_TEST_SMB_MOUNTS=$dir/mounts TEST_RUNNER_TAKEUP_TEST_MOUNT=$dir/mounts/Photos TEST_RUNNER_TAKEUP_TEST_DRIVES=$dir/drives \
        Tools/test.sh mac TakeupTests/DriveImportTests TakeupTests/MacSMBImportTests TakeupTests/TestModeDriveTests || failed=1
fi

if wants ipad || wants photos; then
    suites=()
    wants ipad && suites+=(TakeupTests/PadSMBImportTests TakeupTests/SMBUploadTests TakeupTests/TestModeServerTests)
    if wants photos; then
        # The newest iPad Pro 11-inch that isn't in use.
        source=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
found = [(runtime, d["udid"]) for runtime, devices in json.load(sys.stdin)["devices"].items()
         for d in devices if d["name"] == "iPad Pro 11-inch (M5)" and d["state"] == "Shutdown"]
print(max(found)[1] if found else "")')
        [[ -n $source ]] || { echo "No iPad Pro 11-inch (M5) simulator is free to clone." >&2; exit 1; }
        clone=$(xcrun simctl clone $source "$clone_prefix $run")
        print -r -- $clone > $dir/clone
        xcrun simctl boot $clone
        xcrun simctl privacy $clone grant photos-add $bundle
        export TAKEUP_TEST_SIMULATOR=$clone TEST_RUNNER_TAKEUP_TEST_PHOTOS=$clone
        export TEST_RUNNER_TAKEUP_TEST_PHOTOS_MEDIA=$HOME/Library/Developer/CoreSimulator/Devices/$clone/data/Media
        suites+=(TakeupTests/SimulatorPhotosTests)
    fi
    wants ipad && export TEST_RUNNER_TAKEUP_TEST_SMB=$smb
    Tools/test.sh ipad $suites || failed=1
fi
exit $failed
