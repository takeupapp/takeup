<img src="Design/AppIcon-1024.png" alt="" width="128" height="128">

# Takeup

Takeup sorts the shots on a camera card, copies only the keepers to your NAS, a drive, a folder
(iCloud Drive and Dropbox included) or your Photos library, checks every copy, and erases the card only when it can prove a shot is safe. It's
free, for iPhone, iPad and Mac.

**Takeup is in beta.** It copies and erases real files, and it hasn't yet met many cameras, cards
and NASes. So while it is:

- Keep your usual backup going.
- Erasing is off until you choose it. Leave it off at first.
- Start with a card whose shots are already safe somewhere else.
- If something goes wrong, open an [issue](../../issues/new/choose). If a shot was lost, or erased
  when it shouldn't have been, email [support@takeupapp.com](mailto:support@takeupapp.com) instead.
  Those reports come first.

<p>
  <img src="Design/screenshots/iphone-grid.jpg" width="24%" alt="Takeup on iPhone: a camera card's shots in a grid, three of them rejected and dimmed, with an Import button above.">
  <img src="Design/screenshots/iphone-full-screen.jpg" width="24%" alt="A shot full screen on iPhone, with Reject and Keep buttons under a strip of the shots either side of it.">
  <img src="Design/screenshots/iphone-plan.jpg" width="24%" alt="The plan before an import on iPhone: 24 shots going to a folder on the NAS, 3 rejects set aside, and the card to be erased after upload.">
  <img src="Design/screenshots/iphone-safe-to-remove.jpg" width="24%" alt="After the import on iPhone: the card is safe to remove, with its shots copied, uploaded and checked, and the card erased.">
</p>
<p>
  <img src="Design/screenshots/ipad-grid.jpg" width="49%" alt="Takeup on iPad: the card's shots in rows, three rejected, with counts of keepers and rejects in the toolbar.">
  <img src="Design/screenshots/mac-full-screen.webp" width="49%" alt="Takeup on the Mac: a shot at full size in the window, over a strip of the card's shots, with Reject and Keep and their keys X and C.">
</p>

