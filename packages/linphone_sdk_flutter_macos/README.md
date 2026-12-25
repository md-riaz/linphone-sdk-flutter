# linphone_sdk_flutter_macos

macOS implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. The Swift syntax and SDK interfaces have been
checked, but the adapter has never been built with Xcode or run. Building,
registration, calls and audio on macOS are unverified.

## Requirements

- macOS 13.0 or newer
- Flutter 3.50 or newer with Swift Package Manager enabled, and the Xcode version
  that Flutter release requires

CocoaPods is not supported.

## Setup

Add `NSMicrophoneUsageDescription` to `macos/Runner/Info.plist`. If the app talks
to a SIP server or media endpoint on the local network, also add
`NSLocalNetworkUsageDescription`. macOS 15 and newer may prompt for that access;
use an Apple-issued signing identity to test it reliably
([Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).

For a sandboxed app, add these entitlements to **both**
`macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:

```xml
<key>com.apple.security.device.audio-input</key>
<true/>
<key>com.apple.security.network.client</key>
<true/>
<key>com.apple.security.network.server</key>
<true/>
```

The client entitlement covers SIP registration. The server entitlement covers
inbound SIP connections and UDP media, which two-way audio needs even with SIP
over TLS.

Request microphone permission from a user action. A user who denied it can change
it in System Settings > Privacy & Security > Microphone.

## Features and behavior

The adapter implements and reports every managed capability: `multiCall`,
`recording`, `doNotDisturb`, `conference`, `conferencePresence`,
`conferenceRecording`, `conferenceStatistics`, `audioDevices` and `transfer`.
It allows one account, eight concurrent calls and one local conference, owned by a
single Flutter engine.

- The SDK configuration is held in memory, so credentials are not written to a
  configuration file.
- For TLS, the certificate must be trusted and match the registrar hostname.
- TLS protects signalling, not media.
- Calls in one conference need different remote SIP addresses.
- A conference stays when one remote call is left. Earlier releases turned that
  call back into a normal call.

There is no video or background call delivery.

## Native SDK

Xcode resolves the official [Liblinphone macOS package](https://gitlab.linphone.org/BC/public/linphone-sdk-swift-macos), pinned to
5.5.49. Swift Package Manager verifies the framework checksums in the
[upstream manifest](https://download.linphone.org/releases/macos/sdk/spm/linphone-sdk-swift-macos-5.5.49/Package.swift).
No SDK binaries are included in this package. Do not add a second copy of
`linphonesw` to the app target.

## Expert access to the C API

`package:linphone_sdk_flutter/native.dart` opens the C API of the embedded
framework through `openNativeLinphone()`. The call checks the linked SDK version
and its resources; it does not start a Core.

- Await the managed `shutdown()` first, then keep using expert mode for the
  life of the process. The two modes cannot run together.
- Call the API from the root isolate on the main thread, with Flutter's default
  merged UI and platform threads.
- If you call `linphone_core_iterate` yourself, disable the SDK's automatic
  iteration before starting the Core.
- Let Xcode embed the upstream frameworks whole. `linphone`, `belle-sip`,
  `belcard` and `bctoolbox` carry resources or helpers that the SDK needs, so
  do not rename, duplicate or copy them separately.
- Audio session, push, background modes and signing stay the app's
  responsibility.

The embedded image is
`Contents/Frameworks/linphone.framework/Versions/A/linphone`. To check
its export after a build:

```sh
xcrun nm -gU <sdk-image> | grep _linphone_factory_create_core_3
```

See [expert SDK access](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/NATIVE-API.md)
for details.

## Verify on a Mac

```sh
cd packages/linphone_sdk_flutter/example
flutter run -d macos
```

Use a disposable SIP account and a second client. Check registration, calls and
audio in both directions, mute, hang-up, unregister and repeated start and
shutdown. Also check the entitlements of the signed app.
The
[runtime test protocol](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/RUNTIME-VERIFICATION.md)
has the full list.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has its own
[license](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt)
and component notices; this project does not grant a commercial SDK license.
Closed-source apps must resolve licensing for both the wrapper and Liblinphone.
See [third-party notices](THIRD_PARTY_NOTICES.md).
