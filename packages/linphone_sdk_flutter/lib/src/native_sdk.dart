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
      'Advanced Android FFI core creation requires a serialized Java/JNI '
      'bridge and Android Context. Use the managed LinphoneSdk on Android.',
    );
  }
  final apple = Platform.isIOS || Platform.isMacOS;
  if (apple && (libraryPath != null || assetRoot != null)) {
    throw ArgumentError(
      'Apple Flutter builds must use the linked Linphone SwiftPM framework.',
    );
  }
  // Reserve synchronously, before awaiting native platform setup.
  linphoneSdkMode.claimAdvanced();
  if (apple) {
    const channel = MethodChannel('linphone_sdk_flutter/methods');
    await channel.invokeMethod<void>('prepareNativeSdk');
  }
  return openLinphoneBindings(libraryPath: libraryPath, assetRoot: assetRoot);
}
