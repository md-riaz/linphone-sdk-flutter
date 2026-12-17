// SPDX-License-Identifier: AGPL-3.0-only
//
// No account, registration, dial, media call or external network is used.
// Validate a standalone Liblinphone 5.5.49 installation, not an SDK JNI JAR.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart';

void check(bool result, String message) {
  if (!result) throw StateError(message);
}

void main(List<String> arguments) {
  if (!Platform.isLinux || arguments.length != 1) {
    stderr.writeln(
      'Usage: dart run tool/smoke_public_linux.dart /absolute/path/liblinphone.so',
    );
    exitCode = 2;
    return;
  }

  final api = openLinphoneBindings(libraryPath: arguments.single);
  final info = linphoneRuntimeInfo(api);
  check(info.version == linphonePinnedVersion, 'The pinned SDK did not load.');
  check(
    !info.hasJniEntrypoint,
    'This is a Java/JNI SDK, not standalone Linux.',
  );

  final factory = api.linphone_factory_get();
  check(factory != nullptr, 'Could not load the native factory.');

  final rawConfig =
      '''
[sip]
sip_port=0
sip_tcp_port=0
sip_tls_port=0
sip_dtls_port=0
auto_net_state_mon=0
[storage]
uri=null
'''
          .toNativeUtf8();
  late final Pointer<LpConfig> config;
  try {
    config = api.linphone_config_new_from_buffer(rawConfig.cast<Char>());
  } finally {
    malloc.free(rawConfig);
  }
  check(config != nullptr, 'Could not create an in-memory config.');

  late final Pointer<LinphoneCore> core;
  try {
    core = api.linphone_factory_create_core_with_config_3(
      factory,
      config,
      nullptr,
    );
  } finally {
    api.linphone_config_unref(config);
  }
  check(core != nullptr, 'The standalone SDK could not allocate a Core.');

  var started = false;
  try {
    check(
      api.linphone_core_get_global_state(core) ==
          LinphoneGlobalState.LinphoneGlobalReady,
      'A newly allocated Core should be Ready without being started.',
    );
    api.linphone_core_set_network_reachable(core, 0);
    check(
      api.linphone_core_start(core) == 0,
      'The native Core could not start.',
    );
    started = true;
    api.linphone_core_iterate(core);
    check(
      api.linphone_core_get_global_state(core) ==
          LinphoneGlobalState.LinphoneGlobalOn,
      'The native Core did not enter its On state.',
    );
    check(
      api.linphone_core_is_network_reachable(core) == 0,
      'Core went online.',
    );
    check(
      api.linphone_core_get_account_list(core) == nullptr,
      'Unexpected SIP account.',
    );
    check(api.linphone_core_get_calls_nb(core) == 0, 'Unexpected SIP call.');

    api.linphone_core_stop(core);
    started = false;
    check(
      api.linphone_core_get_global_state(core) ==
          LinphoneGlobalState.LinphoneGlobalOff,
      'The native Core did not turn Off after stopping.',
    );
  } finally {
    if (started) api.linphone_core_stop(core);
    api.linphone_core_unref(core);
  }
  stdout.writeln(
    'PASS standalone Liblinphone ${info.version}: load, Core start/iterate/stop.',
  );
}
