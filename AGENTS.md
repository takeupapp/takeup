# Agent notes

## Builds and disk space

Every Xcode derived-data folder is 5–9 GB, and agents working in parallel worktrees each make their own, so a new build path in every task fills the disk within days.

- Run tests with `Tools/test.sh` (`mac`, `ipad`, or a test filter). It keeps its caches in `/tmp` and evicts old ones itself.
- For any other build, use a script in `Tools/`, or pass `-derivedDataPath build -clonedSourcePackagesDirPath /tmp/takeup-packages`. One derived-data folder holds Mac and iPad builds side by side. Don't make up new ones like `build/mac`, `build/padtests` or `/tmp/takeup-dd/…`.
- Use the existing simulators (iPad Pro 11-inch and 13-inch (M5), iPhone 17) rather than creating new ones.
- Put test cards, disk images and other generated media in `build/`, never in `~/Pictures`, `~/Downloads` or the repo. Eject and delete them when you finish.
- Before you finish, delete anything you created outside `build/` and the test script's caches, and say in your summary what you left behind and how big it is.
