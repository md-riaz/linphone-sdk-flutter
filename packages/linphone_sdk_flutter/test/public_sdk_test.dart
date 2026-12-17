import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/public_sdk.dart';

void main() {
  final library = Platform.environment['LINPHONE_PUBLIC_TEST_LIBRARY'];
  test(
    'one public entry point loads the pinned standalone Linux backend',
    () async {
      final loaded = await LinphonePublicSdk.open(libraryPath: library);
      expect(loaded, isA<LinphoneCSdk>());
      final c = (loaded as LinphoneCSdk).bindings;
      final info = linphoneRuntimeInfo(c);
      expect(info.version, linphonePinnedVersion);
      expect(info.hasJniEntrypoint, isFalse);
      expect(linphoneHasSymbol(c, 'linphone_factory_create_core_3'), isTrue);
    },
    skip: !Platform.isLinux || library == null
        ? 'Set LINPHONE_PUBLIC_TEST_LIBRARY to a trusted non-JNI Linux SDK.'
        : false,
  );
}
