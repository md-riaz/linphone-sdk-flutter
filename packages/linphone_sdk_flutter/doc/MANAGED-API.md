# Managed API reference

`LinphoneSdk` is the typed Dart API for SIP audio calls. It is the same on every
supported platform. Import only:

```dart
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
```

Use the [softphone guide](SOFTPHONE.md) for an end-to-end sequence. The API
identifies each account, live call and local conference by its own ID. The native adapters own Core iteration,
SDK references and media callbacks. Don't use expert SDK bindings to drive
the same managed session.

## Capability detection and evidence

`getManagedCapabilities()` returns a `Future<Set<SipCapability>>`. Show a
control only when the matching capability is present, then still validate
the relevant call or device state. The returned capability means the adapter
advertises the contract; it does **not** mean a hardware/media test passed.
All five adapters report every capability in the table, except that iOS and
Android do not report `ringerDevice` and only Android reports
`foregroundService`. `5.5.49-rc.3` and earlier releases do not
have `conferencePresence`, `conferenceRecording` or `conferenceStatistics`, and
`5.5.49-rc.4` and earlier do not have those from `callDetails` on.
`5.5.49-rc.5` and earlier do not have `recordingDirectory`, `endedCalls`,
`accountOptions`, `incomingCallTimeout` or `callMicrophone`.
`5.5.49-rc.6` and earlier do not have those from `audioLevels` on, and of these
`audioFaults` is reported on Windows only. An adapter that
supports only basic calling may report an empty set. A missing capability must
not be silently treated as a successful unused operation.

| Capability | Advertised operation group |
|---|---|
| `SipCapability.multiCall` | Stable live call IDs, call list, dial/answer, reject, hang-up, hold/resume and DTMF addressed by ID |
| `SipCapability.recording` | Prepare a unique per-call destination, then explicitly start/stop call recording |
| `SipCapability.doNotDisturb` | Decline new inbound calls without ending current calls |
| `SipCapability.conference` | Create a local conference from existing calls; add, remove and end |
| `SipCapability.conferencePresence` | Leave and rejoin the local conference; read a membership snapshot |
| `SipCapability.conferenceRecording` | Start and stop one WAV recording of the local conference mix |
| `SipCapability.conferenceStatistics` | Read audio statistics of the local conference and its calls on request |
| `SipCapability.audioDevices` | List input/output-capable native devices and apply supported selections |
| `SipCapability.transfer` | Request blind transfer to a SIP URI or attended transfer to another live call |
| `SipCapability.callDetails` | SIP result, outcome, remote hold, transfer state and audio devices of a call; reject as busy; device list events |
| `SipCapability.callStatistics` | Read audio statistics of one call on request |
| `SipCapability.audioCodecs` | List, order and disable audio codecs |
| `SipCapability.natPolicy` | Use STUN and ICE |
| `SipCapability.microphoneGain` | Set the software microphone gain |
| `SipCapability.ringtone` | Choose the sound for incoming calls |
| `SipCapability.ringerDevice` | Ring on a separate output device; desktop only |
| `SipCapability.conferenceMicrophone` | Mute the local microphone in the conference mix |
| `SipCapability.conferenceAudioSummary` | Read the worst values and audio faults of a whole conference |
| `SipCapability.playback` | Play a local WAV file while there is no call |
| `SipCapability.userAgent` | Set the SIP User-Agent header |
| `SipCapability.registrationRefresh` | Send REGISTER again on request |
| `SipCapability.multipleAccounts` | Add, list and remove accounts; choose one for a call |
| `SipCapability.foregroundService` | Keep accounts and calls in an Android foreground service, with call notifications |
| `SipCapability.recordingDirectory` | Arm every dialed or answered call with a recording path in one directory |
| `SipCapability.endedCalls` | Take the calls that have ended; start time and duration of calls |
| `SipCapability.accountOptions` | Display name and registration expiry of an account |
| `SipCapability.incomingCallTimeout` | Choose how long an incoming call rings |
| `SipCapability.callMicrophone` | Mute the local microphone for one call |
| `SipCapability.audioLevels` | Levels, current quality and media encryption in call statistics |
| `SipCapability.audioFaults` | Events for an audio device that cannot be opened or started; Windows only |
| `SipCapability.logs` | SDK log entries on request |
| `SipCapability.mediaEncryption` | SRTP or DTLS-SRTP for new calls |
| `SipCapability.turn` | A TURN server for ICE |
| `SipCapability.accountRouting` | Outbound proxy and extra REGISTER headers |
| `SipCapability.callHeaders` | Extra INVITE headers; read headers of the remote party |
| `SipCapability.audioProcessing` | Echo cancellation, noise suppression, automatic gain, speaker gain |
| `SipCapability.callSpeaker` | Do not play one call on this device |
| `SipCapability.dtmfMode` | Send DTMF as RFC 4733 events or SIP INFO |
| `SipCapability.tlsPolicy` | Own root certificates; server verification |
| `SipCapability.callAudioDevices` | Choose the audio devices of one call |

