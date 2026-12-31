# linphone_sdk_flutter_platform_interface

Common platform interface for
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Apps should
depend on `linphone_sdk_flutter`; this package is for authors of platform
adapters.

**Status:** release candidate, versioned together with the other packages.

## Implementing an adapter

Extend `LinphonePlatform` and set `LinphonePlatform.instance`, or handle the two
channels that the default `MethodChannelLinphone` uses:

| Channel | Name |
|---|---|
| Methods | `linphone_sdk_flutter/methods` |
| Events | `linphone_sdk_flutter/events` |

- **Methods:** most return `null` once the SDK accepts the command; SIP outcomes
  arrive as events. Those that return a value have a type other than
  `Future<void>` in `LinphonePlatform`.
- **Ended calls:** keep a call for `takeEndedCalls` before sending its `End` or
  `Error` event, and return a list, never `null`.
- **Conference presence:** `leaveConference` and `rejoinConference` take
  `conferenceId`. `getConference` returns `null` or a snapshot map with `id`,
  `state`, `joined` (bool) and `callIds`.
- **Conference recording:** `startConferenceRecording` takes `conferenceId`
  and `filePath`; `stopConferenceRecording` takes `conferenceId`. Both return
  `null`. Their events use kind `recording` with state `Started`, `Stopped` or
  `Failed`, carry `conferenceId` and no `callId`. A new listener gets `Started`
  again while recording is active. Send `Stopped` only for a finalized file
  with audio, and finalize once before the mixer goes away.
- **Conference statistics:** `getConferenceStatistics` takes `conferenceId` and
  returns a map with `conferenceId`, `joined`, `echoCancellationEnabled`,
  `echoCancellerFilter`, `inputRoute`, `outputRoute` and `legs`, one map per
  attached call with `callId` and the fields of `SipCallStatistics`. Omit or
  send `null` for anything not measured; never send 0 in its place. Send device
  types, not device names or IDs.
- **Events:** a map with `kind` (`registration`, `call`, `conference` or
  `recording`) and `state`, a native state name. Optional keys are `callId`,
  `conferenceId`, `remoteUri`, `remoteDisplayName` and, on conference events,
  `conference` (the snapshot map above). Adapters with `conferencePresence`
  also send a conference event with an unchanged state when only the membership
  or `joined` changes.
- **Capabilities:** report only the groups that the adapter fully implements.
  An adapter without `getManagedCapabilities` is treated as having none.
- **Threading:** run SDK operations on the thread that owns the Core.
- **Privacy:** never include credentials in events or errors.

The [managed contract](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter/doc/managed-contract.json)
lists the operations and arguments in each capability group.

## License

[AGPL-3.0-only](LICENSE). Liblinphone has separate terms; see
[third-party notices](THIRD_PARTY_NOTICES.md).