- Website, support and privacy policy: [takeupapp.com](https://takeupapp.com)
- Questions and bug reports: [Issues](../../issues), or [support@takeupapp.com](mailto:support@takeupapp.com)
- Security problems, and anything that lost a shot: see [SECURITY.md](SECURITY.md)
- What's new in each version: [CHANGELOG.md](CHANGELOG.md)
- Tips: [Buy Me a Coffee](https://buymeacoffee.com/keeganjones), or in the iPhone and iPad app

## Get the beta

| | Needs | How to get it |
|---|---|---|
| iPhone and iPad | iOS 26 or iPadOS 26, and a card reader | Through TestFlight. Coming soon. |
| Mac | macOS 26, and a card slot or a card reader | A download that then updates itself. Coming soon. |

<!-- LAUNCH: replace the first "Coming soon." with the public TestFlight link. -->
<!-- LAUNCH: replace the second "Coming soon." with the download link, once Tools/publish-mac.sh has published a release. -->

Without a card, **Try with Sample Shots** on the first screen shows how it works.

## Building it

You'll need macOS 26 or later and Xcode 27, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is made from `project.yml`, so it isn't in the repo.

```sh
xcodegen generate
open Takeup.xcodeproj
```

- **Takeup** is the Mac app, and **TakeupPad** the iPad and iPhone app.
- To run it on a device, set `DEVELOPMENT_TEAM` in `project.yml` to your own team, and change the
  bundle IDs (`com.keeganjones.…`) to your own.
- With a free developer account, the iPhone and iPad app won't sign as it is. It asks for Access
  Wi-Fi Information (`iOS/Takeup.entitlements`), which
  [Apple gives only to paid accounts](https://developer.apple.com/help/account/reference/supported-capabilities-ios).
  Take the `CODE_SIGN_ENTITLEMENTS` line out of `TakeupPad` in `project.yml` to build without it.
  Takeup then can't tell which Wi-Fi network it's on, so it tries a NAS's home address before its
  away address everywhere.
- The Mac app's Debug build asks for nothing an account has to grant. Its other builds add Keychain
  Sharing (`macOS/Takeup-Sync.entitlements`), to share the NAS between your devices through iCloud
  Keychain, which
  [Apple's list](https://developer.apple.com/help/account/reference/supported-capabilities-macos)
  has open to free accounts too.
- Debug builds don't send error reports.
- A build's number is the count of commits behind it, so the Mac, iPhone and iPad apps of one commit
  share it. About shows it with the commit, and "modified" if there were uncommitted changes.

## Trying it safely

Takeup copies and erases real files, so there are ways to work on it without touching your own:

- `Tools/sandbox.sh /Volumes/SOMECARD` builds and runs a Debug build with its own data, its own log,
  a folder standing in for the NAS, and a disk-image copy of the card. Nothing else is read or
  written. Without a camera card, `Tools/sandbox.sh "Sample Shots"` uses the shots in the repo.
- `Tools/ios-sandbox.sh` does the same for the iOS app in the iPad simulator, or the iPhone's with
  `iphone` first.
- `Tools/test.sh` runs the unit tests, Mac then iPad, in a throwaway sandbox. `Tools/test.sh mac`
  (or `ipad`, or `iphone`) runs one, and a test's name after it runs only that. The Mac tests run
  inside the app, so run them this way, or with `TAKEUP_SANDBOX` set, never against your real
  settings. Every pull request, and every change to `main`, gets the same tests and a Release build
  of both apps from [GitHub Actions](.github/workflows/ci.yml).
- `Tools/test-destinations.sh` runs whole imports against real destinations on your Mac: an SMB
  server in a throwaway Docker container, with dropped, cut and slow connections, disk images
  standing in for drives, and a cloned simulator's Photos library. It takes about a quarter of an
  hour, everything is on 127.0.0.1, and it removes all it made when it ends.
- `Tools/upload-gallery.sh` takes a picture of every state of the import and upload screens, on the
  Mac, iPad and iPhone, and makes a contact sheet of them in `build/gallery`.
- **Try with Sample Shots**, on the first screen, opens a card that comes with the app.

## How it's organized

| Folder | What's there |
|---|---|
| `Shared/` | Almost everything, for both apps: |
| `Shared/Card/` | Reading a card: scanning it, shot details, thumbnails |
| `Shared/Session/` | A card while it's open: sorting, bursts, undo, and the app's state |
| `Shared/Import/` | Copying, verifying and erasing: what decides a shot is safe |
| `Shared/Destinations/`, `Shared/NAS/`, `Shared/Photos/` | Where shots go: a drive or folder (and which cloud service syncs it), a NAS (its settings, passwords and sharing between devices) or the Photos library |
| `Shared/TestMode/` | Test Mode, and the made-up cards and faults it tries imports with. Not in Release builds |
| `Shared/Views/` | The grid, full screen, importing, onboarding and Settings |
| `Shared/Support/` | The log, the sandbox, and helpers |
| `macOS/`, `iOS/` | What differs: card access, SMB (Finder's mounts on Mac, [AMSMB2](https://github.com/amosavian/AMSMB2) on iPad and iPhone), background work and a few views |
| `TakeupTests/` | Unit tests for both apps, in folders named like `Shared/`'s |
| `TakeupPadUITests/` | A driver for trying the iOS app in the simulator (`Tools/ios-sandbox.sh`), accessibility tests, and a bench for full screen's transitions |
| `Sample Shots/` | The card that comes with the app |
| `Tools/` | Scripts for the sandboxes, tests, benchmarks, installing on your own devices, TestFlight and Mac releases |
| `Design/` | The code that draws the icon and the sample shots |

## License

Takeup's code is under the [Mozilla Public License 2.0](LICENSE): you can use and change it, and if
you share a changed copy, its changed files have to stay open under the same license.

The name Takeup and its icon aren't part of that. If you publish your own version, please give it
another name and icon.

Takeup uses AMSMB2 and libsmb2 (LGPL 2.1), Sparkle and Sentry. Their licenses are in
`Shared/Licenses/`, and the app shows them under Acknowledgements.
