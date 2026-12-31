## 5.5.49-rc.6

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add the methods, types and capabilities for the recording directory, ended
  calls, account options, the incoming call timeout and per-call mute.
- **Migration:** `register` and `addAccount` have the optional parameters
  `displayName` and `registrationExpiry`, which platform implementations must
  accept.

## 5.5.49-rc.5

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add the methods, types and capabilities for call details, call statistics,
  settings, playback, several accounts and the Android foreground service.
- **Migration:** `rejectCall` has an optional `reason` parameter, which platform
  implementations must accept. `SipEventKind` has the new value `audioDevices`.

## 5.5.49-rc.4

Pre-release candidate pinned to Liblinphone 5.5.49.

- Add the `conferencePresence`, `conferenceRecording` and `conferenceStatistics`
  capabilities with their methods and types.

## 5.5.49-rc.3

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.2.

- Version update to match the coordinated release. No changes in this package.

## 5.5.49-rc.2

Pre-release candidate pinned to Liblinphone 5.5.49. No native code or API changes since rc.1.

- Add homepage, source repository and issue tracker links to the package metadata.
- Rewrite the README to match the current implementation.

## 5.5.49-rc.1

Pre-release candidate pinned to Liblinphone 5.5.49.

- Initial five-platform federated implementation.
