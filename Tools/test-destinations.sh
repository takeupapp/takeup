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
# It needs Docker Desktop, which it starts if it isn't running, and pulls the server's image if it
# isn't here. The last run to finish removes the image and quits Docker Desktop again, unless other
# containers are running by then. Runs from other checkouts can overlap: each keeps to its own
# folder, container and clone, and --clean leaves a run that's still going alone. The tests run
# through Tools/test.sh, so they queue behind other checkouts' tests.
#
# TAKEUP_DESTINATIONS_BASE moves the runs' folder elsewhere under /tmp, to try the script itself.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD

image=dockurr/samba:4.23.10@sha256:2a0452a12b7a244a22f18d0f233101bb8d4952b5500ae263905e3b9dad3bf2ae
base=${TAKEUP_DESTINATIONS_BASE:-/tmp/takeup-destinations}
[[ $base == /tmp/* ]] || { echo "TAKEUP_DESTINATIONS_BASE must be under /tmp" >&2; exit 2; }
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
import os, plistlib, sys
prefix = sys.argv[1]
for image in plistlib.loads(sys.stdin.buffer.read()).get("images", []):
    if os.path.realpath(image.get("image-path", "")).startswith(prefix):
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

# A run's process, by pid and start time, so a pid reused since doesn't pass for it.
process_id() {
    local started
    started=$(ps -p $1 -o lstart= 2>/dev/null) || true
    print -r -- "$1 ${(j: :)${=started}}"
}

# Whether the run with this folder is still going.
live() {
    [[ -f $1/pid ]] || return 1
    local pid started
    read -r pid started < $1/pid || true
    [[ -n $pid ]] && kill -0 $pid 2>/dev/null && [[ $(process_id $pid) == "$pid $started" ]]
}

# The runs still going, other than this one, by name.
live_runs() {
    local other
    for other in $base/*(N/); do
        [[ ${other:t} != ${run:-} ]] && live $other && print -r -- ${other:t}
    done
    return 0
}

# Everything a run made, by what it recorded in its folder; and with --clean, anything else of
# this script's, found by its label, name or folder.
clean_run() {
    local dir=$1 real=${1:A}
    # Images first: the card's is on a share, whose link goes next.
    for device in ${(f)"$(attached_under $real/)"}; do
        hdiutil detach -force "$device" -quiet || echo "Couldn't detach $device" >&2
    done
    for point in ${(f)"$(mount | sed -n "s|.* on \\($real/[^ ]*\\) (.*|\\1|p" || true)"}; do
        umount "$point" 2>/dev/null || diskutil unmount force "$point" >/dev/null 2>&1 || echo "Couldn't unmount $point" >&2
    done
    for pid in $dir/proxy.pid $dir/card-proxy.pid; do
        if [[ -f $pid ]] && ps -p "$(<$pid)" -o command= 2>/dev/null | grep -q fault-proxy.py; then
            kill "$(<$pid)" 2>/dev/null || true
        fi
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

# The image and Docker Desktop are shared: a run that's still going leaves them to whichever run
# finishes last, and a container that isn't a run's keeps Docker Desktop up.
finish_docker() {
    local others=(${(f)"$(live_runs)"})
    if (( ${#others} )); then
        [[ -f $base/remove-image || -f $base/stop-docker ]] && echo "Left the image and Docker Desktop to the run still going: ${others[*]}"
        return
    fi
    if [[ -f $base/remove-image ]] && docker_up; then
        docker rmi "$image" >/dev/null 2>&1 || echo "Couldn't remove $image" >&2
    fi
    rm -f $base/remove-image
    if [[ -f $base/stop-docker ]]; then
        local running=()
        docker_up && running=(${(f)"$(docker ps --format '{{.Names}}' || true)"})
        if (( ${#running} )); then
            echo "Left Docker Desktop running, which this script started, for the containers running in it: ${running[*]}"
        else
            docker desktop stop >/dev/null 2>&1 || echo "Couldn't stop Docker Desktop" >&2
        fi
    fi
    rm -f $base/stop-docker
    rmdir $base 2>/dev/null || true
}

# The proxies of runs that are still going, by pid.
live_proxies() {
    local other pid
    for other in ${(f)"$(live_runs)"}; do
        for pid in $base/$other/{proxy,card-proxy}.pid(N); do print -r -- $(<$pid); done
    done
    return 0
}

# What's left, other than what the runs still going are using.
leftovers() {
    local real=${base:A} found=() others=(${(f)"$(live_runs)"}) other skip proxies=(${(f)"$(live_proxies)"})
    docker_up && found+=(${(f)"$(docker ps -a --filter label=$label --format '{{.Names}}' | sed 's/^/container /' || true)"})
    found+=(${(f)"$(mount | grep " on $real/" | sed 's/^/mount /' || true)"})
    found+=(${(f)"$(attached_under $real/ | sed 's/^/disk image /' || true)"})
    found+=(${(f)"$(clones | sed 's/^/simulator /' || true)"})
    found+=(${(f)"$(pgrep -f "/Tools/fault-proxy.py --listen" | grep -vxF -e "${(F)proxies}" -e '' | sed 's/^/proxy /' || true)"})
    for other in $others; do
        for skip in $other ${(f)"$(cat $base/$other/clone 2>/dev/null || true)"} ${(f)"$(attached_under ${base:A}/$other/)"}; do
            [[ -n $skip ]] && found=(${found:#*$skip*})
        done
    done
    (( ${#others} )) || { [[ -e $base ]] && found+=("folder $base") }
    found=(${found:#})
    (( ${#others} )) && echo "Still going, and left alone: ${others[*]}"
    echo "Left behind:"
    if (( ${#found} )); then printf '  %s\n' "${found[@]}"; else echo "  nothing (containers, mounts, disk images, simulator clones, proxies, $base)"; fi
    if docker_up; then echo "  Docker Desktop is running"; else echo "  Docker Desktop is stopped"; fi
}

if (( clean )); then
    others=(${(f)"$(live_runs)"})
    for dir in $base/*(N/); do
        if (( ${others[(Ie)${dir:t}]} )); then
            echo "Skipped ${dir:t}, which is still going (pid $(cut -d' ' -f1 $dir/pid))"
        else
            clean_run $dir
        fi
    done
    # Anything left whose run's folder is gone, so whose run isn't going.
    docker_up && for name in ${(f)"$(docker ps -a --filter label=$label --format '{{.Names}}')"}; do
        (( ${others[(Ie)${name#$label-}]} )) || docker rm -f $name >/dev/null
    done
    for udid in ${(f)"$(clones)"}; do
        name=$(xcrun simctl list devices -j | python3 -I -c '
import json, sys
print(next(d["name"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["udid"] == sys.argv[1]))' $udid)
        (( ${others[(Ie)${name#$clone_prefix }]} )) && continue
        xcrun simctl shutdown $udid >/dev/null 2>&1 || true
        xcrun simctl delete $udid
    done
    proxies=(${(f)"$(live_proxies)"})
    for pid in ${(f)"$(pgrep -f "/Tools/fault-proxy.py --listen" || true)"}; do
        (( ${proxies[(Ie)$pid]} )) || kill $pid 2>/dev/null || true
    done
    finish_docker
    leftovers
    exit 0
fi

run=$(date +%Y%m%d-%H%M%S)-$$
dir=$base/$run
mkdir -p $dir
process_id $$ > $dir/pid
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
sockets = [socket.socket() for _ in range(5)]
for s in sockets: s.bind(("127.0.0.1", 0))
for s in sockets: print(s.getsockname()[1])')"})
smb=127.0.0.1:${ports[1]} proxy=127.0.0.1:${ports[2]} control=127.0.0.1:${ports[3]}
card_proxy=127.0.0.1:${ports[4]} card_control=127.0.0.1:${ports[5]}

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

    # A share for imports, a small one that fills up, one that can't be written to, and one for a card.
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
[Card]
  path = /card
  writable = yes
  valid users = test
CONF
adduser -D -H -s /sbin/nologin test
printf 'test\ntest\n' | smbpasswd -a -s test >/dev/null
mkdir -p /share/Camera/2026 /small/Camera /locked/Camera
printf 'mine' > /share/Camera/2026/Mine.JPG
chown -R test /share /small /card
echo ready
exec smbd --foreground --no-process-group --debug-stdout
EOF
    container=$label-$run
    print -r -- $container > $dir/container
    docker run -d --rm --name $container --label $label -p $smb:445 \
        --tmpfs /share:size=1g,mode=0777 --tmpfs /small:size=40m,mode=0777 --tmpfs /locked:size=1m,mode=0777 --tmpfs /card:size=256m,mode=0777 \
        -v $dir/samba.sh:/samba.sh:ro --entrypoint sh $image /samba.sh >/dev/null
    for _ in {1..60}; do docker logs $container 2>&1 | grep -q "smbd version" && break; sleep 0.5; done
    docker logs $container 2>&1 | grep -q "smbd version" || { docker logs $container >&2; exit 1; }

    # The card has a link of its own, so the faults tests put on uploads don't cut the Mac off from the card's image.
    python3 -I $repo/Tools/fault-proxy.py --listen ${proxy#*:} --target ${smb#*:} --control ${control#*:} --container $container > $dir/proxy.log 2>&1 &
    print -r -- $! > $dir/proxy.pid
    python3 -I $repo/Tools/fault-proxy.py --listen ${card_proxy#*:} --target ${smb#*:} --control ${card_control#*:} > $dir/card-proxy.log 2>&1 &
    print -r -- $! > $dir/card-proxy.pid
    for port in ${control#*:} ${card_control#*:}; do
        for _ in {1..20}; do print stats | nc 127.0.0.1 $port >/dev/null 2>&1 && break; sleep 0.25; done
    done
    export TEST_RUNNER_TAKEUP_TEST_FAULTS=$control TEST_RUNNER_TAKEUP_TEST_SMB_PROXY=$proxy
fi

# The mount point can't be written to, so nothing lands in it while its share isn't mounted.
mount_share() {
    mkdir -p $2
    chmod 555 $2
    mount_smbfs -N -o nobrowse${3:+,$3} //test:test@$1 $2
}

failed=0
if wants mac; then
    mount_share $proxy/Photos $dir/mounts/Photos
    mount_share $smb/Small $dir/mounts/Small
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
    if wants ipad; then
        # A card the simulator reads slowly: simulators can't read a share, but can read a disk image's
        # volume, here one whose image is on a share reached through the proxy, uncached.
        mount_share $card_proxy/Card $dir/mounts/Card nodatacache
        hdiutil create -size 200m -fs HFS+ -volname SANDCARD -layout NONE -type SPARSE $dir/mounts/Card/card -quiet
        mkdir -p $dir/mounts/SANDCARD
        hdiutil attach -nobrowse -noautoopen -mountpoint $dir/mounts/SANDCARD $dir/mounts/Card/card.sparseimage -quiet
        export TEST_RUNNER_TAKEUP_TEST_SMB=$smb TEST_RUNNER_TAKEUP_TEST_SLOW_CARD=$dir/mounts/SANDCARD TEST_RUNNER_TAKEUP_TEST_CARD_FAULTS=$card_control
    fi
    Tools/test.sh ipad $suites || failed=1
fi
exit $failed
