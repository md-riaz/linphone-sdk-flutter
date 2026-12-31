## 5.5.49-rc.6

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add `setRecordingDirectory`, which gives every call without a recording path of
  its own a new one, also when it is answered from the Android notification.
  `SipCall.recordFilePath` reports it.
- Add `takeEndedCalls`, which returns the last 100 ended calls from memory with
  start time, duration and outcome. `SipCall` has `startedAt` and `duration`.
- Add `displayName` and `registrationExpiry` to `register` and `addAccount`.
- Add `setIncomingCallTimeout` for how long an incoming call rings.
- Add `setCallMicrophoneMuted` and `SipCall.microphoneMuted` for one call.
- Windows: recording paths can hold characters outside the system code page when
  the folder has a short (8.3) name or the app uses the UTF-8 code page. Not yet
  tried on Windows.

## 5.5.49-rc.5

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add several accounts at once: `addAccount`, `removeAccount`, `getAccounts`, and
  `accountId` on calls and events. `register` and `unregister` work as before.
- Add an optional Android foreground service that keeps accounts and calls while
  the app is closed, with incoming and active call notifications. It has not been
  run on a device.
- Add call details (SIP result, outcome, remote hold, transfer state), rejecting
  as busy, statistics of one call and an audio summary of a conference.
- Add codec order, STUN and ICE, microphone gain, ringtone, ringing device on
  desktop, conference microphone mute, WAV playback, User-Agent and registration
  refresh.
- **Migration:** `SipEventKind` has the new value `audioDevices`, so an exhaustive
  `switch` needs a case for it. If your app imports its own class named
  `SipAccount`, add `hide SipAccount` to one of the imports.
- Fix conferences that could lose about half a second of speech when the first
  packets of a stream arrived out of order.
- Fix the crash when dialing on Linux with Flutter 3.50.x. The runner workaround
  is no longer needed.
- iOS, macOS, Linux and Windows: remove the password from memory after
  `unregister()`. The SDK kept a copy until `shutdown()`.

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
