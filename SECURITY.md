# Security

Takeup erases camera cards, keeps the password to your NAS, and the Mac app updates itself. A fault
in any of those matters more than an ordinary bug, so please report it privately.

## What counts

- Losing shots: anything that erases or overwrites a file Takeup hasn't proved is safely copied, or
  that makes a bad copy count as a good one.
- Exposing credentials: a NAS password, user name or address leaving the Keychain for somewhere it
  shouldn't be, such as the activity log, an error report or another app.
- Tampering with updates: anything that would let someone else's build be installed through the
  Mac app's update feed or its downloads.
- Anything else that lets a card, a file or a network share make Takeup do what its user didn't ask.

An ordinary bug that loses nothing can go in a public [issue](https://github.com/takeupapp/takeup/issues).

## How to report

- [Report a vulnerability](https://github.com/takeupapp/takeup/security/advisories/new) privately on GitHub, or
- email [support@takeupapp.com](mailto:support@takeupapp.com).

Say what you did and what happened, with Takeup's version (Settings → About) and your system's.
Please don't open a public issue, and give me time to fix it before you write about it.

## What to expect

Takeup is made by one person in their spare time. I read every report and will answer as soon as I
can, usually within a few days, but I can't promise a date for an answer or a fix. Reports of lost
shots come first. I'll tell you what I found, and credit you in the release notes if you'd like.

## Supported versions

Takeup is in beta. Only the latest build of each app gets fixes. The iPhone and iPad app updates
through TestFlight, and the Mac app updates itself.
