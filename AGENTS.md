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
