#!/bin/zsh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# What Tools/release-mac.sh and Tools/testflight-ios.sh share: the checks before a build may ship,
# its release notes, and the tag and GitHub release that record it. Sourced by them from the project
# folder, not run.
#
# A build's number is the count of commits behind it (Tools/stamp-build.sh), and Sparkle and
# TestFlight both take the higher number for the newer build. So main's history is never rewritten,
# and every shipped build is tagged v<version>-<build>: one tag for the Mac and iOS apps of a commit.
#
# Needs the GitHub CLI, signed in: gh auth login

repo=takeupapp/takeup
remote=origin

fail() { echo "$1" >&2; exit 1 }

# Every build number shipped so far: release tags here and on GitHub, and the Mac appcast.
shipped_builds() {
    {
        git tag --list 'v*'
        git ls-remote --tags --refs $remote 'v*' | sed 's|.*refs/tags/||'
    } | sed -nE 's/^v[0-9.]+-([0-9]+)$/\1/p'
    if [[ -f release/appcast.xml ]]; then
        sed -nE 's|.*<sparkle:version>([0-9]+)</sparkle:version>.*|\1|p' release/appcast.xml
    fi
}

# CHANGELOG.md's section for a version. It's what Sparkle shows before updating, TestFlight's
# What to Test and the GitHub release's notes.
release_notes() {
    awk -v heading="## [$1]" '
        /^## / { on = index($0, heading) == 1; next }
        /^\[[^]]+\]: / { next }
        on' CHANGELOG.md | sed '/./,$!d'
}

# Stops unless HEAD is what GitHub's main is, tested, and numbered above everything shipped.
check_shippable() {
    local changes head version number highest runs tag
    changes=$(git status --porcelain)
    if [[ -n $changes ]]; then
        echo "Commit everything first, as crash reports are read against the tagged commit:" >&2
        echo "$changes" >&2
        exit 1
    fi
    [[ $(git rev-parse --is-shallow-repository) == false ]] \
        || fail "This is a shallow clone, so its count of commits isn't the build number: git fetch --unshallow"

    git fetch --quiet --no-tags $remote main
    head=$(git rev-parse HEAD)
    if [[ $head != $(git rev-parse $remote/main) ]]; then
        echo "Only the commit GitHub's main is at can be shipped. Other branches' build numbers can repeat" >&2
        echo "main's, and a commit not yet pushed hasn't been through CI." >&2
        echo "  HEAD         $(git log -1 --format='%h %s' HEAD | cut -c1-90)" >&2
        echo "  $remote/main  $(git log -1 --format='%h %s' $remote/main | cut -c1-90)" >&2
        exit 1
    fi

    if [[ -n ${TAKEUP_SHIP_UNTESTED_COMMIT:-} ]]; then
        echo "WARNING: TAKEUP_SHIP_UNTESTED_COMMIT is set, so ${head[1,7]} ships without CI having passed." >&2
    else
        runs=$(gh run list --repo $repo --workflow CI --commit $head --json status,conclusion,url \
            --jq '.[] | [.status, .conclusion, .url] | @tsv')
        if ! grep -q $'^completed\tsuccess\t' <<< $runs; then
            echo "CI hasn't passed for ${head[1,7]}, so it can't be shipped. Its runs:" >&2
            echo "${runs:-  none yet}" >&2
            echo "Wait for it (gh run watch), or fix what failed. In an emergency only," >&2
            echo "TAKEUP_SHIP_UNTESTED_COMMIT=1 ships without it." >&2
            exit 1
        fi
    fi

    number=$(git rev-list --count HEAD)
    highest=$(shipped_builds | sort -n | tail -1)
    if (( number < ${highest:-0} )); then
        echo "This would be build $number, and build $highest has shipped. Sparkle and TestFlight would take it" >&2
        echo "for an older build. main has lost commits: its history must never be rewritten." >&2
        exit 1
    fi
    for tag in $(git tag --list "v*-$number"); do
        [[ $(git rev-parse "$tag^{commit}") == $head ]] \
            || fail "$tag is build $number of another commit, so main's history has been rewritten."
    done

    version=$(sed -nE 's/^ *MARKETING_VERSION: *"(.*)"/\1/p' project.yml)
    [[ -n $(release_notes $version) ]] \
        || fail "CHANGELOG.md has nothing under \"## [$version]\". Write what's new there, for people who use Takeup."
}

# The main binary mustn't name a home folder, which a path to a source file compiled into it does,
# and nothing in the app may name this one.
check_no_home_paths() {
    local app=$1 binary=$2 found
    # With a name after it: the app's own code has "/Users/" alone, to keep names out of error reports.
    found=$(strings -a $binary | grep -E '/Users/[^/]+/' || true)
    if [[ -n $found ]]; then
        print -l ${${(f)found}[1,5]} >&2
        fail "The app's binary has ${#${(f)found}} paths in a home folder, those among them."
    fi
    found=$(grep -rlF "$HOME/" $app || true)
    [[ -z $found ]] || fail "These files in the app name $HOME: $found"
}

# Tags HEAD as a build that shipped, and pushes that one tag. Never `git push --tags`: a tag that
# isn't a release's can point at history that isn't public.
tag_release() {
    local tag=v$1-$2 head
    head=$(git rev-parse HEAD) || return 1
    if [[ ! $tag =~ '^v[0-9]+(\.[0-9]+)*-[0-9]+$' ]]; then
        echo "$tag isn't a release's tag." >&2
        return 1
    fi
    if ! git merge-base --is-ancestor $head $remote/main; then
        echo "${head[1,7]} isn't in GitHub's main, so its tag would publish history that isn't there." >&2
        return 1
    fi
    # The other app of this commit may have been shipped, and tagged, from another checkout.
    git fetch --quiet --no-tags $remote "refs/tags/$tag:refs/tags/$tag" 2>/dev/null || true
    if git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
        if [[ $(git rev-parse "$tag^{commit}") != $head ]]; then
            echo "The tag $tag is on another commit." >&2
            return 1
        fi
    else
        git tag --annotate $tag --message "Takeup $1 ($2)" || return 1
    fi
    git push --no-follow-tags $remote "refs/tags/$tag:refs/tags/$tag"
}

# Makes the GitHub release for a tag, as a draft to be published by hand, or adds files to the one
# the other app's script made.
draft_release() {
    local tag=v$1-$2 notes=$3
    shift 3
    if gh release view $tag --repo $repo >/dev/null 2>&1; then
        if (( $# )); then gh release upload $tag "$@" --repo $repo || return 1; fi
        echo "The GitHub release for $tag is already there: gh release view $tag --web"
    else
        gh release create $tag "$@" --repo $repo --draft --verify-tag --title "Takeup $1" --notes-file $notes || return 1
        echo "That's a draft: publish it there once the build is out."
    fi
}

record_release() {
    if ! tag_release $1 $2 || ! draft_release "$@"; then
        echo >&2
        echo "Takeup $1 ($2) is built and shipped, but isn't tagged or has no GitHub release. Put right" >&2
        echo "what's said above and do the rest by hand:" >&2
        echo "  git tag --annotate v$1-$2 --message \"Takeup $1 ($2)\" $(git rev-parse --short HEAD)" >&2
        echo "  git push --no-follow-tags $remote refs/tags/v$1-$2" >&2
        echo "  gh release create v$1-$2 ${@[4,-1]} --repo $repo --draft --verify-tag --title \"Takeup $1\" --notes-file $3" >&2
        return 1
    fi
}
