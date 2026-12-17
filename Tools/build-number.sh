#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Prints the build number for a build, to pass to xcodebuild as CURRENT_PROJECT_VERSION: the date and
# time in UTC as YYYYMMDD.HHMMSS, and never one this Mac has printed before or a lower one, even for
# builds started in the same second from different checkouts.
#
# App Store Connect, Sparkle and Sentry's releases each compare build numbers part by part, so they
# have to rise. UTC, as local time goes back an hour each autumn. Fixed width, so that they sort as text
# too.
#
#   number=$(Tools/build-number.sh)
set -euo pipefail
# Out of /tmp, which a restart empties, as the last number can run ahead of the clock.
state=${XDG_STATE_HOME:-$HOME/.local/state}/takeup
last=$state/build-number
mkdir -p $state
if [[ -z ${TAKEUP_BUILD_NUMBER_LOCKED:-} ]]; then
    TAKEUP_BUILD_NUMBER_LOCKED=1 exec lockf -k $last.lock "$0" "$@"
fi

day=$(date -u +%Y%m%d)
time=$(date -u +%H%M%S)
if [[ -f $last ]]; then
    IFS=. read -r last_day last_time < $last
    if (( day < last_day || (day == last_day && time <= last_time) )); then
        day=$last_day
        time=$(( last_time + 1 ))
    fi
fi
number=$(printf '%s.%06d' $day $time)
print -r -- $number > $last
print -r -- $number
