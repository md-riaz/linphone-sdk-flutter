# Direct Dart SDK access

The project has three distinct layers:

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
and Ubuntu x64 JNI ELF, **3,841 of 3,858** lookups are exported by each
distribution. The same 17 upstream header declarations are missing from all
three inspected builds. Use `linphoneHasSymbol()` when relying on optional
APIs. Symbol availability is not device execution or audio support.

## Platform verification

- **Windows/Linux:** supported loader paths are defined in the FFI package,
  with the SDK provisioned separately as before. Read each adapter's install
  and runtime resource notes. A local fixture or symbol check does not replace
  building/running on the real host and verifying a SIP call.
- **Apple:** SwiftPM integration and lifecycle preparation are native steps.
  GitHub billing blocked the previous hosted runner before Xcode started.
  Simulator/device and hardware audio behavior remain unverified.
- **Android:** The managed client continues to use the upstream Java wrapper.
  A C header signature with a single context pointer does not make the core
  safe in Dart: Android requires a valid Java Context and access serialized
  on the SDK's owning Java Looper. Advanced Flutter core creation is rejected
  explicitly rather than launching an unsafe second core. A future parity
  adapter needs a generated native dispatcher with typed handles and callbacks
  for Android.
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

## What Android needs for API parity

Do not pass a Dart pointer as an Android `Context`, nor assume that the
Flutter Dart isolate runs on the same thread as a Java SDK object. The pinned
AAR already exposes the upstream Java SDK and JNI entry points. A viable
next implementation is to generate the Android bridge from that AAR's
public Java signatures (see [JNIgen](https://pub.dev/packages/jnigen)).
Use the Android application Context from the Flutter embedding and create
the Linphone Core on a Java Looper whose lifetime the plugin controls.
Marshal each operation to that same Looper, keep Java objects in a typed
handle registry, copy results into Dart, and send callback DTOs to the
Flutter platform thread. Never block one thread waiting for a callback on
the other. See [JNIgen threading guidance](https://pub.dev/documentation/jnigen/latest/topics/Threading-topic.html).

This should be a generated, allowlisted dispatcher, not arbitrary JNI
reflection or pointer invocation. Gate rollout on device checks of
registration, inbound/outbound audio, lifecycle cleanup, and callback
delivery across activity transitions.
