# Changelog

What's new in each version of Takeup, for the people who use it. The format is
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/)'s. Takeup is in beta, and its versions
are 0.x until 1.0.

<!-- When a version ships, rename Unreleased to "## [version] - date" and commit it. The release
     scripts read that section as the release notes, and stop if it isn't there. -->

## [Unreleased]

This will be 0.1.1.

### Added

- An iPhone app, beside the iPad's and the Mac's.
- Your Photos library as a place to import to. Any keeper can also go to Photos on top of your NAS,
  drive or folder, with Keep + Photos.
- Bursts. Shots taken in quick succession are stacked in the grid, and open to pick their keepers.
- Takeup opens on the Mac when a camera card goes in, if you want it to, and the iPad opens its last
  card again when it's back in the reader.
- Pinch to zoom into a photo in full screen on the iPhone and iPad.
- Auto-Advance in full screen, which moves on to the next shot once you've decided one.
- A status screen for each import, from copying to arrival. It always says whether the card can come
  out, and whether everything arrived.
- About shows the build number.

### Changed

- Setup is shorter: seven steps for a NAS, four for a folder.
- A card is finished and ejected as soon as it's imported, without a question.
- Full screen has three buttons: Reject, Keep, and Keep + Photos.
- An upload that can't get through stops and says what to put right, rather than trying forever.
- Shots already in Photos are recognized by what's in them, not by name and size alone.

### Fixed

- The iPhone and iPad app quit when a NAS dropped the connection during an upload.
- A stalled drive froze the iPad.
- An import running in the background on the iPad was reported as failed partway through its upload.
- Some NASes refused the last step of an upload from the iPad.
- A card asked about again offered an erase that did nothing.

## [0.1.0] - 2026-12-08

The first numbered build, of the Mac app only, made to try signing, notarization and updates. It was
never published.

### Added

- Sorting a card before importing: reject shots in the grid or in full screen.
- Importing the keepers to a NAS, a drive or a folder, with every copy read back and checked.
- Recognizing shots that were imported before.
- Erasing the card after an import, off unless you choose it, and only the shots Takeup can prove
  are safe.
- Uploads that carry on later, after the card comes out or the network goes.
- Try with Sample Shots, for seeing how it works without a card.

[Unreleased]: https://github.com/takeupapp/takeup/commits/main
