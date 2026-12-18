# Linphone SDK Flutter

Unofficial Flutter bindings to Liblinphone SIP audio on Android, iOS, Windows
desktop, macOS and Linux. Web is not in scope. This is an independent project,
not affiliated with or endorsed by Belledonne Communications or Google.

## Release candidate status

This RC contains wrapper source only. It doesn't bundle or rehost Liblinphone:
Linux builds the official Git commit; iOS and macOS use the pinned upstream
SwiftPM tags; Android uses upstream Maven and Windows uses the checksummed
upstream x64 SDK archive. See [third-party notices](THIRD_PARTY_NOTICES.md).

Live SIP registration, incoming/outgoing calls and two-way audio are still
pending release sign-off on Android, iOS, Windows, macOS and Linux. A build,
API inventory or offline Core check is not a live call test.

The managed Dart API uses the same interface on every supported target.
Flutter selects the native implementation. The managed client covers one
account and baseline audio calling; see the capability-gated softphone API below.

```dart
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';

const sip = LinphoneSdk();
final events = sip.events.listen((event) {
  // Keep event monitoring alive for the life of your client.
});
await sip.register(
  identity: 'sip:100@example.test',
  registrar: 'sip:example.test:5061',
  username: '100',
  password: passwordFromYourApp,
);
```

Once the registration event reports state `Ok`, enable calling in your UI:

```dart
if (await sip.requestMicrophonePermission()) {
  await sip.dial('sip:101@example.test');
}
// During final teardown: await sip.shutdown(); await events.cancel();
```

Registration defaults to signalling over TLS, with ordinary certificate
validation. This does not by itself ensure encrypted media. The example app
lets you configure transport and test register, ring, answer, two-way audio
and mute on your own test SIP server. Do not enter production credentials.

The wrapper is AGPL-3.0-only. The pinned upstream SDK and optional modules
have separate terms and notices; see the repository and
[Liblinphone SDK](https://www.linphone.org/en/liblinphone-voip-sdk/).

## Installation

After the coordinated release is on pub.dev, add only the app-facing package:

```sh
flutter pub add linphone_sdk_flutter
```

In an unreleased checkout, run the included Flutter example instead. Flutter
selects the appropriate endorsed adapter. The managed client owns native
iteration; the app does not need a timer or an `iterate()` call. To run a
writable copy of the example taken out of the pub archive, remove
`resolution: workspace` from that copy's `pubspec.yaml` before resolving
dependencies. The hosted adapter versions must already be published.

## Build a managed softphone

Start with the [softphone recipe](doc/SOFTPHONE.md), the
[typed API reference](doc/MANAGED-API.md), or the
[agent documentation index](llms.txt). Run
`flutter run -t lib/managed_softphone.dart` from the example directory to test
capability discovery, multiple calls, recording, DND, transfer and local
conferences with disposable SIP accounts. These are managed native
integration targets, not claims of device verification.


## Versioning

The numeric base matches the exact upstream Liblinphone SDK version,
for example `5.5.49`. `-rc.N` marks a test candidate and `+N` is a compatible
wrapper fix on the same native SDK pin. All endorsed packages release
together; apps depend only on `linphone_sdk_flutter`.
`LinphoneSdk.buildInfo` returns the Dart package version and expected native
SDK pin without starting the native Core.

## Expert SDK access

All imports below are opt-in and separate from the managed client:

- `android_typed.dart` exposes pinned Android Java objects and enums as Dart
  methods, with an owned Core and listener bridge.
- `native.dart` exposes the pinned Liblinphone C ABI on Apple and desktop.
  It does not own the Core on your behalf.
- `typed.dart` is a smaller convenience API for desktop SIP workflows.
- `public_sdk.dart` selects the expert Java or C backend for the current host.

Await managed shutdown before using an expert backend. Do not run a managed
and expert Core together. Available SDK operations and device verification are
not the same: inspect the pinned catalogs and platform validation before
relying on individual media, push or background features.
