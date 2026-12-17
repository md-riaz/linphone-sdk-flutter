# Liblinphone C ABI for Dart

This package contains Dart FFI declarations generated from the pinned public
Liblinphone **5.5.49** C headers. It is an unofficial wrapper, not a new
SIP/media stack. Native SDK libraries are installed by the host or platform
adapter and are not shipped in this Dart package.

```dart
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';

final api = openLinphoneBindings(libraryPath: absoluteSdkLibraryPath);
final information = linphoneRuntimeInfo(api);
print(information);
```

Calling raw functions requires reading the matching upstream documentation.
FFI does not manage pointer ownership, callbacks, string lifetimes, SDK
initialization, thread affinity, or media/OS permissions for you. Installing
an SDK is not proof each optional symbol is exported on a given target.
The symbol and ABI coverage notes describe the auditable scope.

Most Flutter apps should use `linphone_sdk_flutter`. For expert usage from
Flutter, import `package:linphone_sdk_flutter/native.dart` and use
`openNativeLinphone()` so the platform and managed-core checks run. A raw
loader alone cannot provide the Java Android Context or guarantee the SDK's
Looper contracts; do not construct/use an Android core through the raw loader.

The wrapper is AGPL-3.0-only. Native SDK and optional component redistribution
rules still apply. See each adapter and the repo's SDK provenance notes.

Run `dart run example/main.dart /absolute/path/to/liblinphone` to inspect a
trusted installed SDK without constructing a Core. For a feature declared in
the headers but conditionally unavailable from a binary, guard calls with
`linphoneHasSymbol(api, 'linphone_…')`. The binding does not substitute a
different SDK build or silently emulate a missing symbol.

Regenerating the bindings requires the separate pinned ffigen project in the
repository checkout. That build-time project is not included in the pub archive.
