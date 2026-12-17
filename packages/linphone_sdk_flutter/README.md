# Linphone SDK Flutter

Unofficial Flutter bindings to Liblinphone SIP audio on Android, iOS, Windows
desktop, macOS and Linux. Web is not in scope. This package is not yet published.

Use the same Dart API on every supported target; Flutter selects the native
implementation. First-release scope is one account and one foreground audio
call. Push/background ringing, video, transfers and recording are outside it.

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

For opt-in C ABI access in Flutter, use
`package:linphone_sdk_flutter/native.dart`. It calls the same upstream native
SDK and requires explicit ownership and platform setup. Don't run it alongside
the managed core. Android remains on the managed API.
