## 5.5.49-rc.5

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add multi-account management, call details and statistics, and managed settings.
- Add conference audio controls, WAV playback and an opt-in Android foreground service.
- Expand the example and documentation for the new managed APIs.

## 5.5.49-rc.4

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add leaving and rejoining a local conference with membership snapshots
  (`conferencePresence`), mixed conference recording (`conferenceRecording`) and
  audio statistics (`conferenceStatistics`).
- **Behavior change:** a conference stays when one remote call is left. Android,
  iOS, macOS and Linux used to turn it back into a normal call.
- Fix missing software echo cancellation on PCMU and PCMA calls. On
  devices without a built-in canceller, standalone calls now use Speex, and
  conferences use WebRTC when it is available.
- Android: fix finished recordings that were reported as failed.
- Windows: fix a CMake error that stopped the default build, and do not load the
  SDK's AVX2 plugin on processors without AVX2.
- iOS and macOS: fix `createConference`, which always reported failure.
- Refuse to merge two calls to the same remote address, which made the SDK hang
  up one of them.

## 5.5.49-rc.3

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.2.

- Rebuild the example app as a complete softphone with phone and desktop layouts.
  All plugin calls are in one controller that apps can copy.
- Add example tests, a README and screenshots. Keep the lab client for testing
  the managed API.
- Apply the documented Linux dial crash workaround to the example runner.

## 5.5.49-rc.2

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.1.

- Add homepage, source repository and issue tracker links to the package metadata.
- Rewrite the README, softphone guide and API reference to match the implemented
  features, and state what has not been tested on each platform.
- Enclose single-statement conditionals in blocks. No behavior change.

## 5.5.49-rc.1

Pre-release candidate pinned to Liblinphone 5.5.49.

- Initial five-platform federated implementation.
- Add opt-in C bindings and typed Android Java SDK access pinned to 5.5.49.
- Add a common expert SDK opener that preserves each backend's native API.

- Add the capability-gated managed softphone facade: addressed calls, DTMF,
  DND, local conferences, WAV recording, routing, and blind/attended transfer.
- Ship typed call/conference/device IDs, event phase projections, a softphone
  example, and developer/agent documentation.
