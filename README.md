# Linphone SDK Flutter

[![pub.dev release candidate](https://img.shields.io/badge/pub.dev-5.5.49--rc.1-blue)](https://pub.dev/packages/linphone_sdk_flutter/versions/5.5.49-rc.1)

Unofficial, source-only Flutter plugin for foreground SIP audio using
[Liblinphone](https://www.linphone.org/en/liblinphone-voip-sdk/). The published
release candidate, **5.5.49-rc.1**, targets Android, iOS, Windows x64, macOS,
and Linux. Web and Windows UWP are out of scope. A supported build target is
not a claim of live device verification.

## Quick start

Add only the app-facing package. Flutter selects its endorsed native adapter:

```sh
flutter pub add linphone_sdk_flutter:5.5.49-rc.1
```

Follow the [platform setup and troubleshooting guide](docs/GETTING-STARTED.md)
before running your app. The wrapper uses the official Liblinphone 5.5.49 SDK;
it does not rehost native SDK binaries. Start with a disposable SIP account
and subscribe to events **before** calling register:

```dart
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';

const sip = LinphoneSdk();
final events = sip.events.listen((event) {
  // Drive your UI from registration and call events.
});
await sip.register(
  identity: 'sip:100@example.test',
  registrar: 'sip:example.test:5061',
  username: '100',
  password: testPassword,
);
```

Once the registration event reports state `Ok`, enable calling in your UI:

```dart
if (await sip.requestMicrophonePermission()) {
  await sip.dial('sip:101@example.test');
}
// At teardown: await sip.shutdown(); await events.cancel();
```

The managed facade owns startup and iteration. No Dart timer or
`iterate()` is needed; creating another facade does not create another SDK
engine. Commands completing means local acceptance, not remote SIP success.
Default TLS protects signalling, not necessarily media.

## Build a managed softphone

Start with the [softphone recipe](docs/SOFTPHONE.md), the
[typed API reference](docs/MANAGED-API.md), or the
[agent documentation index](llms.txt). Run
`flutter run -t lib/managed_softphone.dart` from the example directory to test
capability discovery, multiple calls, recording, DND, transfer and local
conferences with disposable SIP accounts. These are managed native
integration targets, not claims of device verification.


The [release version](docs/VERSIONING.md) mirrors the exact Liblinphone SDK
pin. All endorsed packages ship in lockstep, with one app dependency.

## Architecture

One app-facing dependency, one typed platform interface, one standalone Dart
FFI package, and five endorsed native adapters. Flutter registers the adapter for the current platform.
The example does not require a state-management package.

| Package | Job |
|---|---|
| `linphone_sdk_flutter` | App-facing Dart API and example |
| `linphone_sdk_flutter_platform_interface` | Shared channels and event contract |
| `linphone_sdk_flutter_ffi` | Generated public Liblinphone C ABI and exact-version loader |
| `linphone_sdk_flutter_android` | Android Maven-backed adapter |
| `linphone_sdk_flutter_ios` | iOS SwiftPM-backed adapter |
| `linphone_sdk_flutter_macos` | macOS SwiftPM-backed adapter |
| `linphone_sdk_flutter_windows` | Windows desktop x64 adapter |
| `linphone_sdk_flutter_linux` | Linux desktop adapter |

The baseline managed API covers one foreground SIP account:
register/unregister, dial/answer/hang up, mute and registration/call events.
Video, push/CallKit, background ringing, call recording and transfers are not
part of that baseline. Use capability discovery for extended managed features. Expert SDK access is separate. See individual adapter
READMEs for prerequisites.

## Development and verification

Use Flutter 3.50.3 (Dart 3.14.3) to reproduce the workspace. From the repo root:

```sh
flutter pub get
flutter analyze
(cd packages/linphone_sdk_flutter_platform_interface && flutter test)
(cd packages/linphone_sdk_flutter && flutter test)
cd packages/linphone_sdk_flutter/example
flutter run -d <device-id>
```

Supply only disposable SIP test accounts in the example. The project does not
supply or require a particular provider. Commands returning successfully mean
the native SDK accepted the command; observe state events for SIP outcomes.
Setup: [Android](packages/linphone_sdk_flutter_android/README.md),
[iOS](packages/linphone_sdk_flutter_ios/README.md),
[Windows](packages/linphone_sdk_flutter_windows/README.md),
[macOS](packages/linphone_sdk_flutter_macos/README.md) and
[Linux](packages/linphone_sdk_flutter_linux/README.md).

See the [validation status](docs/VALIDATION.md), the
[runtime test protocol](docs/RUNTIME-VERIFICATION.md), and the
[SDK upgrade guide](docs/UPGRADING-SDK.md).

The [release checklist](docs/RELEASE.md) differentiates code, build and live
audio validation. Stable publication requires runtime sign-off on **all five platforms**.
The [published RC](https://pub.dev/packages/linphone_sdk_flutter/versions/5.5.49-rc.1)
is available for testing and is not a stable release.

## License and provenance

Original project source is AGPL-3.0-only. This is an independent wrapper,
not a Belledonne Communications product. No SDK binaries are tracked.
Native integrations target upstream Liblinphone 5.5.49 from
[official channels](https://www.linphone.org/en/download/). Check the exact
binary and its third-party notices before redistribution, including with a
host app; the [SDK source license](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt)
and any separate vendor terms still apply. A separately licensed host app
does not get proprietary distribution rights from this wrapper.

## Advanced SDK access

[Expert SDK access](docs/NATIVE-API.md) documents three opt-in imports:

- `android_typed.dart`: generated Dart objects and enums for the pinned Android
  Java SDK, with an Android-owned Core and listener bridge.
- `native.dart`: raw C SDK bindings for supported Apple and desktop builds.
- `typed.dart`: a smaller typed desktop session for common SIP workflows.

The SDK catalogs record explicit exclusions. A compiled binding or exported
symbol does not certify device behavior, media, or every SDK feature.
