# Getting started

Install the [published release candidate](https://pub.dev/packages/linphone_sdk_flutter/versions/5.5.49-rc.2)
in a Flutter app:

```sh
flutter pub add linphone_sdk_flutter:5.5.49-rc.2
```

Install only this package. Its dependencies select the native adapter.
Flutter 3.50.3 / Dart 3.14.3 is the reproducible RC test toolchain, not a
guarantee that every engine in the declared version range is suitable. This is
a release candidate; check [what has been tested](VALIDATION.md) before relying
on a platform.

| Target | Native SDK setup |
| --- | --- |
| Android | [Maven dependency and permissions](../packages/linphone_sdk_flutter_android/README.md) |
| iOS | [SwiftPM, signing and microphone permission](../packages/linphone_sdk_flutter_ios/README.md) |
| macOS | [SwiftPM and app sandbox configuration](../packages/linphone_sdk_flutter_macos/README.md) |
| Windows x64 | [Official SDK provisioning and desktop build](../packages/linphone_sdk_flutter_windows/README.md) |
| Linux | [Build and point to the standalone SDK](../packages/linphone_sdk_flutter_linux/README.md) |

Subscribe to events before registering a disposable SIP account. Wait for
registration `Ok` before dialing. Use `StreamsRunning` rather than a
successful method return to tell when media is active. Call `shutdown()`
when done with the Core. Start with the [managed API](MANAGED-API.md) and
[softphone recipe](SOFTPHONE.md); use [expert bindings](NATIVE-API.md) only
when you need direct SDK access.

## Linux: Flutter 3.50.x dial crash

If desktop Linux aborts on dial with `std::out_of_range`, check the Flutter
engine version first. This was reproduced on Flutter 3.50.3 with the published
RC. A Flutter engine symbol conflict prevents Liblinphone from catching an
internal C++ exception; changing a SIP identity, password, or transport does
not address this crash. See [Flutter #196402](https://github.com/flutter/flutter/issues/196402)
and [the upstream fix](https://github.com/flutter/flutter/pull/196451).

The fix is merged on Flutter's master branch; the 3.50.1 to 3.50.3 releases do
not include it. Prefer a stable Flutter version that includes the fix, and
retest before shipping. Until then, the following **app-local workaround**
passed the loopback SIP test on Linux x64 with Flutter 3.50.3.
Add it after `add_executable` in your app's `linux/runner/CMakeLists.txt`,
so the system unwinder loads before Flutter. Rebuild the Linux runner.

```cmake
target_link_options(${BINARY_NAME} PRIVATE
  "LINKER:--push-state,--no-as-needed,-lgcc_s,--pop-state")
```

The example app in this repository does not include the workaround either. Do not
apply it to mobile, macOS or Windows. The wrapper does not inject
the workaround, patch Liblinphone, or change other applications' toolchains.

## Report a problem

Open a [GitHub issue](https://github.com/md-riaz/linphone-sdk-flutter/issues/new/choose)
with the Flutter and Liblinphone versions, OS and architecture, RC version,
API entry point, and sanitized state events. Do not include SIP credentials,
production endpoints, or call recordings. See the [validation matrix](VALIDATION.md)
for what has and has not been tested. Report vulnerabilities through the
[security policy](../SECURITY.md), not a public issue.
