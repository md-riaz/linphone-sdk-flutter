# linphone_sdk_flutter_android

Android implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. An arm64 APK has been built, but it has never
been run on a device. Registration, calls and audio on Android are unverified.

## Requirements

- Android API 24 or newer
- Java 17 for the Gradle build
- An ABI supported by both Flutter and the SDK (arm64-v8a, armeabi-v7a, x86_64)

## Setup

### Permissions

The plugin manifest declares `INTERNET`, `ACCESS_NETWORK_STATE`, `RECORD_AUDIO`
and `MODIFY_AUDIO_SETTINGS`. Call `requestMicrophonePermission()` from a
foreground Activity before dialing or answering.

The Liblinphone AAR also declares `CAMERA` and `FOREGROUND_SERVICE_CAMERA`. The
managed audio API uses neither. An audio-only app can remove them in its own
manifest, as the example does:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.CAMERA"
        tools:node="remove" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_CAMERA"
        tools:node="remove" />
</manifest>
```

### Gradle repositories

Gradle resolves the SDK from Belledonne's Maven repository, which the plugin
declares itself. If your project centralizes repositories
(`PREFER_SETTINGS` or `FAIL_ON_PROJECT_REPOS`), add it to your settings:

```kotlin
maven {
    url = uri("https://download.linphone.org/releases/android/maven_repository")
    content { includeGroup("org.linphone") }
}
```

`FAIL_ON_PROJECT_REPOS` also rejects the repositories declared by included
Flutter plugins. Use a mode that permits them, or adapt the plugin build script
locally.

## Features and behavior

The adapter implements and reports every managed capability: `multiCall`,
`recording`, `doNotDisturb`, `conference`, `conferencePresence`,
`conferenceRecording`, `conferenceStatistics`, `audioDevices` and `transfer`.
It allows one account, eight concurrent calls and one local conference.

- The SDK configuration is held in memory, and push is disabled. Events and
  errors on the Flutter channels do not include credentials.
- The registrar is also used as the outbound proxy.
- Calls in one conference need different remote SIP addresses.
- A conference stays when one remote call is left. Earlier releases turned that
  call back into a normal call.
- After `unregister()`, a `None` state means the local account is gone, not that
  the server confirmed it. A new account is refused while the previous one is
  still unregistering, for up to eight seconds.
- A recording path must be a new file in an existing writable directory, with
  `.wav` appearing only at the end of the full path. This applies to call and
  conference recording.
- TLS protects signalling, not media.

There is no video, push, background ringing or system call UI.

## Native SDK

The Gradle module pins `org.linphone:linphone-sdk-android:5.5.49` from the
[official Maven repository](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/).
The AAR is not included in this package. Its expected SHA-256 is
`8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1`. Do not
override the version; the adapter refuses to start with a different SDK.

## Expert access to the Java SDK

`package:linphone_sdk_flutter/android_typed.dart` exposes the vendor's Java API
as Dart objects, with its own Core on its own thread. Use either the managed
client or this API in a process, not both.

- The [SDK catalog](android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json)
  lists the supported signatures and callbacks, and the reason for each
  exclusion. Only those exact signatures can be called.
- Object handles are valid only in the session that created them. Release the
  ones you no longer need.
- APIs that take Java UI objects, such as a video `Surface`, are not available.
- Direct Dart FFI cannot create a Core on Android, because the C API needs an
  Android `Context`. `prepareNativeSdk` returns `ANDROID_FFI_CORE_UNSUPPORTED`.

See [expert SDK access](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/NATIVE-API.md)
for examples.

Maintainers can regenerate the catalog from the official AAR (needs the JDK's
`javap`) and check it on the JVM without starting the SDK:

```sh
python3 tool/generate_android_public_sdk.py /path/to/linphone-sdk-android-5.5.49.aar
tool/verify_android_public_sdk.sh /path/to/linphone-sdk-android-5.5.49.aar \
  "$ANDROID_HOME/platforms/android-36/android.jar"
```

## Verify on a device

Run the example with two disposable accounts on a test SIP server. Check
permission denial and grant, registration, calls in both directions, two-way
audio, mute, hang-up, unregister and a second session. Report the Android
version, ABI and transport. The
[runtime test protocol](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/RUNTIME-VERIFICATION.md)
has the full list.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has separate terms: the
[source tag](https://github.com/BelledonneCommunications/linphone-sdk/tree/5.5.49)
contains the AGPLv3 text, while the
[Maven POM](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/linphone-sdk-android-5.5.49.pom)
labels the artifact GPLv3. Check the terms that apply before distributing a
binary. Closed-source apps must resolve licensing for both the wrapper and
Liblinphone. See [third-party notices](THIRD_PARTY_NOTICES.md).
