# Linphone SDK Flutter: iOS

This is the endorsed iOS implementation of `linphone_sdk_flutter`. Add the
main package to your app; Flutter selects this package automatically. The
plugin is independent and is not an official Belledonne Communications product.

## Build requirements

- Flutter 3.50 or newer with Swift Package Manager integration, and its
  recommended Xcode version. The app's minimum iOS deployment target must
  be 15.0 or newer.
- Xcode resolves the official
  [Liblinphone iOS package, exactly 5.5.49](https://gitlab.linphone.org/BC/public/linphone-sdk-swift-ios/-/tags/5.5.49).
  Flutter's generated `FlutterFramework` package supplies the Flutter module.
  Do not add another copy of `linphonesw` in the application target.
- SwiftPM verifies the upstream XCFramework checksums in the official
  [5.5.49 manifest](https://download.linphone.org/releases/ios/spm/linphone-sdk-swift-ios-5.5.49/Package.swift).
  No SDK binaries are distributed in this Dart package. CocoaPods is not a
  supported integration path for this adapter.

Add a user-facing `NSMicrophoneUsageDescription` to the host app's
`ios/Runner/Info.plist`. For a SIP server or RTP target on the local network,
include a user-facing `NSLocalNetworkUsageDescription` and allow the
permission if iOS asks. Public SIP hosts do not require that local-network
permission merely because they use SIP. Request microphone permission from
a user action before dial or answer; the plugin checks it again on each action.

## Scope and test checklist

This adapter targets a single Flutter engine and supports one SIP account,
one foreground audio call, incoming
and outgoing call states, answering, hang-up and microphone mute. Server and
identity take explicit SIP/SIPS URIs; use an explicit port when it differs
from the protocol default. There is no background call delivery, CallKit,
PushKit, video, conferencing or recording. The app should not advertise
iOS background VoIP capabilities for this foreground-only release.

For release testing, build the example on macOS:

```sh
cd packages/linphone_sdk_flutter/example
flutter build ios --no-codesign
```

Run the example on a supported physical iPhone with test credentials and a
disposable SIP peer. Confirm registration and unregistration, denied microphone
permission, outbound and inbound audio in both directions, mute/unmute,
hang-up from either end, and a successful second call after cleanup. Test TLS
with a trusted server certificate. Do not use a production line. No calls or
credentials are bundled with this adapter.

Liblinphone commands report local acceptance, not completion on the network;
consume its registration and call state events. During unregistration the
adapter briefly holds the auth record to permit the SDK to complete the
unregister transaction. It never invents a `Cleared` event when the SDK did
not report one.

## Direct FFI from a Flutter app

Build with SwiftPM and let Xcode embed the upstream dynamic frameworks, not
just their executables. The iOS app-relative SDK image is
`Frameworks/linphone.framework/linphone`. The pinned upstream XCFrameworks include CA
and grammar resources in `linphone.framework`, `belle-sip.framework`, and
`belcard.framework`. `bctoolbox.framework` supplies the matching allocator and
list helpers. Do not rename, duplicate, or separately copy these frameworks.

The app-facing package's `openNativeLinphone()` verifies the linked 5.5.49
framework, required resources, and loader exports, then opens that exact
image. It does not search for an alternate SDK in the app process or start
another Core. Await a completed managed
`shutdown()` before opting in. After opening direct mode, keep it for the
life of the app process. Call direct APIs from the Flutter root isolate on
the merged Apple platform/UI thread; do not use them from a background
isolate or mix them with the managed Flutter client. If your code calls
`linphone_core_iterate` itself, disable SDK auto-iteration before starting
that Core so that only one loop drives it. Ask for microphone permission
with `LinphoneSdk().requestMicrophonePermission()` (this does not create
a managed Core). Raw API access does not configure the host's audio session,
background calling, push handling, or signing entitlements.

On the Apple build host, confirm the app contains the image above and verify
the export with `xcrun nm -gU <sdk-image> | grep _linphone_factory_create_core_3`.
Then cold-start the built app in direct mode and check that
`linphone_core_get_version` reports 5.5.49, a Core can start/iterate/stop, and
a subsequent managed registration is rejected. Inspecting official artifacts
on Linux does not verify Xcode integration, iOS simulator or device behavior,
or audio. Keep device-side SIP and two-way audio checks as release gates.

## Licensing

This adapter is provided under AGPL-3.0-only; see [LICENSE](LICENSE). The
[upstream SDK license](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt)
and notices apply separately to Liblinphone and its components. This package
does not grant a commercial or proprietary SDK license.
