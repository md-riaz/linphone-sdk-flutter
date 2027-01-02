# Build a foreground SIP softphone

Use the **managed** `LinphoneSdk` API to build a Flutter app for the same
account and call flow across the endorsed native adapters. The plugin owns
the Liblinphone Core, native callbacks and iteration. Your app owns the UI,
account settings, secure storage, recording destinations and product policy.
You do not need native handles, a polling timer, `iterate()`, an FFI import,
or a platform-specific Dart branch for a supported feature.

This guide covers the `5.5.49-rc.6` release candidate. A documented method is
not proof that it has been tested on a device. See the
[managed API reference](MANAGED-API.md) for each operation and the
[validation status](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/VALIDATION.md)
for what has been tested.

## 1. Use one dependency and one managed client

Your app depends only on `linphone_sdk_flutter`:

```sh
flutter pub add linphone_sdk_flutter:5.5.49-rc.6
```

Then follow the
[platform setup](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/GETTING-STARTED.md)
for each target. Linux needs a separately installed SDK, and Flutter 3.50.x on
Linux needs a runner workaround with releases up to `5.5.49-rc.4`.

```dart
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';

const sip = LinphoneSdk();
```

Keep one managed client for the app's session. Query
`await sip.getManagedCapabilities()` to decide which controls to render.
An adapter that reports no extended capabilities can still support the
original single-call workflow; use `dial`, `answer`, and `hangUp` as a
deliberate legacy path instead of mixing them with per-call controls.
Another Dart facade instance does not create another independent Core. Do not
mix managed and expert Core ownership.

## 2. Subscribe, then register

Attach an event listener **before** registering. Pass credentials obtained
from your own settings or protected storage; never hard-code production
credentials or put them in logs. The method future confirms request
acceptance, not successful SIP registration. Enable calling only after the
registration event reports `Ok`
(`event.registrationPhase == SipRegistrationPhase.registered`). Handle failure, timeouts, reconnects and
permission denial in your UI.

```dart
final events = sip.events.listen((event) {
  // Forward registration and call changes to your UI state.
  // Reconcile the current call list with getCalls() when needed.
}, onError: onSipStreamError);

await sip.register(
  identity: 'sip:100@example.test',
  registrar: 'sip:example.test:5061',
  username: '100', // Digest username can differ from the URI user.
  password: passwordFromYourApp,
);
```

When `SipCapability.accountOptions` is reported (not in `5.5.49-rc.5` or
earlier), `register` also takes `displayName` and `registrationExpiry`.

Use a disposable SIP account when developing. Signalling defaults to TLS;
that does not by itself establish encrypted RTP media. Observe the actual
registration outcome and do not disable certificate verification to fix a test.

## 3. Address individual calls by ID

Request microphone permission before dialling or answering where the host
requires it. Desktop adapters can return `true` without a prompt; this does
not prove that the OS or a sandbox has granted access to the microphone.

```dart
// Only after registration succeeds:
if (await sip.requestMicrophonePermission()) {
  final outgoingId = await sip.dialCall(Uri.parse('sip:101@example.test'));
  onOutgoingCall(outgoingId); // Your controller keeps the ID for the call UI.
}
```

Use the call ID from an incoming event or a fresh `getCalls()` snapshot.
Use its optional `remoteDisplayName` or `remoteUri` for the caller label,
not as the routing key for controls. Treat either as untrusted display
data and handle null values. Render separate actions for each call:

| Action | Public method |
|---|---|
| Accept an incoming call | `answerCall(callId)` |
| Decline an incoming call | `rejectCall(callId)` |
| End a call | `hangUpCall(callId)` |
| Hold / resume a call | `holdCall(callId)` / `resumeCall(callId)` |
| Send an in-call keypad tone | `sendDtmf(callId, SipDtmfTone.digit1)` |
| Mute / unmute the local microphone | `setMicrophoneMuted(true/false)` |
| Mute / unmute it for one call | `setCallMicrophoneMuted(callId, true/false)` |

Use the ID-based methods only when
`capabilities.contains(SipCapability.multiCall)`. Base enabled UI actions
on the latest call phase. During connection or
teardown, disable repeat presses until there is a state update or a command
error. Treat terminated and released calls as non-actionable. Keep the
`SipCallId` type obtained from the facade, rather than converting it to a
string. IDs are opaque, not shareable across processes or Core lifetimes,
and not suitable for a call-history primary key. Don't infer a target from
whichever call is first in a list.

