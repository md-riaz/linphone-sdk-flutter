import 'dart:io';

import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';

void main(List<String> arguments) {
  if (arguments.length != 1) {
    stderr.writeln(
      'Usage: dart run example/main.dart /absolute/path/to/liblinphone',
    );
    exitCode = 64;
    return;
  }
  final sdk = openLinphoneBindings(libraryPath: arguments.single);
  final info = linphoneRuntimeInfo(sdk);
  stdout.writeln('Liblinphone ${info.version}');
  stdout.writeln('JNI entry point: ${info.hasJniEntrypoint}');
  for (final symbol in [
    'linphone_factory_get',
    'linphone_call_pause',
    'linphone_core_create_chat_room_6',
    'linphone_core_cbs_set_call_state_changed',
    'linphone_core_get_call_history_for_address',
  ]) {
    stdout.writeln(
      '$symbol: ${linphoneHasSymbol(sdk, symbol) ? 'exported' : 'not exported'}',
    );
  }
}
