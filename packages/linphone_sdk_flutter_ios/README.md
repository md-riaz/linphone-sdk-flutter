# linphone_sdk_flutter_ios

iOS implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. The Swift syntax and SDK interfaces have been
checked, but the adapter has never been built with Xcode or run. Building,
registration, calls and audio on iOS are unverified.

## Requirements

- iOS 15.0 or newer as the app's deployment target
- Flutter 3.50 or newer with Swift Package Manager enabled, and the Xcode version
  that Flutter release recommends

CocoaPods is not supported.

## Setup

Add `NSMicrophoneUsageDescription` to `ios/Runner/Info.plist`. If the app talks to
a SIP server or media endpoint on the local network, also add
`NSLocalNetworkUsageDescription`.

Request microphone permission from a user action before dialing or answering. The
adapter checks it again for each call.

Do not enable background VoIP modes for this release; the adapter works in the
foreground only.

## Features and behavior

The adapter implements and reports every managed capability: `multiCall`,
`recording`, `doNotDisturb`, `conference`, `conferencePresence`,
`conferenceRecording`, `conferenceStatistics`, `audioDevices` and `transfer`.
It allows one account, eight concurrent calls and one local conference, owned by a
single Flutter engine.

- The SDK configuration is held in memory, so credentials are not written to a
  configuration file.
- After `unregister()`, the credentials are kept until the SDK reports a result,
  for up to six seconds. The adapter does not invent a `Cleared` event.
- TLS protects signalling, not media.
- Calls in one conference need different remote SIP addresses.
- A conference stays when one remote call is left. Earlier releases turned that
  call back into a normal call.

There is no video, PushKit, CallKit or background call delivery.

## Native SDK

Xcode resolves the official [Liblinphone iOS package](https://gitlab.linphone.org/BC/public/linphone-sdk-swift-ios/-/tags/5.5.49), pinned to
5.5.49. Swift Package Manager verifies the framework checksums in the
[upstream manifest](https://download.linphone.org/releases/ios/spm/linphone-sdk-swift-ios-5.5.49/Package.swift).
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
`Frameworks/linphone.framework/linphone`. To check
its export after a build:

```sh
xcrun nm -gU <sdk-image> | grep _linphone_factory_create_core_3
```

See [expert SDK access](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/NATIVE-API.md)
for details.

## Verify on a device

```sh
cd packages/linphone_sdk_flutter/example
flutter build ios --no-codesign
```

Then run the example on an iPhone with a disposable SIP account and a second
client. Check permission denial, registration, calls and audio in both
directions, mute, hang-up from either end, unregister and a second call. Test
TLS with a trusted certificate.
The
[runtime test protocol](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/RUNTIME-VERIFICATION.md)
has the full list.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has its own
[license](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt)
and component notices; this project does not grant a commercial SDK license.
Closed-source apps must resolve licensing for both the wrapper and Liblinphone.
See [third-party notices](THIRD_PARTY_NOTICES.md).
