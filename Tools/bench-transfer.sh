#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https:#mozilla.org/MPL/2.0/.

# Times copying between real drives with the app's own FileTransfer code, so ways of copying can be
# compared by measurement. Only ever reads --from; writes to a new folder in --to and removes it.
#
#   Tools/bench-transfer.sh --to /Volumes/CanisterTest [--from /Volumes/CARD/DCIM | --make-on /Volumes/CARD] [--gb 2]
#
# --make-on writes a file of random bytes there to copy, and removes it after.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
binary=$project/build/transfer-bench
mkdir -p $project/build
swiftc -O -swift-version 6 -o $binary $project/Tools/TransferBench/main.swift $project/Shared/Import/FileTransfer.swift $project/Shared/Support/Foundation+Takeup.swift
exec $binary "$@"
