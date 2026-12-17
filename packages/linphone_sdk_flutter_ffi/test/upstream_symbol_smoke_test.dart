import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';
import 'package:test/test.dart';

void main() {
  final path = Platform.environment['LINPHONE_TEST_LIBRARY'];
  test(
    'opens official Liblinphone and verifies representative C ABI symbols',
    () {
      final sdk = openLinphoneBindings(libraryPath: path);
      expect(linphoneRuntimeInfo(sdk).version, linphonePinnedVersion);
      final rawVersion = sdk.linphone_core_get_version();
      expect(rawVersion.cast<Utf8>().toDartString(), linphonePinnedVersion);
      final library = DynamicLibrary.open(path!);
      try {
        for (final symbol in [
          'linphone_factory_get',
          'linphone_core_set_network_reachable',
          'linphone_call_pause',
          'linphone_core_create_chat_room_6',
          'linphone_core_cbs_set_call_state_changed',
        ]) {
          expect(library.providesSymbol(symbol), isTrue, reason: symbol);
        }
      } finally {
        library.close();
      }
    },
    skip: path == null
        ? 'Set LINPHONE_TEST_LIBRARY to a trusted pinned SDK.'
        : false,
  );
}
