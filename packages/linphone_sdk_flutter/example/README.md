# Softphone example

A small SIP audio client built with `linphone_sdk_flutter`. It has the features
of a simple phone app and runs on Android, iOS, macOS, Linux and Windows.

| Sign in | Keypad | Incoming call | Two calls |
| --- | --- | --- | --- |
| ![Sign-in form](screenshots/account-light.png) | ![Keypad](screenshots/dialer-light.png) | ![Incoming call](screenshots/incoming-light.png) | ![Active call and a held call](screenshots/call-dark.png) |

![Desktop window with the keypad beside an active call](screenshots/desktop-light.png)

The pictures are rendered from the app's widgets with demo data.

## Run it

You need a SIP account on a server that you may use for testing. Set up your
platform first: see [getting started](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/GETTING-STARTED.md).

```sh
git clone https://github.com/md-riaz/linphone-sdk-flutter.git
cd linphone-sdk-flutter
flutter pub get
cd packages/linphone_sdk_flutter/example
flutter run -d <device-id>
```

## Read the code

Start with [`lib/sip_controller.dart`](lib/sip_controller.dart). It contains
every call to the plugin and does not import a UI library, so you can copy it
into your app together with [`lib/sip_address.dart`](lib/sip_address.dart).

| To learn how to | Read |
| --- | --- |
| Register, sign out and cancel | `signIn`, `signOut`, `_onRegistration` |
| Dial, answer, decline and hang up | `dial`, `answer`, `reject`, `hangUp` |
| Keep the call list correct | `_onCall`, `_refreshCalls` |
| Hold one call before using another | `_holdActiveCall`, `switchTo` |
| Send DTMF, mute and select audio devices | `sendDtmf`, `toggleMute`, `selectOutput` |
| Transfer a call | `transfer`, `transferTo` |
| Merge calls into a conference | `merge`, `removeFromConference` |
| Record a call | `_newRecordingPath`, `toggleRecording` |

| Path | Contents |
| --- | --- |
| `lib/pages/` | One file per screen |
| `lib/widgets/` | Keypad, call timer and bottom sheets |
| `test/fake_sip.dart` | A fake native adapter for testing without a SIP server |
| `lib/android_sdk_smoke.dart` | Separate Android check of the expert API, not part of the app |

Two rules explain most of the controller:

1. A completed future means that the SDK accepted the request. Wait for the
   event before you show the result.
2. After each call event, read `getCalls()` again and draw that list.

## What a production app must add

- Secure storage for the password. This app never saves it, so you sign in
  again after each start.
- Push notifications, CallKit or another system call screen. This app receives
  calls only while it is open in the foreground.
- Permanent storage for call history and recordings. History here lasts until
  the app closes, and recordings go to the temporary folder.
- A recording notice and consent where the law requires them.

## Test it

```sh
flutter test
```

The tests run the real `LinphoneSdk` against the fake adapter. They do not make
SIP calls. To update the pictures:

```sh
flutter test --update-goldens tool/screenshots.dart
```
