## 5.5.49-rc.6

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add `setRecordingDirectory`, which arms every call without a recording path of
  its own, also from the Answer button of the notification.
- Add `takeEndedCalls` and the start time and duration of calls.
- Add a display name and a registration expiry for accounts.
- Add `setIncomingCallTimeout` and `setCallMicrophoneMuted`.
- Calls that end while no Flutter engine is attached are kept for the next one
  when the foreground service runs.

## 5.5.49-rc.5

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add call details, call statistics, codec order, STUN and ICE, microphone gain,
  ringtone, conference microphone mute, conference audio summary, WAV
  playback, User-Agent and registration refresh.
- Add several accounts at once.
- Add an optional foreground service, `LinphoneCallService`, with incoming and
  active call notifications. The app declares it. It has not been run on a device.
- Fix conferences that could lose about half a second of speech when the first
  packets of a stream arrived out of order.

## 5.5.49-rc.4

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add conference leave and rejoin, membership snapshots, mixed recording and
  audio statistics.
- Keep a conference when one remote call is left.
- Use the Speex echo canceller for standalone calls on devices without a built-in
  canceller, because the SDK's WebRTC canceller turns itself off for PCMU and
  PCMA. Conferences use WebRTC when it is available.
- Fix finished recordings that were reported as failed.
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

- Android implementation for foreground SIP registration and one audio call.
- Pinned the official Liblinphone Android SDK to 5.5.49.
