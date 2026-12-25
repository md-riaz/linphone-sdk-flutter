# Runtime verification

Use one exact candidate commit and the same managed Flutter example across
Android, iOS, Windows x64, macOS and Linux x64. Record commit SHA, Liblinphone
version, artifact digest, OS, architecture, toolchain and device. Use PASS,
FAIL, BLOCKED or NOT RUN for each item. Build, launch and two-way media are
separate results.

## A. Build and launch without SIP

1. Start from a clean checkout of the candidate. Follow the adapter README for
   SDK provisioning. Build, install and launch the example. Verify native
   loader/linker and framework resources before adding any account.
2. On Android, from the example directory run
   `flutter run -d <device-id> -t lib/android_sdk_smoke.dart`. This exercises
   real SDK version, local SIP URI parsing, handle release and Core shutdown
   without registering or calling. An APK build is not a pass for this step.
3. On Linux, also run the adapter's
   [raw Core smoke](../packages/linphone_sdk_flutter_linux/README.md#raw-core-smoke-test)
   on the standalone non-JNI SDK. Record the SDK build profile.
4. On Windows, start the bundled executable from a different working
   directory, not just the build directory. On Apple, verify the app's
   embedded frameworks on the intended simulator/device and record signing
   or entitlement requirements. The Apple workflow is compile-only: dispatch
   a fresh run on the candidate branch, check its recorded SHA, and don't
   rerun an old branch/commit as evidence for this one.

## B. Foreground SIP and media

To compare with a working client, use the same disposable account,
explicit transport, network and audio devices. Run one client at a time
so registrations do not compete. Confirm the negotiated codec and
speech in both directions; a connected state is not an audio pass.
On Windows and Linux, also exercise an incoming call during early media:
answer it in one run, reject it in a second, then turn on DND after the
app reports ringing but before early media. Confirm that the same call
stays visible and gets its terminal event when it ends. A fresh incoming
call while DND is already on should be declined without showing it in the app.
Use disposable lab accounts and an independent SIP endpoint. Never use
production credentials or put credentials, participant identities or
unsanitized SIP logs in this repository.

| Check | Expected result |
|---|---|
| Register, then try a wrong password | Valid credentials reach registration success; wrong credentials do not |
| Microphone permission | Where supported, denial is handled; grant enables outgoing audio |
| Outgoing then incoming call | Events show ringing/connection/end; speech reaches both endpoints in both call directions |
| Mute/unmute and local/remote hang-up | Audio changes as intended; terminal events agree on both sides |
| Second call, unregister, shutdown and restart | No stale state; registration and call flow work again |
| TLS certificate validation | Trusted endpoint works; invalid hostname or untrusted certificate is rejected without bypass |

Run the example app with `flutter run -d <device-id>` for the checks above and below.
Use `-t lib/managed_softphone.dart` when you need the raw states and error codes.
Prove addressed hold/resume and DTMF, DND rejection of a new call without
disconnecting the existing call, audio route changes, normal call WAV
recording start/stop and playback of the resulting file, blind/attended
transfer where supported by the test server, and conference merge, add, remove
and end. Confirm selected participants can hear one another and failed merges
do not silently disconnect unrelated calls.

Check leaving and rejoining with a conference of at least two independent SIP
endpoints. The [Linux loopback test](../packages/linphone_sdk_flutter_linux/README.md#local-conference-media-test)
covers the SDK behavior with virtual audio; it does not replace these checks.

| Check | Expected result |
|---|---|
| Leave the conference | `joined` is false; the remote endpoints stay connected and hear each other but not the local user; no call is held or ended |
| Rejoin | `joined` is true and speech reaches all endpoints in both directions |
| Consultation: leave, dial, end the call or let it fail, rejoin | The conference calls hear neither side of the consultation; the conference is intact after rejoining |
| Third leg: merge the consultation call with `addConferenceCall` | The local user is rejoined and all three remote endpoints hear one another |
| One remaining leg: remove or hang up calls until one is left | The conference stays with that call (the example shows it as "In conference"; `getConference()` lists it in `callIds`) and two-way audio while joined; ending the conference or hanging up that call ends it |

Check conference recording with a conference of at least two independent SIP
endpoints. Play each finished file and record the result for each platform.

| Check | Expected result |
|---|---|
| Record with the local user joined, everyone speaking in turn, then stop | One `Started` and one `Stopped`, both with `conferenceId` and no `callId`; the file plays the local microphone and all remote legs |
| Leave, rejoin, add and remove a leg while recording | Recording continues; while left the file has the remote legs only and no local microphone |
| Start before joining again: leave first, then record and stop | The file has the remote legs |
| End the conference, or hang up every leg, while recording | One `Stopped`; the file is complete and playable |
| Shut down or detach the app while recording | The file is finalized and playable |
| Start twice, use an existing file or an unwritable path | The request fails; no existing file changes and an active recording continues |
| Change the audio device while recording | The change is applied and recording continues |
| Merge a call that is being recorded; record a conference leg by itself | Both are refused |
| Attach a new event listener while recording | `Started` is sent again with `conferenceId` |

Check conference statistics with a conference of at least two independent SIP
endpoints.

| Check | Expected result |
|---|---|
| Read right after the merge, then every few seconds | Unmeasured fields are null, not 0; packet counts grow; codec and clock rate match the negotiated media |
| Read after RTCP reports arrive | Round trip and remote loss get values where the peer sends usable reports |
| Add known loss and delay on a lab network | Loss, late, round trip and jitter buffer values change in the expected direction |
| Leave and rejoin | `joined` follows; routes are null when the SDK reports no device; legs stay listed |
| Change the audio device | Route types follow; no device name or ID appears |
| Remove or hang up a leg | It is no longer listed |
| Ask after the conference ended | The request fails; no state changes and no events result from any read |

Exercise the app using `LinphoneSdk` only. No Dart timer, raw handle, or manual
`iterate()` is part of this test. Extra SDK features such as push and video
need separate test coverage before being advertised. If comparing call sound
with another client, run a separate controlled lab comparison with matched
device, network, codec and endpoints.
