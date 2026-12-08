<img src="Design/AppIcon-1024.png" alt="" width="128" height="128">

# Takeup

Takeup sorts the shots on a camera card, copies only the keepers to your NAS, a folder or your
Photos library, checks every copy, and erases the card only when it can prove a shot is safe. It's
free, for iPad and Mac.

- Website, support and privacy policy: [takeupapp.com](https://takeupapp.com)
- Questions and bug reports: [Issues](../../issues), or [support@takeupapp.com](mailto:support@takeupapp.com)
- Tips: [Buy Me a Coffee](https://buymeacoffee.com/keeganjones), or in the iPad app

## Building it

You'll need macOS 26 and Xcode 26, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is made from `project.yml`, so it isn't in the repo.

```sh
xcodegen generate
open Takeup.xcodeproj
```

- **Takeup** is the Mac app, and **TakeupPad** the iPad app.
- To run it on a device, set `DEVELOPMENT_TEAM` in `project.yml` to your own team, and change the
  bundle IDs (`com.keeganjones.…`) to your own. Sharing the NAS through iCloud Keychain needs a paid
  developer account; the rest works without one.
- Debug builds don't send error reports.

## Trying it safely

Takeup copies and erases real files, so there are ways to work on it without touching your own:

- `Tools/sandbox.sh /Volumes/SOMECARD` runs a Debug build with its own data, its own log, a folder
  standing in for the NAS, and a disk-image copy of the card. Nothing else is read or written.
- `Tools/test.sh` runs the unit tests, Mac then iPad, in a throwaway sandbox. The Mac tests run inside
  the app, so run them this way, or with `TAKEUP_SANDBOX` set, never against your real settings.
- **Try with Sample Shots**, on the first screen, opens a card that comes with the app.

## How it's organized

| Folder | What's there |
|---|---|
| `Shared/` | Almost everything: the card, sorting, importing, verifying, erasing, destinations and the views |
| `macOS/`, `iOS/` | What differs: card access, SMB (Finder's mounts on Mac, [AMSMB2](https://github.com/amosavian/AMSMB2) on iPad), background work and a few views |
| `TakeupTests/` | Unit tests for both apps |
| `Tools/` | Scripts for the sandbox, tests and Mac releases |
| `Design/` | The code that draws the icon and the sample shots |

## License

Takeup's code is under the [Mozilla Public License 2.0](LICENSE): you can use and change it, and if
you share a changed copy, its changed files have to stay open under the same license.

The name Takeup and its icon aren't part of that. If you publish your own version, please give it
another name and icon.

Takeup uses AMSMB2 and libsmb2 (LGPL 2.1), Sparkle and Sentry. Their licenses are in
`Shared/Licenses/`, and the app shows them under Acknowledgements.
