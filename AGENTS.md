# Agent notes

## Builds and disk space

Every Xcode derived-data folder is 5–9 GB, and agents working in parallel worktrees each make their own, so a new build path in every task fills the disk within days.

- Run tests with `Tools/test.sh` (`mac`, `ipad`, or a test filter). It keeps its caches in `/tmp` and evicts old ones itself.
- To see the import and upload UI in every state, run `Tools/upload-gallery.sh` (`mac`, `ipad`, `iphone` or `all`, then an optional output folder). It writes PNGs and an `index.html` contact sheet to `build/gallery`.
- For any other build, use a script in `Tools/`, or pass `-derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages`. One derived-data folder holds Mac and iPad builds side by side. Don't make up new ones like `build/mac`, `build/padtests` or `/tmp/takeup-dd/…`.
- Use the existing simulators (iPad Pro 11-inch and 13-inch (M5), iPhone 17) rather than creating new ones.
- Put test cards, disk images and other generated media in `build/`, never in `~/Pictures`, `~/Downloads` or the repo. Eject and delete them when you finish.
- Before you finish, delete anything you created outside `build/` and the test script's caches, and say in your summary what you left behind and how big it is.

## Getting a build onto the iPhone or iPad

`Tools/install-ios.sh` needs the device on the Mac's Wi-Fi or cable. When it isn't, as when the owner is away, run `Tools/share-ios.sh` and send them the address it prints: they install from Safari over Tailscale. `Tools/testflight-ios.sh` uploads a Release build to TestFlight instead.

## Imports to real destinations

`Tools/test-destinations.sh [mac] [ipad] [photos]` runs whole imports through the app's own code against an SMB server in a throwaway container (with `Tools/fault-proxy.py` in front of it for dropped, cut and slow links), disk images standing in for drives, and the Photos library of a cloned simulator. Everything is on 127.0.0.1 and in `/tmp/takeup-destinations`, and it's all removed at the end, which prints what's left. It starts Docker Desktop if it has to and stops it again after.

- Run it after changing uploads, erasing or a destination's store. A full run takes about a quarter of an hour; CI doesn't run it.
- `--keep` leaves everything up to look at, and `--clean` removes what a kept or stopped run left. Runs from other checkouts can overlap: `--clean` skips a run that is still going, and Docker Desktop is quit only by the last run to finish, and only if no other container is running.
- The suites are in `TakeupTests/RealDestinations`, and run only with the variables the script sets.
