# Contributing

Thanks for wanting to help! Takeup is made by one person in their spare time, so here's what works
best.

## Reporting a problem

Open an issue, and say:

- what you did, what you expected, and what happened instead
- your device and system version, and Takeup's version (Settings → About)
- your NAS's brand and model, or the kind of folder you import to, and your camera

**Please don't attach your activity log or a card report to an issue.** Issues are public, and the
log has the names of your files and folders, and your NAS's address and user name. Email them to
[support@takeupapp.com](mailto:support@takeupapp.com) instead, and mention the issue's number.

Screenshots can show your photos too, so check one before you add it.

If Takeup ever lost a shot or erased one it shouldn't have, please email straight away. For that,
and for anything that could expose a password or tamper with updates, see [SECURITY.md](SECURITY.md).

## Changing the code

Open an issue before a pull request, so we can agree on the change first. Small fixes, such as a
typo or an obvious bug, can go straight to a pull request.

To get going:

- The Xcode project isn't in the repo. Make it with `xcodegen generate` (`brew install xcodegen`),
  and again whenever you add, move or delete a file.
- `Tools/test.sh` runs every test. `Tools/test.sh mac TakeupTests/ImportTests` runs one suite, and
  `ipad` in place of `mac` runs it in the simulator.
- Tests are in `TakeupTests/`, in folders named like the ones in `Shared/`: the tests for
  `Shared/Import/` are in `TakeupTests/Import/` and `TakeupTests/Erase/`.
- The README says how to [try the app safely](README.md#trying-it-safely), without your own cards or NAS.

A pull request should:

- do one thing, and say what changes for someone using the app, with a line for it under Unreleased
  in [CHANGELOG.md](CHANGELOG.md) if they'd notice
- build without warnings, for both Takeup and TakeupPad
- pass `Tools/test.sh`, with tests for what it changes
- never weaken a check before a copy counts as safe, or before anything is erased

GitHub builds both apps and runs the tests on every pull request.

I can't promise to review or merge every pull request, or how soon. Contributions are accepted under
the [Mozilla Public License 2.0](LICENSE), like the rest of the code.