Check the running capability set rather than hard-coding a desktop/mobile
allowlist. SDK symbol presence, an adapter build, a smoke start, real SIP
signalling and verified two-way audio are different levels of evidence.
See the
[validation status](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/VALIDATION.md)
for what has been tested on each platform.

## Lifecycle and events

`register` takes named `identity`, `registrar`, `username`, `password` and
optional `transport` parameters; TLS is the default signalling transport.
`unregister()` requests that the account stop registering. `shutdown()`
stops the managed Core and invalidates its live call/conference IDs.
`requestMicrophonePermission()` returns the host adapter's permission result.
`setMicrophoneMuted(bool)` mutes the local microphone; call it while a call is
live, because most adapters reject it otherwise. On Linux it affects the current
call only; on the other platforms it affects the whole Core. To mute one chosen
call, see [muting one call](#muting-one-call).

Subscribe to the `events` stream before invoking registration or call
commands. A successful future reports local processing/request acceptance
unless the method documents a stronger result. It does not prove that a
registrar accepted credentials, a peer answered, a conference leg joined,
or media is audible.

`SipEvent` carries a typed `kind` (`registration`, `call`, `conference`,
`recording`, `audioDevices` or `audioFault`), the native `state` name, optional `callId` and `conferenceId`
values, and optional `remoteUri` (`Uri`) or `remoteDisplayName` for UI.
Conference events also carry a `SipConference` snapshot in
`SipEvent.conference` when the adapter reports `conferencePresence`. A call
recording event carries `callId`; a conference recording event carries
`conferenceId` and no `callId`. The
getters `registrationPhase`, `callPhase`, `conferencePhase` and
`recordingPhase` map the native state to a typed phase; each is null for other
event kinds. Treat remote identity as untrusted display data and always use
typed IDs to target operations.
Use the typed phase when available and keep a safe UI fallback for future
SDK states. Registration reports states such as `Ok` or `Failed`;
`IncomingReceived` is not an answered call; `StreamsRunning` means native
media setup, not a guarantee of two-way sound. Conference and recording
events are adapter-specific evidence until the device tests confirm them.
An adapter also emits a conference event with an unchanged state (usually
`Created`) when only the membership or `joined` changes, so treat repeated
active events as updates.
Use a fresh `getCalls()` snapshot to reconcile the current live-call UI
after resume or an ambiguous transition. Do not store transient IDs as
persistent recording or history identifiers.

With `callDetails`, call events and `getCalls()` rows carry `SipCallDetails`, and
registration events carry a `SipResult` in `SipEvent.result`. A call event is
also sent when only the transfer state or the audio device changes, so a repeated
state is an update, not a new transition. An `audioDevices` event says that the
device list changed; read it again.

| Field | Meaning |
|---|---|
| `details.remoteHeld` | The remote side holds the call |
| `details.transferState` | Native state of a transfer requested on this call |
| `details.outcome` | How an ended call ended: completed, missed, declined, answered or declined elsewhere, and so on |
| `details.result`, `result` | Last SIP status code, native reason name, Retry-After and `message`. It can be a success, so check the phase first |
| `details.inputDeviceId`, `details.outputDeviceId` | Audio devices in use |

`SipResult.message` (not in `5.5.49-rc.6` or earlier) is the reason phrase of the
last SIP answer, for calls, registrations and ended calls. It is text from the
server: show it as untrusted data and do not build logic on it. It is null when
there is none.

## Operations

Account IDs, call IDs, conference IDs and audio device IDs are distinct opaque
types: `SipAccountId`, `SipCallId`, `SipConferenceId` and `SipAudioDeviceId`. Keep the
values returned by the managed facade and pass them directly to the next
operation; do not use a URI or convert an ID to a string to target a call.
They are meaningful only until the corresponding object or Core ends.
Destination addresses for ID-based calls are `Uri`s. DTMF uses
`SipDtmfTone` values. Recording uses a `SipRecordingPath` for an absolute
`.wav` destination.

| Method | Meaning |
|---|---|
| `getCalls()` → `Future<List<SipCall>>` | Current live calls; each has a `SipCallId`, native state, typed phase and direction. Optional remote identity and conference ID depend on adapter data. Not a call-history API. |
| `dialCall(Uri uri, {SipRecordingPath? recordFilePath, SipAccountId? accountId})` → `Future<SipCallId>` | Start an outgoing audio call and return its ID. Optional recording path preparation does not auto-record. With several accounts, `accountId` is required. |
| `answerCall(SipCallId callId, {SipRecordingPath? recordFilePath})` | Answer that incoming call, optionally preparing its recording destination before media. |
| `rejectCall(callId, {reason})`, `hangUpCall(callId)` | Decline an incoming call, as `declined` or `busy`, or end the selected call. They are not interchangeable UI labels. |
| `holdCall(callId)`, `resumeCall(callId)` | Request a change on that call; wait for state events. |
| `sendDtmf(SipCallId callId, SipDtmfTone tone)` | One tone per call: `digit0` through `digit9`, `a` through `d`, `star` or `pound`. |
| `transferCall(SipCallId callId, Uri uri)` | Request a blind transfer to a SIP destination. Its future does not prove remote acceptance. |
| `transferCallToCall(SipCallId callId, SipCallId targetCallId)` | Request an attended transfer to a distinct, existing consultation call. |
| `getAudioDevices()` | List device IDs, names and input/output capabilities from the current adapter. |
| `setAudioDevices({SipAudioDeviceId? inputId, SipAudioDeviceId? outputId, SipCallId? callId})` | Apply selected native routes, leaving an unspecified side unchanged. With `callId`, see [audio devices of one call](#audio-devices-of-one-call). |
| `setDoNotDisturb(enabled)` | Toggle managed inbound declining. Does not change OS DND or PBX state. |
| `startRecording(SipCallId callId, SipRecordingPath filePath)` | Start recording after media is available. Use the same writable path prepared on this call and never overwrite an existing file. |
| `stopRecording(callId)` → `Future<void>` | Request recording stop; confirm the final file with app storage/playback code. |
| `createConference(List<SipCallId> callIds)` → `Future<SipConferenceId>` | Create a local conference from at least two eligible, distinct call IDs. |
| `addConferenceCall(conferenceId, callId)`, `removeConferenceCall(conferenceId, callId)` | Change membership of an existing local conference. Removing does not hang up: that call becomes a standalone held call. Adding also tries to rejoin a user who has left; it can succeed without that when another call holds the audio, so check `joined`. Reconcile affected call states after the request. |
| `endConference(conferenceId)` | Terminate the local conference and hang up every call in it. Confirm subsequent call/conference events before clearing the UI. |
| `leaveConference(conferenceId)` | Take the local microphone and speaker out of the mix. Remote calls stay connected and hear each other; none is held or ended. |
| `rejoinConference(conferenceId)` | Put the local user back into the mix. A running standalone call is held first. |
| `getConference()` → `Future<SipConference?>` | The current local conference, or null when there is none. `SipConference` has `id`, native `state`, `phase`, `joined` and `callIds`. |
| `startConferenceRecording(SipConferenceId conferenceId, SipRecordingPath filePath)` | Record the conference mix to a new WAV file. The conference must be active. |
| `stopConferenceRecording(conferenceId)` | Stop and finalize the file. The file is complete only after the `Stopped` event. |
| `getConferenceStatistics(SipConferenceId conferenceId)` → `Future<SipConferenceStatistics>` | One snapshot of the conference audio. No events are sent. |
| `setCallMicrophoneMuted(SipCallId callId, bool muted)` | Mute the local microphone for one call. See [muting one call](#muting-one-call). |
| `takeEndedCalls()` → `Future<List<SipEndedCall>>` | See [ended calls](#ended-calls). |

The compatibility calls `dial(uri)`, `answer()` and `hangUp()` remain for a
single-call client. To build a multi-call UI, consistently use the ID-based
methods rather than invoking compatibility calls to pick an implicit leg.

## Settings and information

These need the matching capability from the table above.

| Method | Meaning |
|---|---|
| `getCallStatistics(callId)` → `Future<SipCallStatistics>` | One snapshot of a call's audio, with the fields described under conference statistics |
| `getAudioCodecs()`, `setAudioCodecs(List<SipAudioCodecId>)` | List codecs in priority order; enable exactly the given ones in that order for new calls. IDs such as `opus/48000/2` can be stored |
| `setNatPolicy({stunServer, iceEnabled, turnServer})` | Replace the STUN, TURN and ICE settings for new calls. No server is built in. See [TURN](#turn) |
| `setMicrophoneGain(double decibels)` | Software gain; 0 changes nothing. SDK 5.5.49 applies it more strongly than usual: -6 leaves a quarter of the amplitude, not half |
| `setRingtone(String? filePath)` | 16-bit PCM WAV file for incoming calls; null restores the default |
| `setRingerDevice(SipAudioDeviceId)` | Output device for ringing only |
| `setConferenceMicrophoneMuted(conferenceId, muted)` | Mute only the local user in the mix. The state is in `SipConference.microphoneMuted` |
| `getConferenceAudioSummary()` → `Future<SipConferenceAudioSummary?>` | See [conference audio summary](#conference-audio-summary) |
| `startPlayback(filePath, {start, end})`, `stopPlayback()`, `isPlaybackActive()` | Play a 16-bit PCM WAV file or a part of it. Fails during a call; a new call stops it. No events are sent |
| `setUserAgent(name, version)` | Set it before `register` |
| `refreshRegistration({accountId})` | Register one account or all of them again, for example after a network change. Fails when there is no account |
| `setRecordingDirectory(String? directoryPath)` | See [recording directory](#recording-directory); null turns it off |
| `setIncomingCallTimeout(Duration timeout)` | See [incoming call timeout](#incoming-call-timeout) |

The settings start the native Core when needed, so you can apply them before
`register`. They last until `shutdown()` and are never written to disk: store the
user's choice in your app and apply it again in each session.

The sections from here to [recording directory](#recording-directory) describe
operations that `5.5.49-rc.6` and earlier do not have.

## Speakers in a conference

Where the adapter can tell, a `SipConference` has `speakingCallIds`, the remote
calls that are speaking now, and `localSpeaking`, which is false after leaving or
while muted. Both are judged from audio levels, arrive with conference events
(a repeated active state is an update) and are null where unavailable.

## Levels and call quality

With `SipCapability.audioLevels`, `SipCallStatistics` also has
`receivedLevelDb` and `sentLevelDb` in dBm0, `quality` (the SDK's rating of the
call at this moment, 0 to 5) and `mediaEncryption`, what the running call really
uses. Each is null without a value. This applies to `getCallStatistics` and to
the legs of the conference statistics.

## Audio faults

With `SipCapability.audioFaults` (Windows only), an event of kind `audioFault`
says that the microphone or speaker could not be opened or started, while the
SDK carries on with silence. `SipEvent.audioFault` has the `direction` and, when
known, the Windows error `code`, such as `0x8889000A`. At most one event per
direction is sent in 30 seconds.

## Logs

With `SipCapability.logs`, `setLogLevel` turns SDK logs on and `logs` delivers
them; they never appear in `events`. Listen to `logs` before you turn them on:
entries that arrive while only `events` is listened to are lost.

```dart
final subscription = sip.logs.listen((entry) => keepInMemory(entry));
await sip.setLogLevel(SipLogLevel.warning);
// Later:
await sip.setLogLevel(null); // Off, the default.
```

A `SipLogEntry` has `level`, `domain`, `message` and the UTC `time`. The adapter
keeps at most the newest 1000 entries that are waiting and reports how many it
dropped. **With `info` or `debug` the text holds SIP messages: phone numbers,
addresses and authentication digests.** `Authorization` and
`Proxy-Authorization` values and the keys in SDP are removed, which does
not make the rest safe to publish. The plugin stores nothing; ask the user before
sharing logs.

## Media encryption

```dart
await sip.setMediaEncryption(SipMediaEncryption.srtp, mandatory: true);
```

It applies to new calls. Choose `none`, `srtp` or `dtlsSrtp`. With `mandatory`,
a call that cannot be encrypted that way fails. SDES keys (`srtp`) are only as
private as the signalling, so use TLS. `zrtp` cannot be chosen: without comparing
its short authentication string, which this API does not offer, it does not prove
who the other side is. An encryption that the SDK was built without fails with
`UNSUPPORTED`. With `dtlsSrtp` the SDK writes a self-signed certificate and its private
key into the app's data folder; it is the device's own key, not a login.

## TURN

```dart
await sip.setNatPolicy(
  iceEnabled: true,
  turnServer: SipTurnServer(
    host: 'turn.example.com',
    username: turnUser,
    password: turnPassword,
    transport: SipTurnTransport.udp, // port defaults to 3478
  ),
);
```

A TURN server needs `SipCapability.turn` and `iceEnabled`. The SDK has one
setting for the STUN and TURN server, so `stunServer` cannot be given as well;
the TURN server also answers the STUN requests. The password stays in memory and
is removed when the policy is replaced or at `shutdown()`.

## Account routing

With `SipCapability.accountRouting`, `register` and `addAccount` take an
`outboundProxy` (`sip:` or `sips:` URI), the route of the account, and `headers`
for its REGISTER. The proxy takes the registrar's place: REGISTER and calls go
to it, the REGISTER names the identity's domain, and `registrar` is not sent
anywhere. A proxy without `;transport=` takes the account's transport. A TLS
account refuses a proxy that is not reached over TLS, and `sips:` needs a TLS
account.

## Call headers

With `SipCapability.callHeaders`, `dialCall(uri, headers: {...})` adds headers to
the INVITE, and `getCallHeader(callId, name)` reads one from the latest SIP
message of the remote party that the SDK keeps. Read a header of the INVITE or
answer when the call arrives or connects: a later message, such as a re-INVITE
for hold or a session refresh, replaces it. Not every header is exposed by the
SDK. The value comes from the other side and is untrusted.

Header names, here and in `register`, are RFC 3261 tokens, and values cannot hold
CR, LF or NUL. The headers that the SIP stack owns are refused, also in their
short forms: From, To, Via, Contact, Call-ID, CSeq, Route, Record-Route,
Max-Forwards, Authorization, Proxy-Authorization, Content-Length, Content-Type,
Expires, Allow, Supported and Require.

## Audio processing and speaker gain

`setAudioProcessing` turns `echoCancellation`, `noiseSuppression` and
`automaticGain` on or off for new calls; a value that is left out stays as it was.
Enabling a filter that the platform's SDK lacks fails with `UNSUPPORTED`.
`setSpeakerGain(decibels)` is the software gain of the received audio. It is
stronger than the number says: on Linux and in the Apple adapter tests, -6 left
a fifth to a third of the amplitude. It also
changes what a call recording holds of the other side.

## Muting the speaker for one call

`setCallSpeakerMuted(callId, true)` stops playing that call on this device; the
other side still hears you, and `SipCall.speakerMuted` reports it. **A recording
of the call loses the other side's voice while it is muted**, because the SDK
mutes before the recorder. The conference and hold rules are those of
[muting one call](#muting-one-call).

## DTMF mode

`setDtmfMode` chooses how `sendDtmf` sends digits: `rfc4733` (the SDK's default)
or `sipInfo`.

## TLS verification

Server certificates and names are verified by default.
`setTlsPolicy(rootCertificatesPath: path)` replaces the built-in root
certificates with those of an existing PEM file, for a server with its own CA;
calling it without a path restores the default roots. `verifyServer: false` turns
off certificate and name checks, so **anyone in the network can read the login**.
Use that only for tests. The policy applies to new connections: set it before
`register`. To apply it to a registration that is already connected, call
`shutdown()`, set the policy and register again.

## Audio devices of one call

With `SipCapability.callAudioDevices`, `setAudioDevices(callId: id, ...)` changes
only that call; later calls keep the devices chosen before. A call in the local
conference is refused.

## Recording directory

With `SipCapability.recordingDirectory` (not in `5.5.49-rc.5` or earlier), an app
does not have to choose a path for each call, which it cannot do for a call
answered from the Android notification.

```dart
await sip.setRecordingDirectory(appOwnedDirectory); // Before or after register.
// Later, for a call with media:
final call = (await sip.getCalls()).firstWhere((call) => call.id == callId);
final path = call.recordFilePath;
if (path != null) await sip.startRecording(call.id, path);
```

- The directory must be absolute, exist, be writable and not contain `.wav`.
- Every later `dialCall`, `dial`, `answerCall` and `answer` without its own
  `recordFilePath` is armed with a new file name in it, which starts with
  `call-` and ends with `.wav`. An explicit path wins.
- Arming records nothing and creates no file. `startRecording` works as before.
- If the directory is unusable when a call is dialed or answered, the call goes
  ahead unarmed and `SipCall.recordFilePath` is null.
- `SipCall.recordFilePath` also reports an explicit path.

## Ended calls

With `SipCapability.endedCalls` (not in `5.5.49-rc.5` or earlier),
`takeEndedCalls()` returns the calls that ended since the last take, oldest
first. Each call is returned once, and it is already there when its `ended` or
`failed` event arrives.

```dart
for (final call in await sip.takeEndedCalls()) {
  saveToHistory(call);
}
```

The adapter keeps the last 100 in memory only, until they are taken or
`shutdown()`. On Android with the [foreground service](#android-foreground-service),
a call that ends while no Flutter engine runs is there for the next one, as long
as the process lives, so take them when the app opens. Without the service,
entries not yet taken are lost when the Flutter engine goes, for example when
the activity is destroyed, and also when the service stops with no Flutter
engine attached.
Calls that the managed API never showed, such as those declined by do not
disturb, are not included. Taking does not start the Core.

| `SipEndedCall` | Meaning |
|---|---|
| `id`, `direction`, `remoteUri`, `remoteDisplayName`, `accountId` | As the live `SipCall` had them |
| `startedAt` | When the SDK created the call, in UTC, to the second |
| `duration` | Connected time, to the second; zero when it never connected |
| `outcome`, `result` | As in `SipCallDetails` |
| `recordFilePath` | Set only when a recording was started for the call |

With the same capability `SipCall` has `startedAt` and `duration` (connected
time at the snapshot, zero before the answer), so an app that attaches to a
running call can show its timer.

## Incoming call timeout

`setIncomingCallTimeout` needs `SipCapability.incomingCallTimeout` (not in
`5.5.49-rc.5` or earlier). The value is in whole seconds, at least 1. When an
incoming call has rung longer, the SDK declines it with 486 Busy Here and the
call ends as `missed`. It checks about once a second, so allow a second or so
more. The SDK's default is 30 seconds, and 45 on Android and iOS. The PBX or
the caller can give up sooner.

## Muting one call

`setCallMicrophoneMuted(callId, muted)` needs `SipCapability.callMicrophone`
(not in `5.5.49-rc.5` or earlier). It works on a held call too, the state
survives hold and resume, and `SipCall.microphoneMuted` reports it.

- On Android, iOS, macOS and Windows, `setMicrophoneMuted` is a separate switch
  for the whole Core. The other side hears you only when neither mutes, and
  changing one leaves the other as it was.
- On Linux, `setMicrophoneMuted` sets this same per-call flag on the current
  call, so the later of the two requests wins for that call.
- A call in the local conference is refused; use
  `setConferenceMicrophoneMuted`. Merging a muted call into the conference clears
  its flag, and the conference microphone applies.

## Several accounts

`register` and `unregister` manage one account, as before. With
`SipCapability.multipleAccounts`, `addAccount` adds more, with the same
arguments, and returns a `SipAccountId`.

```dart
final sales = await sip.addAccount(
  identity: 'sip:100@sales.example.com',
  registrar: 'sip:sales.example.com',
  username: '100',
  password: password,
);
await sip.dialCall(Uri.parse('sip:200@sales.example.com'), accountId: sales);
```

- With `SipCapability.accountOptions` (not in `5.5.49-rc.5` or earlier),
  `register` and `addAccount` take a `displayName` for the From address and a
  `registrationExpiry` in whole seconds. `identity` stays a plain SIP URI: one
  that starts with a display name is refused.
  The registrar may answer with another expiry. `getAccounts()` returns the
  identity without the display name.
- `getAccounts()` lists all accounts, including the one from `register`, in the
  order they were added. Registration and call events and `SipCall` carry an
  `accountId`.
- With more than one account, `dial` and a `dialCall` without `accountId` fail
  with `ACCOUNT_REQUIRED`.
- The same user and domain cannot be added twice (`ACCOUNT_EXISTS`). The same
  user name on two servers works, each with its own password.
- Calls of an added account always go through its registrar. The account from
  `register` keeps the routing it had before.
- `removeAccount(id)` fails with `ACCOUNT_IN_USE` during its calls. The account
  stays in the list, but cannot be used, until its last event: `Cleared`, `None`,
  or `Failed` when the server did not answer in time.
- `unregister()` removes only the account from `register`.
- Do not disturb, codecs and the other settings apply to all accounts.

IDs last until the account is removed or `shutdown()`. Store the login in your
app and add the accounts again in each session.

If your app imports a class of its own named `SipAccount`, add `hide SipAccount`
to one of the two imports.

## Android foreground service

With `SipCapability.foregroundService`, an app on Android can keep its accounts
and calls while it is closed. The plugin supplies the service and its
notifications for incoming and active calls, with Answer, Decline and Hang up.
Your app declares the service and its permissions in the manifest; an app that
does not declare it is unchanged. See the
[setup and limits](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_android/README.md#foreground-service).

```dart
await sip.requestMicrophonePermission();
await sip.requestNotificationPermission();
await sip.startForegroundService(); // While the app is visible.
```

| Method | Meaning |
|---|---|
| `startForegroundService()`, `stopForegroundService()`, `isForegroundServiceRunning()` | Control the service. `shutdown()` stops it too |
| `requestNotificationPermission()` | Ask on Android 13 and newer; true below |
| `canUseFullScreenIntent()`, `openFullScreenIntentSettings()` | Check and open the Android 14 setting for full-screen incoming calls |

When the app opens again, call `isForegroundServiceRunning()` first. If it is
true, read `getAccounts()` and `getCalls()` instead of registering again. The
other platforms answer `UNSUPPORTED`.

## Leaving and rejoining a conference

These operations require `SipCapability.conferencePresence`. The SDK also
leaves by itself when another call takes the audio (dialing, answering or
resuming a standalone call), which clears `joined`. `rejoinConference` fails
while another call is still being set up, and is refused while the current
standalone call is recording.

To consult someone during a conference, call `leaveConference`, then
`dialCall`. When that call fails or ends, call `rejoinConference`, or merge the
call with `addConferenceCall`, then check `joined`. The app decides what its
consultation UI does.

A conference survives with one remaining remote call until the app ends it,
removes that call or that call hangs up. This is a behavior change: earlier
releases on Android, iOS, macOS and Linux turned the last call back into a
normal call.

If `createConference` fails part-way, calls already merged are taken out again
and stay connected as standalone calls, normally held. The SDK may already have
queued a resume, so read their state from the following call events. If that cannot be undone, a conference event
with state `RollbackFailed` (phase `failed`) carries the snapshot of what is
still merged.

### Echo cancellation

iOS and many Android phones cancel echo in the audio device, and the SDK then
uses no software canceller. The rest of this section is about other devices.

The SDK's WebRTC canceller needs at least 16 kHz. When it is the default, as in
`5.5.49-rc.3` and earlier, the SDK runs 8 kHz calls (PCMU, PCMA) without software
echo cancellation. The adapters therefore use Speex for every standalone call, including wideband ones, and
WebRTC for the local user in the 16 kHz conference mixer. Each join selects it
again, and calls outside the mixer keep Speex.

Conferences also use Speex when the WebRTC plugin is missing or, on Windows,
when the processor has no AVX2. The choice was checked in the logs of the Linux
SDK only. How well
echo is removed with a real microphone and speaker is untested.

## Recording a conference

These operations require `SipCapability.conferenceRecording` (not in
`5.5.49-rc.3` or earlier). Start once the conference phase is `active`, with a
fresh absolute `.wav` path in a writable directory. The path rules are those of
call recording, but nothing is pre-armed when dialing or answering, and an
existing file is never overwritten. One conference recording can be active.

```dart
await sip.startConferenceRecording(
  conferenceId,
  SipRecordingPath(freshAbsoluteWavPath),
);
// Later:
await sip.stopConferenceRecording(conferenceId);
```

The file holds the host microphone while the local user is `joined`, plus all
remote legs. It is mono 16-bit at the mixer rate (16 kHz by default). Leave,
rejoin, add and remove do not interrupt it. **Leaving keeps recording the
remote legs only.**

Events have `kind` `recording`, the `conferenceId` and no `callId`;
`recordingPhase` is `started`, `stopped` or `failed`. The file is complete only
after `stopped`; before that its WAV header is empty. Do not use the file after
`failed`. A listener that attaches during a recording receives `started` again,
so keep the path yourself. Events do not include it.

The SDK writes the WAV header over the first 44 bytes of audio, so the header
states 44 bytes more audio than the file holds. Code that parses the file must
stop at its end.

Ending the conference, its last leg hanging up, or `shutdown()` also finalizes
the recording and reports `stopped` or `failed`. Do not depend on the order of
that event and the conference's ended event.

A recorded call cannot be merged, and a conference leg cannot start a call
recording. A conference recording does not block audio device changes.

Your app owns file names, storage, history, access, retention, playback,
sharing, the recording indicator and any consent the law requires.

## Conference statistics

`getConferenceStatistics` requires `SipCapability.conferenceStatistics` (not in
`5.5.49-rc.3` or earlier). It changes nothing and fails for an unknown
conference.

```dart
final statistics = await sip.getConferenceStatistics(conferenceId);
for (final leg in statistics.legs) {
  final roundTrip = leg.roundTripMs; // Null until it has been measured.
}
```

**A null value means not measured or not reported. It is never a zero,** so do
not replace it with one.

| `SipConferenceStatistics` | Meaning |
|---|---|
| `conferenceId` | The conference that was asked about |
| `joined` | Whether the local user is in the mix |
| `echoCancellationEnabled` | The Core's setting, which the SDK applies when the local user joins the mixer |
| `echoCancellerFilter` | Software echo canceller that the SDK selects for the local user in the mixer. It is not used while the setting is off or the audio device cancels echo itself, as on iOS and many Android phones |
| `inputRoute`, `outputRoute` | Type of the conference's audio device, such as `Speaker`, `Bluetooth` or `Unknown`; null when the SDK reports none, for example after leaving. Device names and IDs are not included |
| `legs` | One `SipCallStatistics` per call attached to the conference, in the order of `SipConference.callIds` |

| `SipCallStatistics` | Unit and meaning |
|---|---|
| `callId` | The call |
| `codec`, `clockRateHz` | Audio codec in use and its clock rate in Hz |
| `packetsSent`, `packetsReceived` | RTP packets, cumulative for the stream |
| `packetsLost` | Cumulative lost packets; duplicates can make it negative |
| `packetsLate` | Cumulative packets that arrived too late to be played |
| `lossPercent`, `latePercent` | Percent of incoming packets lost or late, measured by the SDK about once a second |
| `remoteLossPercent` | Percent (0 to 100) loss that the remote end reports |
| `roundTripMs` | Round-trip time in milliseconds |
| `jitterBufferMs` | Jitter buffer size in milliseconds |
| `receiveKbps`, `sendKbps` | Bandwidth in kbit/s |

`packetsLost`, `remoteLossPercent`, `roundTripMs` and `jitterBufferMs` follow
RTCP reports, which are exchanged every few seconds. Loss, late and bandwidth
values are updated about once a second and can read 0 in the first second. Polling every 2 to 5 seconds is enough. Values that
depend on received or sent packets are null until there are any, and round-trip
and remote loss are null until a usable RTCP report arrives.

Your app owns thresholds, quality judgments, reporting and privacy.

## Conference audio summary

`getConferenceAudioSummary()` describes the current conference, or the last one
when there is none. Read it once after the conference has ended to see whether it
had audio problems. It holds the duration, the number of calls that took part and
the worst loss, late packets, round trip and jitter buffer of any call.

`mixerCuts`, `mixerCutMs`, `jitterBufferResets` and `worstTickerDelayMs` show
speech that was lost on this device. The SDK has no API for them, so the adapter
counts its log messages and keeps no log text. They are null when the SDK's log
level hides those messages.

On Android, counting them turns off logcat output that your native code enabled in
the SDK. Call `Factory.enableLogcatLogs(true)` again after the Core has started.

## Jitter buffer

The adapters use the SDK's `basic` jitter buffer algorithm instead of its default
`rls`. With `rls`, two swapped packets at the start of a stream raise the buffer
to its 500 ms limit, and the conference mixer then drops about half a second of
speech. Starting a conference restarts the stream of every call in it. This was
measured with the Linux build of `libortp` 5.5.49.

## Limits and platform differences

- Up to eight calls can be live at once, with one local conference.
- `dial(uri)` fails while another call is live; use `dialCall` for a second call.
- Stop a call recording before you hold, transfer or merge the call.
- Hold and resume apply to standalone calls, not to conference participants.
- Calls in one conference need different remote SIP addresses.
- Do not disturb declines with a "busy" reason on iOS, macOS, Windows and Linux,
  and with a "do not disturb" reason on Android. Apply the setting again after
  `shutdown()`.
- An incoming call that you reject as busy ends with the outcome `aborted`, not
  `declined`.
- A microphone gain set during a conference restarts the local audio in the mix on
  Linux and Windows, which causes a short gap. On Android, iOS and macOS it takes
  effect the next time the local user joins.
- On Windows, recording, ringtone and playback paths must fit the system code
  page. When one does not, the short (8.3) form of its folder is tried; if that
  does not fit either, the request fails, and a call armed by the recording
  directory goes ahead unarmed. An app that sets `activeCodePage` to `UTF-8` in
  its runner manifest (Windows 10 1903 or later) supports every path. Dart
  always sees the original path. `5.5.49-rc.5` and earlier do not have this for
  recording paths.
- `5.5.49-rc.6` and earlier have no setting for media encryption or TURN.

## What the plugin does and what your app does

The plugin does what needs the SIP and audio engine. Your app decides, shows and
stores.

| Plugin | Your app |
|---|---|
| Registration, calls, hold, transfer, conference | When to do them, the UI and the wording of errors |
| Codec, NAT, gain and device settings | Storing the user's choices and applying them in each session |
| SIP result, outcome, remote hold and ended calls in memory | Storing call history, missed calls and retry policy |
| Measuring call and conference audio | Thresholds, reporting and privacy |
| Writing a recording to the given path, or naming it in the given directory | The directory, storage, consent and deletion |
| The Android service and its notifications | Declaring it, its permissions, and starting after boot |
| Keeping the password in memory while registered | Storing it securely, sign-in and provisioning |

## Errors and app responsibilities

Native failures arrive as a `PlatformException`. Its `code` is useful for
diagnosis, but codes are not the same on every adapter: the same wrong call
state is `INVALID_CALL_STATE`, `CALL_STATE` or `CALL_WRONG_STATE` depending on
the platform. Do not build app logic on a specific code. Invalid Dart arguments
throw `ArgumentError`, and using the managed client after opening expert access
throws `StateError`.

Catch argument and platform errors at the UI boundary. Missing or stale IDs,
unsupported features, invalid state, denied receive/transmit permissions and
a failed recording destination need an honest, actionable result, not a
pretend success. Do not hard-code an assumption that every timeout is a
failed network operation; reconcile with events or current calls before
retrying a mutating request. Do not automatically redial, rejoin or start
recording after an ambiguous response. Log operation names and sanitized
states, not SIP passwords, Authorization headers or private file paths.

| Need | Boundary |
|---|---|
| Audio calling and call controls | Managed facade, when advertised and the call state permits it |
| Local conference | Managed facade, when advertised; not a remote conference server |
| Call recording | Individual calls and the local conference mix; app chooses a fresh path and handles storage, access, retention and consent |
| Separate participant tracks | Not an advertised managed operation |
| Blind or attended transfer | Managed facade when `SipCapability.transfer` is reported; provider and media outcomes still require verification |
| Playing a WAV file outside calls | Managed facade when `SipCapability.playback` is reported |
| Persistent call history | App implements it; `takeEndedCalls` only hands over ended calls held in memory |
| Calls while the app is closed | Android only, with the foreground service; not a replacement for push |
| Push, OS call UI, OS-level DND | Host-app integrations; not provided by the managed API |
| Video and chat | Outside the managed API |
| Web and Windows UWP | Not target platforms |

Dart event phases, local file checks and capability checks make the interface
usable without a native expert mode; they are not substitutes for installing
the app on each target and testing real calling, media, routes and recording.
