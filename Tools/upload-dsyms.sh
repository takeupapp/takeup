#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Uploads an archive's dSYMs to Sentry, so its error reports show function names and source lines.
# Needs the Sentry CLI, signed in (sentry auth login).
#
#   Tools/upload-dsyms.sh ~/Library/Developer/Xcode/Archives/2026-12-06/Takeup.xcarchive
set -euo pipefail
archive=${1:?Give the path of an .xcarchive}
if [[ ! -d $archive/dSYMs ]]; then
    echo "$archive has no dSYMs folder." >&2
    exit 1
fi
if ! command -v sentry >/dev/null; then
    echo "The Sentry CLI isn't installed: curl -fsSL https://cli.sentry.dev/install | bash" >&2
    exit 1
fi
SENTRY_ORG=keegan-jones SENTRY_PROJECT=takeup sentry debug-files upload $archive/dSYMs --type dsym --wait
