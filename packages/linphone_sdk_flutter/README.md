# Linphone SDK Flutter

Unofficial Flutter bindings to Liblinphone SIP audio on Android, iOS, Windows
desktop, macOS and Linux. Web is not in scope. This package is not yet published.

The managed Dart API uses the same interface on every supported target.
Flutter selects the native implementation. The managed client covers one
account and one foreground audio call; expert SDK access is separate.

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
// Wait for the registration event with state Ok before dialing.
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
