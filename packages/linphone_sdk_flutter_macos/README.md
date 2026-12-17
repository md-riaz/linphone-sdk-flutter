# linphone_sdk_flutter_macos

The endorsed macOS implementation of the unofficial `linphone_sdk_flutter`
plugin. Depend on the app-facing package, not this implementation.

## Host setup

- macOS 13 or newer, Flutter 3.50 or newer, and the Xcode version required by
  your Flutter SDK. The plugin uses Flutter's Swift Package Manager integration;
  CocoaPods-only builds are not supported.
- Add `NSMicrophoneUsageDescription` with your app's explanation to
  `macos/Runner/Info.plist`. Request microphone permission only after a user
  action. If the user denies it, they can enable it under System Settings →
  Privacy & Security → Microphone.
- If the app accesses a registrar or media on a LAN, also set
  `NSLocalNetworkUsageDescription`. On macOS 15 and newer, allow Local Network
  access if prompted; use an Apple-issued signing identity for reliable testing
  of the permission. See [Apple TN3179][local-network].
- For a sandboxed app, add these entitlements to **both**
  `Runner/DebugProfile.entitlements` and `Runner/Release.entitlements`:

```xml
<key>com.apple.security.device.audio-input</key>
<true/>
<key>com.apple.security.network.client</key>
<true/>
<key>com.apple.security.network.server</key>
<true/>
```

The outbound network entitlement permits SIP registration. The inbound one
permits accepting inbound SIP connections and receiving UDP media. Normal
two-way RTP needs both sandbox network entitlements, even with SIP over TLS.
These entitlements do not override privacy, firewall or SIP registrar settings.

Flutter resolves the [upstream macOS SDK][sdk-repo] at **5.5.49**. No SDK
frameworks ship in this Flutter package. The upstream
[release manifest][sdk-manifest] records SHA-256 checksums for its archives.

## Scope

One account and one foreground audio call owned by a single Flutter engine. The plugin
does not add background call delivery, video, recording, an external audio
device picker, or automatic permission prompts. Network and service settings
come from the host app. For TLS, use a valid certificate trusted by the SDK
and a registrar hostname matching the certificate. Use a test SIP account
and a second client to verify two-way audio.

At the top level of the monorepo, use the example on a Mac:

```sh
cd packages/linphone_sdk_flutter/example
flutter pub get
flutter run -d macos
```

Before shipping, test a fresh build, registration, both call directions,
both audio directions, mute, hang-up, unregister, and repeated core
start/shutdown. Check the signed runner's microphone and sandbox entitlements.

## Direct FFI from a Flutter app

Build with SwiftPM and let Xcode embed the upstream dynamic frameworks, not
just their executables. The macOS app-relative SDK image is
`Contents/Frameworks/linphone.framework/Versions/A/linphone`. The pinned upstream XCFrameworks include CA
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

## License

The adapter is AGPL-3.0-only. The linked SDK is a separate upstream
dependency with its own [licensing terms][sdk-license]. This project does
not confer a commercial Linphone SDK license.

[sdk-repo]: https://gitlab.linphone.org/BC/public/linphone-sdk-swift-macos
[sdk-manifest]: https://download.linphone.org/releases/macos/sdk/spm/linphone-sdk-swift-macos-5.5.49/Package.swift
[sdk-license]: https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt
[local-network]: https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