The per-call mute needs `SipCapability.callMicrophone` (not in `5.5.49-rc.5` or
earlier). How it combines with `setMicrophoneMuted` differs on Linux; see
[muting one call](MANAGED-API.md#muting-one-call).

For a call log, use `takeEndedCalls()` when `SipCapability.endedCalls` is
reported (not in `5.5.49-rc.5` or earlier). Call it when your app opens and on
each `ended` or `failed` call event, and store what you want to keep:
the plugin holds [ended calls](MANAGED-API.md#ended-calls) in memory only.

## 4. Add audio routes and do-not-disturb

List the native audio devices with `getAudioDevices()` only when
`SipCapability.audioDevices` is reported. Show recording-capable devices as
microphone choices and playback-capable devices as speaker choices. Keep a default option in
your UI. Refresh the list when the app resumes and on an `audioDevices` event.
Pass the selected device's `SipAudioDeviceId` to
`setAudioDevices(inputId: ...)` or `setAudioDevices(outputId: ...)`.
Omit a side you don't want to change. Device IDs are not guaranteed to
persist across reconnections or processes.

When `SipCapability.doNotDisturb` is reported, `setDoNotDisturb(true)`
declines new inbound calls on the managed SIP session without ending
already active calls. This is not the system-wide DND
switch or PBX presence setting. Store the preference in the app if it should
survive a restart, and reapply it to the new session. An app alert should
follow a currently actionable incoming call, not a stale event.

Releases after `5.5.49-rc.6` add more audio choices, each behind its own
capability: [devices for one call](MANAGED-API.md#audio-devices-of-one-call),
[muting one call's playback](MANAGED-API.md#muting-the-speaker-for-one-call),
[echo, noise and gain](MANAGED-API.md#audio-processing-and-speaker-gain) and
[media encryption](MANAGED-API.md#media-encryption). For a diagnostics view see
[logs](MANAGED-API.md#logs); they can hold personal data.

## 5. Record individual audio calls

When `SipCapability.recording` is reported, generate a fresh destination in an
app-controlled writable directory. Use a `SipRecordingPath` for the fresh
absolute `.wav` path and pass it as `recordFilePath` when calling
`dialCall` or `answerCall`, before media starts. This prepares the
path but **does not start recording**. The app chooses retention, access
control, sharing, and the user controls around recording, and obtains any
consent the law requires. Do not trust a
remote URI or filename as part of a local storage path.

```dart
final recordingPath = SipRecordingPath(appOwnedAbsoluteWavPath);
final callId = await sip.dialCall(
  Uri.parse('sip:101@example.test'),
  recordFilePath: recordingPath,
);

// Wire these to different UI actions after the call has media.
Future<void> start() => sip.startRecording(callId, recordingPath);
Future<void> stop() => sip.stopRecording(callId);
```

When `SipCapability.recordingDirectory` is reported (not in `5.5.49-rc.5` or
earlier), you can instead call `setRecordingDirectory` once. Each later call
without its own path, including one answered from the Android notification, is
then armed with a new file name there. Read `SipCall.recordFilePath` from
`getCalls()` and pass it to `startRecording`. See
[recording directory](MANAGED-API.md#recording-directory).

This section covers single calls. To record a conference mix, see
[Record the conference](#record-the-conference).

Use `answerCall(incomingId, recordFilePath: recordingPath)` for an incoming
call you intend to record. Keep `.wav` only at the end of the path; Android
rejects a path that contains it anywhere else. The destination is not overwritten; choose a
new path for a different call. If the call wasn't prepared with a path,
do not assume a later `startRecording` can change the media configuration.

The file is not ready to play or share merely because the start request
succeeded. Stop recording, then check that the file exists, is nonempty and
opens as expected. Use an app-provided player and storage layer. Stop the
recording before holding, transferring or merging the call; a recorded call
cannot be merged. Handle
recording errors without treating them as SIP hang-up. Do not reuse the same
file for a second recorder, or assume a per-call recording automatically
continues as a conference mix.

## 6. Merge calls into a local conference

Check `SipCapability.conference` before offering merge controls.
Keep the first call in a supported state (for example, explicitly hold it),
then place or answer a second call. Wait for call events and use the IDs of
two existing eligible audio calls. Start from direct audio calls, not an
already merged conference or a group/conference URI. Only one local conference
can exist at a time, and the merged calls need different remote SIP addresses.

```dart
final conferenceId = await sip.createConference([firstCallId, secondCallId]);
// Once a third eligible call exists:
await sip.addConferenceCall(conferenceId, thirdCallId);
// The removed call is not hung up; it becomes a standalone held call.
await sip.removeConferenceCall(conferenceId, thirdCallId);
// End the conference, hanging up its calls. Call events update the UI.
await sip.endConference(conferenceId);
```

The returned value is a `SipConferenceId`. The conference is local to the
SDK Core, not a PBX room, and does not require a conference server.
Where the adapter reports it, `SipCall.conferenceId` and
`SipEvent.conferenceId` let your UI distinguish conference membership and
conference events from standalone calls. A successful request is not proof
that every participant has joined or that all legs carry audio. After a merge, removal or failed
operation, reconcile the call list and conference events before offering more
actions. Uses such as uninterrupted single-call-to-mixer recording or
participant-track exports need separate SDK and app support.

A conference survives with one remaining remote call until the app ends it,
removes that call or that call hangs up. Earlier releases on Android, iOS,
macOS and Linux turned the last call back into a normal call. If
`createConference` fails part-way, calls already merged are taken out again and
stay connected, normally held; read their state from the call events. If that cannot be undone, a conference event with state
`RollbackFailed` carries the snapshot of what is still merged.

### Leave, rejoin and consult

When `SipCapability.conferencePresence` is reported (not in `5.5.49-rc.3` or
earlier), the local user can leave the mix while the remote calls stay
connected and keep hearing each other. No call is held or ended.

```dart
await sip.leaveConference(conferenceId);
final consultation = await sip.dialCall(Uri.parse('sip:104@example.test'));
// After that call fails or ends:
await sip.rejoinConference(conferenceId);
// Or, once it is established, merge it, which also tries to rejoin (check `joined`):
// await sip.addConferenceCall(conferenceId, consultation);
```

The SDK also leaves by itself when another call takes the audio (dialing,
answering or resuming a standalone call). `rejoinConference` holds a running
standalone call first. It fails while another call is still being set up, and
is refused while the current standalone call is recording. The consultation UI
policy belongs to your app.

Read the state from `SipEvent.conference` or `await sip.getConference()`. Both
give a `SipConference` with `id`, `state`, `phase`, `joined` and `callIds`. A
conference event can repeat an unchanged state (usually `Created`) when only
the membership or `joined` changes, so treat it as an update.

### Record the conference

When `SipCapability.conferenceRecording` is reported (not in `5.5.49-rc.3` or
earlier), record the local mix to one WAV file. Start once the conference is
active. No path is prepared when the calls start.

```dart
final path = SipRecordingPath(appOwnedAbsoluteWavPath);
await sip.startConferenceRecording(conferenceId, path);
// Later:
await sip.stopConferenceRecording(conferenceId);
```

The file holds the host microphone while you are joined, plus all remote legs.
It continues through leave, rejoin, add and remove. Leaving keeps recording the
remote legs only, so keep the indicator visible while the user consults someone
else.

Drive the indicator from events of kind `recording` that carry
`conferenceId` (they have no `callId`):

```dart
if (event.kind == SipEventKind.recording && event.conferenceId != null) {
  switch (event.recordingPhase!) {
    case SipRecordingPhase.started:
      showConferenceRecording(true);
    case SipRecordingPhase.stopped:
      showConferenceRecording(false);
      addRecordingToHistory(); // The file is complete only now.
    case SipRecordingPhase.failed:
      showConferenceRecording(false);
    case SipRecordingPhase.unknown:
      break;
  }
}
```

Ending the conference finalizes the file, as do the last leg hanging up and
`shutdown()`, so keep your event subscription until then. Naming, history,
consent and playback belong to your app. A conference leg cannot start a call
recording.

### Show conference statistics

When `SipCapability.conferenceStatistics` is reported (not in `5.5.49-rc.3` or
earlier), read a snapshot while your statistics view is open, every 2 to 5
seconds, and stop when it closes:

```dart
final statistics = await sip.getConferenceStatistics(conferenceId);
```

Show a null value as not measured, not as 0. The packet counters are
cumulative. Round-trip, jitter buffer and remote loss values follow RTCP
reports; loss, late and bandwidth values can read 0 in the first second. The
[field reference](MANAGED-API.md#conference-statistics) lists each unit. Mixer
cuts, jitter buffer resets and ticker delay are not exposed by Liblinphone
5.5.49. Thresholds, reporting and privacy belong to your app.

## 7. Offer transfers where the adapter supports them

When `SipCapability.transfer` is present, offer blind and attended transfer.
A blind transfer uses a `Uri` destination. An attended transfer targets an
existing, distinct consultation leg. These are alternative actions, not steps
to run in sequence.

```dart
Future<void> blindTransfer(SipCallId original) => sip.transferCall(
  original,
  Uri.parse('sip:102@example.test'),
);

Future<void> attendedTransfer(SipCallId original, SipCallId consultation) =>
    sip.transferCallToCall(original, consultation);
```

Before attended transfer, establish and identify the consultation call while
preserving the original leg. The native SDK/provider can reject a transfer;
a completed Dart future does not prove that the far end accepted it. Don't
automatically hang up a leg, repeat a timed-out transfer or announce success
without observing the subsequent call state.

## 8. Close the app's session

Await `sip.shutdown()` before starting a new managed session. Cancel the
event subscription when the controller is disposed. If a native stop fails,
surface the error and retry shutdown; do not start an expert Core as a fallback.
Do not hold call IDs or native audio device IDs across a successful shutdown.

## Minimal UI you can build with this guide

- **Account page:** editable SIP identity/registrar, sign in, registration state,
  sign out and an explanation when credentials are rejected.
- **Dialpad:** SIP address entry and DTMF keys; disable actions that aren't
  permitted for the selected call phase.
- **Call list:** one row per live call ID, dedicated incoming controls,
  hold/resume and mute; show transfer controls only when supported. Don't
  treat the list as historical.
- **Conference controls:** select at least two eligible calls; render
  membership from confirmed state, not optimistic UI alone. Where supported,
  offer leave or rejoin according to `joined`, and record or stop recording
  where supported.
- **Audio settings and recordings:** current route choices, DND, recording
  controls and app-managed file browsing or playback.

This guide does not supply a complete production app. Push/CallKit or
background wake, stored call history, settings storage, file playback and release
signing need their own app integration. Unavailable managed operations
must not be silently emulated with expert bindings. If you are replacing
another SIP library, compare both in a test environment before moving
production users.
