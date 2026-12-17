# Expert SDK access

The project has four SDK access paths:

1. **`LinphoneSdk` managed Flutter client**: existing five-platform foreground
   SIP call interface. Host adapters own core startup, audio permissions, and
   events. Existing users retain this API.
2. **Typed Dart session**: a convenience layer for supported desktop FFI hosts.
   It does not rename or replace Liblinphone internals or claim Siprix feature
   parity. Keep the session on its owner isolate and drive iteration as documented.
3. **`linphone_sdk_flutter_ffi`**: standalone Dart C ABI declarations with
   upstream names. A Flutter app can opt in via
   `package:linphone_sdk_flutter/native.dart`. The caller can access more of
   the SDK than the convenience API exposes, including raw configuration, chat,
   events, conferencing and media functions wherever the SDK exports them.
   Raw access is not a cross-platform certification of each feature.
4. **Typed Android Java SDK**: import `android_typed.dart` for generated Core,
   Factory and SDK objects and enums. Import `android_sdk.dart` for the
   lower-level catalog and exact-descriptor dispatch. The Android plugin
   supplies the application Context and marshals calls to the SDK owner.


To select the expert backend from one Flutter app, import `public_sdk.dart`
and call `await LinphonePublicSdk.open()`. It returns a `LinphoneJavaSdk` with
an owned Android session, or a `LinphoneCSdk` with raw bindings. The C variant
does not start a core. For apps using only one backend, import it directly.

Use one core ownership mode in an app process. If switching from managed to
advanced, first await successful managed shutdown. After claiming advanced
mode, do not reactivate managed mode, use another isolate to bypass the guard,
or use raw pointers in the managed client. Handle borrowed vs owned references
according to upstream docs. Avoid synchronous native-to-Dart callbacks from
SDK worker threads. Build flags and missing native symbols may limit coverage.

## Binding surface and availability

The generator audits **3,857** annotated public Liblinphone declarations in
the pinned 5.5.49 headers. It emits **3,855** of them plus **3** BCToolbox list
and allocator helpers, for **3,858** actual symbol lookups. The two excluded
Liblinphone declarations use a variadic `va_list` callback that cannot be
exposed safely as the same Dart ABI. See the
[reproducible generator and audit](../packages/linphone_sdk_flutter_ffi/tool/README.md).

For the inspected official Android AAR (four architectures), Windows x64 DLL,
Ubuntu x64 JNI ELF and iOS/macOS framework slices, **3,841 of 3,858** lookups
are exported by each inspected target. The same 17 upstream header
declarations are missing from those exports. Use `linphoneHasSymbol()` when relying on optional
APIs. Symbol availability is not device execution or audio support.

## Platform verification

- **Windows/Linux:** supported loader paths are defined in the FFI package,
  with the SDK provisioned separately as before. Read each adapter's install
  and runtime resource notes. A local fixture or symbol check does not replace
  building/running on the real host and verifying a SIP call.
- **Apple:** `native.dart` requires the root Flutter isolate on the host
  main thread. It uses the exact app-embedded frameworks verified by native
  startup, not a process-wide search. Keep the default
  [merged UI/platform threads](https://docs.flutter.dev/release/breaking-changes/macos-windows-merged-threads).
  iOS 15+ and macOS 13+ are the supported targets. The hosted Apple build was
  blocked before Xcode ran; device/runtime and media checks remain required.
- **Android:** the advanced layer uses the vendor's public Java API. Direct
  Dart C FFI cannot provide the Android Core context and host integration,
  even when the AAR exports a C symbol. Use the Android SDK bridge instead.
- **Web/UWP:** not in scope.

No code or native binaries are borrowed from Siprix. Its approach informs the
public API design, not the SIP engine. Neither this layer nor the older example
includes PBXBD code, credentials, or service endpoints.

## Typed desktop workflow

For an app with the standalone pinned desktop SDK installed, import
`package:linphone_sdk_flutter/typed.dart`, then:

```dart
final session = await LinphoneCoreSession.open();
final tick = Timer.periodic(
  LinphoneCoreSession.iterationInterval,
  (_) => session.iterate(),
);
try {
  final account = session.register(
    LinphoneAccountConfig(
      identity: 'sip:100@example.test',
      registrar: 'sip:example.test:5061',
      username: '100',
      password: passwordFromYourApp,
    ),
  );
  // Continue iterating and observe account.state before dialling.
  // Read session.calls to find an incoming call and answer it.
} finally {
  // In a real app, perform this when the user closes the SIP session.
  tick.cancel();
  await session.close();
}
```

Import `dart:async` for `Timer`. The typed session owns its native references.
It currently exposes snapshots and state getters, not native callback streams.
The existing managed client still provides registration and call event streams.

## Typed Android workflow

```dart
import 'package:linphone_sdk_flutter/android_typed.dart';

final catalog = await describeAndroidLinphone();
final sdk = await openAndroidLinphone();
try {
  final version = await sdk.javaCore.getVersion();
  assert(version == catalog.sdkVersion);
  final address = await sdk.javaFactory.createAddress('sip:demo@example.test');
  if (address != null) {
    try {
      final uri = await address.asStringUriOnly();
      print(uri); // Parses locally; this example sends no SIP requests.
    } finally {
      await address.disposeHandle();
    }
  }
} finally {
  await sdk.close();
}
```

Wait for managed shutdown before opening the Java SDK. Do not use the managed
client again in the same app process. To receive callbacks, listen to
`sdk.events` before calling `javaCore.listenNative()` (or subscribing to another
supported object); use the returned ID to unsubscribe and cancel the Dart
stream subscription when finished. Callback names use pinned Java descriptors.
Handles cannot be passed across sessions, and closing invalidates all of them.
To request media permissions, use the bridge's permission methods from a
foreground Activity.

The versioned [Java catalog](../packages/linphone_sdk_flutter_android/android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json)
lists operations, listener signatures, enum names, exclusions and their
reasons. Generated Dart classes use exact upstream names except when a
reserved Dart name or an overload needs a distinct identifier. Enum values
are serialized by their upstream names. Java reference results are nullable.
Lifecycle operations owned by the bridge, raw pointers, application-supplied
Java objects, and unsupported JNI glue are not forwarded. The catalog records
that boundary; it does not equate the Java and C API surfaces.

To reproduce the typed Android output after regenerating the Java catalog:
`python3 tool/generate_android_dart_api.py` with the pinned Dart toolchain
on PATH; append `--check` to verify the committed source. For an Android
device smoke test, run `flutter run -t lib/android_sdk_smoke.dart` from
the example package. This checks real Core creation, version, local URI parsing
and teardown without registering an account. Test SIP, audio/video, permissions
and callbacks separately on hardware.
