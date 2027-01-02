# Linphone SDK Flutter

[![pub package](https://img.shields.io/pub/v/linphone_sdk_flutter?include_prereleases)](https://pub.dev/packages/linphone_sdk_flutter)
[![Flutter checks](https://img.shields.io/github/actions/workflow/status/md-riaz/linphone-sdk-flutter/checks.yml?branch=main&label=Flutter%20checks)](https://github.com/md-riaz/linphone-sdk-flutter/actions/workflows/checks.yml)
[![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue)](LICENSE)

Flutter plugin for SIP audio calling on Android, iOS, macOS, Windows and Linux,
built on [Liblinphone](https://www.linphone.org/en/liblinphone-voip-sdk/) 5.5.49.
One typed Dart API covers registration, calls and call control; the plugin owns
the native SDK and its event loop.

This is an unofficial, independent project. It is not affiliated with or
endorsed by Belledonne Communications.

> **Release candidate.** `5.5.49-rc.6` is for evaluation, not production. Linux
> has completed SIP calls over loopback with virtual audio devices; `5.5.49-rc.4`
> has completed a conference on Windows over remote desktop. No target has been
> tested with real audio hardware, and nothing has run on a phone or Mac. See
> [platform support](#platform-support).

## Features

- SIP registration over UDP, TCP or TLS (TLS is the default), with several
  accounts at once
- Outgoing and incoming audio calls, up to eight at a time
- Hold, resume, reject, DTMF and microphone mute, also for one call
- Ring timeout, and a list of ended calls with start time, duration and outcome
- Blind and attended transfer
- Local audio conference mixed on the device, which the local user can leave
  and rejoin
- WAV recording of individual calls and of the local conference mix
- Audio statistics of calls and of the local conference, read on request
- Audio input and output selection, microphone gain, codec order, STUN and ICE
- Ringtone choice and WAV playback
- Do not disturb for new incoming calls
- Typed registration, call, conference and recording events
- Optional Android foreground service that keeps accounts and calls while the app
  is closed, with incoming-call notifications

All five adapters implement these features, except the Android service. `getManagedCapabilities()` reports
which feature groups the running adapter provides. A reported capability means
the code is present, not that it was verified on a device.

## Platform support

| Platform | Minimum | Native SDK source | Verified so far |
|---|---|---|---|
| Android | API 24 | Maven, downloaded by Gradle | APK built; never run on a device |
| iOS | 15.0 | Swift Package Manager | Example built with Xcode, unsigned; never run on a device |
| macOS | 13.0 | Swift Package Manager | Example built with Xcode; never run on a Mac |
| Windows | x64 desktop | Official archive, downloaded by CMake | Example built with MSVC; conference over RDP, no physical audio devices |
| Linux | x64 (tested architecture) | You build and install it | Loopback SIP calls with virtual audio |

The plugin requires Flutter 3.50 and Dart 3.14 or newer. On Linux with
Flutter 3.50.x, releases up to `5.5.49-rc.4` abort when a managed call is dialled
unless the app applies a
[documented runner workaround](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/GETTING-STARTED.md#linux-flutter-350x-dial-crash);
later ones contain it.
Web and Windows UWP are not supported. The [validation record](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/VALIDATION.md)
lists the checks and their evidence.

## Install

```sh
flutter pub add linphone_sdk_flutter:5.5.49-rc.6
```

Add only this package; Flutter selects the platform adapter. The packages do
not contain Liblinphone binaries.

## Platform setup

| Platform | Required in your app |
|---|---|
| Android | `minSdk` 24 or newer. Projects with centralized Gradle repositories must allow the [Linphone Maven repository](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_android/README.md#gradle-repositories). |
| iOS | `NSMicrophoneUsageDescription`, deployment target 15.0 and Swift Package Manager. [Details](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_ios/README.md) |
| macOS | `NSMicrophoneUsageDescription`, sandbox entitlements for microphone and network, and Swift Package Manager. [Details](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_macos/README.md) |
| Windows | Visual Studio C++ desktop toolchain, x64. [Details](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_windows/README.md) |
| Linux | A Liblinphone 5.5.49 installation, `LINPHONE_SDK_ROOT` at build time, and its libraries on the loader path at run time. [Details](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter_linux/README.md) |

## Quick start

Subscribe to events before registering, and use a disposable SIP account while
testing.

```dart
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';

const sip = LinphoneSdk();

final subscription = sip.events.listen((event) {
  if (event.registrationPhase == SipRegistrationPhase.registered) {
    // Enable the dial button.
  }
  if (event.callPhase == SipCallPhase.incoming) {
    // Show the incoming call UI and keep event.callId.
  }
});

await sip.register(
  identity: 'sip:100@example.test',
  registrar: 'sip:example.test:5061',
  username: '100',
  password: passwordFromYourApp,
);
```

After registration succeeds:

```dart
if (await sip.requestMicrophonePermission()) {
  final callId = await sip.dialCall(Uri.parse('sip:101@example.test'));
  // Later: await sip.hangUpCall(callId);
}
```

When the session ends:

```dart
await sip.shutdown();
await subscription.cancel();
```

A completed future means the native SDK accepted the command, not that the
registrar or the other party did. Follow the events for the outcome. Do not add
a timer or call `iterate()`.

## Example app

The [example](https://github.com/md-riaz/linphone-sdk-flutter/tree/main/packages/linphone_sdk_flutter/example) is a small softphone for phones and desktops. It covers
sign-in, dialing, incoming calls, hold, DTMF, audio devices, transfer, several
calls, conference, recording and do not disturb. All plugin code is in
[one controller](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter/example/lib/sip_controller.dart)
that you can copy. A separate
[lab client](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/packages/linphone_sdk_flutter/example/lib/managed_softphone.dart)
shows raw SDK states and errors for testing.

<img src="https://raw.githubusercontent.com/md-riaz/linphone-sdk-flutter/main/packages/linphone_sdk_flutter/example/screenshots/call.png" width="240" alt="Active call and a held call in the example app"> <img src="https://raw.githubusercontent.com/md-riaz/linphone-sdk-flutter/main/packages/linphone_sdk_flutter/example/screenshots/incoming-light.png" width="240" alt="Incoming call in the example app">

## Limitations

- No push notifications, CallKit or other system call UI. Only the optional
  Android service works in the background.
- Audio only. The managed API has no video, chat or presence.
- One local conference at a time.
- Without push, a phone app receives calls only while it runs, or on Android with
  the foreground service.
- TLS protects signalling, not media. Require SRTP or DTLS-SRTP with
  `setMediaEncryption`. `5.5.49-rc.6` and earlier have no setting to require
  media encryption, and none for TURN.
- A conference recording is one mixed file, without separate participant
  tracks. It is complete only after it is stopped.
- Calls in one conference need different remote SIP addresses.
- A conference stays when one remote call is left. In `5.5.49-rc.3` and earlier,
  Android, iOS, macOS and Linux turn it back into a normal call.
- Stored call history, credential storage and recording storage belong to your app.

## Documentation

- [Getting started](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/GETTING-STARTED.md): setup by platform and troubleshooting
- [Softphone guide](doc/SOFTPHONE.md): calls, recording, transfer and conferences
- [Managed API reference](doc/MANAGED-API.md): methods, events and errors
- [API documentation](https://pub.dev/documentation/linphone_sdk_flutter/5.5.49-rc.6/): generated Dart reference
- [Expert SDK access](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/NATIVE-API.md): raw C bindings and the Android Java API
- [Versioning](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/VERSIONING.md): how package versions follow the SDK version
- [SDK provenance](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/PROVENANCE.md): native sources and checksums

Report problems in the
[issue tracker](https://github.com/md-riaz/linphone-sdk-flutter/issues). For
vulnerabilities, follow the [security policy](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/SECURITY.md).

## License

The wrapper is licensed under [AGPL-3.0-only](LICENSE). Liblinphone and its
components have their own licenses; see the
[third-party notices](THIRD_PARTY_NOTICES.md).

If you plan to ship a closed-source app, resolve the licensing of **both** this
wrapper and Liblinphone first. A commercial license for Liblinphone does not
cover this wrapper, and this project does not grant one for Liblinphone.
