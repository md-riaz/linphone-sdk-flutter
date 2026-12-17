/// One opt-in entry point for the expert Linphone SDK backends.
///
/// Android uses the upstream Java object API. Apple and desktop use the C ABI.
/// The backends intentionally do not pretend to offer identical signatures.
library;

import 'dart:io';

import 'android_typed.dart';
import 'native.dart';

export 'android_typed.dart';
export 'native.dart';

/// The expert backend selected for the current Flutter platform.
sealed class LinphonePublicSdk {
  const LinphonePublicSdk();

  /// Opens the Android Java Core or loads the native C ABI for other hosts.
  ///
  /// The C backend does not create a Core. Follow the upstream reference
  /// counting and thread-affinity rules when owning a C Core or its callbacks.
  /// Path overrides are available only on Linux and Windows.
  static Future<LinphonePublicSdk> open({
    String? libraryPath,
    String? assetRoot,
  }) async {
    if (Platform.isAndroid) {
      if (libraryPath != null || assetRoot != null) {
        throw ArgumentError(
          'The Android Java SDK uses the bundled vendor AAR.',
        );
      }
      return LinphoneJavaSdk(await openAndroidLinphone());
    }
    return LinphoneCSdk(
      await openNativeLinphone(libraryPath: libraryPath, assetRoot: assetRoot),
    );
  }
}

/// Android's typed Java object API, backed by an owned native Core.
final class LinphoneJavaSdk extends LinphonePublicSdk {
  const LinphoneJavaSdk(this.session);

  /// Close this session when done and cancel stream subscriptions.
  final AndroidLinphoneSession session;
}

/// The pinned C ABI on Windows, Linux, iOS, or macOS.
final class LinphoneCSdk extends LinphonePublicSdk {
  const LinphoneCSdk(this.bindings);

  /// Use the upstream C ownership rules; this object does not own a Core.
  final LiblinphoneBindings bindings;
}
