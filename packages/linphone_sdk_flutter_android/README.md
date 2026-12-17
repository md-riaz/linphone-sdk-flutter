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
