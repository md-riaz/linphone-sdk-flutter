import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';

import 'session_mode.dart';

/// Opens the upstream C API for expert access on the app's main isolate.
///
/// The managed Flutter client and advanced API cannot share a core. After
/// [openNativeLinphone], keep using advanced mode for the process lifetime.
/// Platform preparation does not provision SIP accounts or start a call.
Future<LiblinphoneBindings> openNativeLinphone({
  String? libraryPath,
  String? assetRoot,
}) async {
  if (Platform.isAndroid) {
    throw UnsupportedError(
      'Android cannot create a Liblinphone Core through direct Dart C FFI. '
      'Use the Android Java SDK bridge or the managed LinphoneSdk.',
    );
  }
  final apple = Platform.isIOS || Platform.isMacOS;
  if (apple && (libraryPath != null || assetRoot != null)) {
    throw ArgumentError(
      'Apple Flutter builds must use the linked Linphone SwiftPM framework.',
    );
  }
  if (apple) _requireAppleMainThread();
  // Reserve synchronously, before awaiting native platform setup.
  linphoneSdkMode.claimAdvanced();
  if (apple) {
    const channel = MethodChannel('linphone_sdk_flutter/methods');
    final sdkImage = await channel.invokeMethod<String>('prepareNativeSdk');
    _requireAppleMainThread();
    if (sdkImage == null || !sdkImage.startsWith('/')) {
      throw LinphoneLoadException(
        'The Apple host did not identify its embedded Liblinphone SDK image.',
      );
    }
    return openLinphoneBindings(libraryPath: sdkImage);
  }
  return openLinphoneBindings(libraryPath: libraryPath, assetRoot: assetRoot);
}

void _requireAppleMainThread() {
  final onMainThread =
      ServicesBinding.rootIsolateToken != null &&
      ffi.DynamicLibrary.process()
              .lookupFunction<ffi.Int Function(), int Function()>(
                'pthread_main_np',
              )() !=
          0;
  if (!onMainThread) {
    throw UnsupportedError(
      'Apple native SDK access requires the root Flutter isolate on the '
      'host main thread. Use the default merged Flutter UI/platform threads.',
    );
  }
}
