# Linphone SDK Flutter

Unofficial Flutter plugin for SIP audio calling using
[Liblinphone](https://www.linphone.org/en/liblinphone-voip-sdk/).
The first release targets Android, iOS, Windows desktop, macOS and Linux
together. Web and Windows UWP are not targeted. This checkout is for review;
no package has been published by this project.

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

The managed API covers one foreground SIP account and audio call at a time:
register/unregister, dial/answer/hang up, mute and registration/call events.
Video, push/CallKit, background ringing, call recording and transfers are not
part of the managed API. Expert SDK access is separate. See individual adapter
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
The Windows and Linux setup steps are described in the adapter directories.

The [release checklist](docs/RELEASE.md) differentiates code, build and live
audio validation. No package should be released until **all five platforms**
meet it.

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
