# linphone_sdk_flutter_ffi

Dart FFI bindings for the public C API of Liblinphone **5.5.49**, used by
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter). This is
an unofficial project, not affiliated with Belledonne Communications.

Most apps should use `linphone_sdk_flutter`, which manages the SDK for you. For
raw access from Flutter, import `package:linphone_sdk_flutter/native.dart` and
call `openNativeLinphone()`; it adds the platform and ownership checks that this
package cannot make.

**Status:** release candidate. The bindings are generated from the pinned
headers and compared with the exports of official SDK binaries. That does not
show that each function works on a device.

## Usage

You must provide the native SDK; this package does not include it.

```dart
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';

void inspect(String absoluteSdkLibraryPath) {
  final api = openLinphoneBindings(libraryPath: absoluteSdkLibraryPath);
  print(linphoneRuntimeInfo(api).version);

  if (linphoneHasSymbol(api, 'linphone_core_create_chat_room_6')) {
    // Safe to look up this optional function.
  }
}
```

`openLinphoneBindings` rejects any SDK version other than 5.5.49. To inspect an
installed SDK without creating a Core:

```sh
dart run example/main.dart /absolute/path/to/liblinphone.so
```

## Limitations

- FFI does not manage pointer ownership, callbacks, string lifetimes, thread
  affinity or OS permissions. Follow the
  [upstream documentation](https://download.linphone.org/releases/docs/liblinphone/5.5/c/).
- SDK builds can omit functions that the headers declare. Check optional ones
  with `linphoneHasSymbol`.
- Do not create an Android Core through this package. It needs a Java `Context`
  and the SDK's owner thread; use `linphone_sdk_flutter` on Android.

## Coverage and regeneration

[tool/README.md](tool/README.md) lists the declarations covered and excluded,
and [tool/NATIVE-EXPORT-GATE.md](tool/NATIVE-EXPORT-GATE.md) describes the export
audit. Regenerating the bindings needs the ffigen project from a
[repository checkout](https://github.com/md-riaz/linphone-sdk-flutter/tree/main/packages/linphone_sdk_flutter_ffi/tool/ffigen);
it is not part of the published package.

## License

The bindings are [AGPL-3.0-only](LICENSE). Liblinphone and its optional
components have separate terms. Closed-source apps must resolve licensing for
both the wrapper and Liblinphone. See
[third-party notices](THIRD_PARTY_NOTICES.md).
