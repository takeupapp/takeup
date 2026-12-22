#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Run by Xcode as the apps' last build phase (see project.yml), so every build is stamped the same way,
# whatever started it. Sets the built app's build number to the count of commits behind it, so the Mac,
# iPhone and iPad apps of one commit have the same one, and adds the commit and whether there were changes
# not yet committed, which builds of the same count can differ by.
#
# Shipped builds come from main (Tools/testflight-ios.sh, Tools/release-mac.sh), where every commit's
# count is its own, and only grows while main's history is never rewritten.
set -euo pipefail
plist=$TARGET_BUILD_DIR/$INFOPLIST_PATH
cd $SRCROOT

# A copy of the source without its history, as downloaded from GitHub, keeps the project's build number.
if ! git rev-parse --verify -q HEAD >/dev/null; then
    echo "warning: Not in a git checkout, so the build number is left at $CURRENT_PROJECT_VERSION."
    exit 0
fi
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
    echo "warning: This is a shallow clone, so the build number counts only the commits it has: git fetch --unshallow"
fi
count=$(git rev-list --count HEAD)
commit=$(git rev-parse --short=7 HEAD)
modified=false
[[ -n $(git status --porcelain) ]] && modified=true

set_key() {
    /usr/libexec/PlistBuddy -c "Set :$1 $3" $plist 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" $plist
}
set_key CFBundleVersion string $count
set_key TakeupCommit string $commit
set_key TakeupModified bool $modified
