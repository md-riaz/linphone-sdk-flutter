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

## Direct native bindings on Android

Use the managed Dart SIP API on Android. The advanced native SDK preparation
call `prepareNativeSdk` returns `ANDROID_FFI_CORE_UNSUPPORTED` without opening,
creating, or interrupting a Core. Discoverable C symbols in `liblinphone.so`
are **not** evidence that a Core can safely be created from Dart FFI.

[Liblinphone 5.5 initialization](https://download.linphone.org/releases/docs/liblinphone/5.5/c/group__group__initializing.html)
requires an Android Java `Context` for native Core construction and describes
its API as not thread-safe. In the official 5.5.49 Android source archive,
`Factory` loads the libraries through Java, and `AndroidPlatformHelper` binds
SDK work and iteration to the Core's owner Looper. Dart's FFI call thread
does not provide this Android Looper contract. Integer addresses or Dart
objects cannot substitute for a valid Android JNI Context.

A future advanced Android bridge would have to construct and own the Core
using the app's Java context, serialize all SDK operations and iteration on
the same Looper, and manage callbacks and native references there. It must
also arbitrate process-wide ownership against the managed adapter. Turning
off auto-iteration alone does not remove the Android helper's Looper callbacks.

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
