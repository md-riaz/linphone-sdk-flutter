## 5.5.49-rc.5

- Add multi-account support, managed settings, call details and audio summaries.
- Adjust Flutter engine linkage and SDK log formatting on Linux.

## 5.5.49-rc.4

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add conference leave and rejoin, membership snapshots, mixed recording and
  audio statistics.
- Keep a conference when one remote call is left.
- Use the Speex echo canceller for standalone calls on devices without a built-in
  canceller, because the SDK's WebRTC canceller turns itself off for PCMU and
  PCMA. Conferences use WebRTC when it is available.
- Fix successful conference removals that could be reported as failures.
- Refuse to merge two calls to the same remote address, which made the SDK hang
  up one of them.

## 5.5.49-rc.3

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.2.

- Version update to match the coordinated release. No changes in this package.

## 5.5.49-rc.2

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.1.

- Add homepage, source repository and issue tracker links to the package metadata.
- Rewrite the README to match the current implementation.

## 5.5.49-rc.1

Pre-release candidate pinned to Liblinphone 5.5.49.

- Native Linux implementation for one foreground SIP account and audio call.
- Pins Liblinphone 5.5.49 and exposes registration and call state events.
