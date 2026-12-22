# Agent notes

## Builds and disk space

Every Xcode derived-data folder is 5–9 GB, and agents working in parallel worktrees each make their own, so a new build path in every task fills the disk within days.

- Run tests with `Tools/test.sh` (`mac`, `ipad`, or a test filter). It keeps its caches in `/tmp` and evicts old ones itself.
- To see the import and upload UI in every state, run `Tools/upload-gallery.sh` (`mac`, `ipad`, `iphone` or `all`, then an optional output folder). It writes PNGs and an `index.html` contact sheet to `build/gallery`.
- For an announcement's pictures and demo clip, run `Tools/promo.sh` (`iphone` or `ipad`), and `TEST_RUNNER_TAKEUP_PROMO=$PWD/build/promo/mac Tools/test.sh mac PromoShotsTests` for the Mac's. They show the sample shots, and go to `build/promo`; the ones the README shows are in `Design/screenshots`.
- For any other build, use a script in `Tools/`, or pass `-derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages`. One derived-data folder holds Mac and iPad builds side by side. Don't make up new ones like `build/mac`, `build/padtests` or `/tmp/takeup-dd/…`.
- Use the existing simulators (iPad Pro 11-inch and 13-inch (M5), iPhone 17) rather than creating new ones.
- Put test cards, disk images and other generated media in `build/`, never in `~/Pictures`, `~/Downloads` or the repo. Eject and delete them when you finish.
- Before you finish, delete anything you created outside `build/` and the test script's caches, and say in your summary what you left behind and how big it is.

## Getting a build onto the iPhone or iPad

`Tools/install-ios.sh` needs the device on the Mac's Wi-Fi or cable. When it isn't, run `Tools/share-ios.sh` and pass on the address it prints: Safari on the device installs from it over Tailscale. The page stays up until `Tools/share-ios.sh --stop`. `Tools/testflight-ios.sh` uploads a Release build to TestFlight instead.

## Releases

- Never rewrite `main`: no force-push, rebase, amend or squash of a commit that's on it. A build's number is the count of commits behind it (`Tools/stamp-build.sh`), and Sparkle and TestFlight take the higher number for the newer build, so a rewrite that drops commits makes new builds look older than ones already shipped. For the same reason, build from a full clone, not a shallow one. GitHub refuses a force-push to `main`, and its deletion, from everyone.
- A release goes out only after `Tools/test.sh mac`, `Tools/test.sh ipad` and `Tools/test-destinations.sh` pass on the commit. `Tools/release-mac.sh` and `Tools/testflight-ios.sh` check only that the commit is what GitHub's `main` is at and that CI passed for it.
- Both scripts tag the commit `v<version>-<build>` and push that one tag. Never `git push --tags`.
- What's new goes in `CHANGELOG.md`, written for people who use Takeup. The scripts take a version's section as its release notes.

## Imports to real destinations

`Tools/test-destinations.sh [mac] [ipad] [photos]` runs whole imports through the app's own code against an SMB server in a throwaway container (with `Tools/fault-proxy.py` in front of it for dropped, cut and slow links), disk images standing in for drives, and the Photos library of a cloned simulator. Everything is on 127.0.0.1 and in `/tmp/takeup-destinations`, and it's all removed at the end, which prints what's left. It starts Docker Desktop if it has to and stops it again after.

- Run it after changing uploads, erasing or a destination's store. A full run takes about a quarter of an hour; CI doesn't run it.
- `--keep` leaves everything up to look at, and `--clean` removes what a kept or stopped run left. Runs from other checkouts can overlap: `--clean` skips a run that is still going, and Docker Desktop is quit only by the last run to finish, and only if no other container is running.
- The suites are in `TakeupTests/RealDestinations`, and run only with the variables the script sets.
