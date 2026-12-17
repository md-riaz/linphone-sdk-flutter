# Linphone SDK Flutter for Android

The Android adapter is selected automatically when your app depends on
`linphone_sdk_flutter`. This package is not a general app API; use the main
package's typed SIP client.

- Android API 24 or later. Gradle integration uses Java 17 source/target.
- One foreground SIP account and one audio call. Request Android microphone
  permission before calling or answering. No video, background alerts, push, or
  system calling UI. The configured registrar is also used as the outbound proxy.
- The adapter creates an in-memory Liblinphone configuration and disables push.
  Errors and state events on its Flutter channels do not include credentials.
- Registration is asynchronous. Wait for the SDK's `Ok` event. Unregistering
  requests the server operation; `None` means the local account is gone, not
  that the server confirmed it. Android may delay a new account briefly while
  the previous account is unregistering.
- TLS protects signaling only. Media encryption is a separate capability.

## Native dependency

The Gradle module resolves `org.linphone:linphone-sdk-android:5.5.49` from
[Belledonne's official Maven repository](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/).
Expected SHA-256 of the upstream AAR:
`8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1`.
The AAR is not shipped with this package. Resolve any SDK version conflicts
rather than overriding the pinned version, because the native bridge is tested
against that API. The AAR lists native libraries for arm64-v8a,
armeabi-v7a, x86_64, and x86; a host app must use an ABI also supported by its
Flutter engine.

If the host uses Gradle's centralized repositories
(`PREFER_SETTINGS` or `FAIL_ON_PROJECT_REPOS`), add the following Maven
repository to its repository policy. For `FAIL_ON_PROJECT_REPOS`, the host must
also switch to a repository mode permitting repositories declared by included
Flutter plugin projects, or adapt the plugin build script locally:

```kotlin
maven {
    url = uri("https://download.linphone.org/releases/android/maven_repository")
    content { includeGroup("org.linphone") }
}
```

## Public Android SDK access

The public Android session is a separate opt-in bridge over the vendor's
5.5.49 Java SDK, not direct Dart C FFI. It creates and starts its own Java
Core with the app Context, verifies the loaded SDK version, and owns the
Android HandlerThread and automatic iteration. All calls, event serialization,
handle release, and teardown run on that same Looper. Use either a managed
SIP session or a public SDK session, not both in one process.

The checked-in [SDK catalog](android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json)
is generated from the checksum-verified official AAR. It lists each supported
JVM signature, callback, enum, nullable argument, and excluded signature with
its reason. Dispatch is limited to those exact public Java signatures; it
cannot resolve arbitrary Java classes or use native pointers. Object handles
are valid only in the session that produced them. Release handles you no
longer need; unsubscribing and closing the session remove the native listeners.
The bridge does not dispatch borrowed JNI callback objects off the owner
Looper: it produces an explicit callback error if the vendor does so.

Native permission prompts are separate from SDK method invocation. Ask the
app host for microphone and, if needed and declared by the host, camera
permission before using media. APIs that require Java UI/platform objects
such as a video Surface are not represented by the wire value types. Catalog
coverage is not evidence that a device, SIP service, codec, UI surface, or
callback works with a particular host app.

The raw FFI preparation call `prepareNativeSdk` still returns
`ANDROID_FFI_CORE_UNSUPPORTED`. The official C API requires an Android Java
Context at Core creation; loading its exported symbols in Dart does not provide
that Context or a safe owner thread. See
[Liblinphone 5.5 initialization](https://download.linphone.org/releases/docs/liblinphone/5.5/c/group__group__initializing.html).
For the pinned vendor Java source, `AndroidPlatformHelper` inherits the Looper
on which the Core is constructed and posts automatic iteration to it. The
public Java bridge uses that ownership contract instead of sharing a raw
pointer with Dart.

To regenerate the catalog from the official AAR with JDK `javap` on PATH:

```sh
python3 tool/generate_android_public_sdk.py /path/to/linphone-sdk-android-5.5.49.aar
```

To verify all catalog identifiers and Android process owner fencing on the JVM
without initializing the SDK or making a call:

```sh
tool/verify_android_public_sdk.sh /path/to/linphone-sdk-android-5.5.49.aar   "$ANDROID_HOME/platforms/android-36/android.jar"
```

## Camera permission

The upstream AAR supports video and declares `CAMERA` and
`FOREGROUND_SERVICE_CAMERA`. The managed audio adapter does not request or use
either. The audio-only example removes both declarations in its **app**
manifest. An audio-only host can do the same with `tools:node="remove"` on each
`uses-permission`. Keep the declarations in hosts that need them for
independent camera features.

## Validate on a device

Run the federated package example on an Android device against two disposable
accounts on an isolated test SIP server. Verify microphone permission denial and
grant, successful registration, outgoing and incoming calls, two-way audio,
mute, hang-up, unregister, and SDK restart. Record Android version, ABI, and
transport in any report. Do not use production accounts.

## License

The wrapper is AGPL-3.0-only; the upstream SDK has its own terms and component
notices. The [5.5.49 source tag](https://github.com/BelledonneCommunications/linphone-sdk/tree/5.5.49)
contains the upstream AGPL text; the [Android artifact POM](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/linphone-sdk-android-5.5.49.pom)
labels its license GPLv3. Verify the matching distribution license and component
notices before distributing any combined binary.
