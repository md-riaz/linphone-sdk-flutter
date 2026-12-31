import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter/src/session_mode.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

final class FakeEngine extends LinphonePlatform {
  SipTransport? transport;
  final commands = <String>[];
  Future<void> Function()? onShutdown;

  @override
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
  }) async {
    commands.add('register');
    this.transport = transport;
  }

  @override
  Future<void> hangUp() async => commands.add('hangUp');

  @override
  Future<bool> requestMicrophonePermission() async {
    commands.add('microphone');
    return true;
  }

  @override
  Future<void> shutdown() async {
    commands.add('shutdown');
    await onShutdown?.call();
  }

  @override
  Stream<SipEvent> get events =>
      Stream.value(const SipEvent(SipEventKind.registration, 'Ok'));
}

void main() {
  const sdk = LinphoneSdk();
  late FakeEngine fake;

  Future<void> register() => sdk.register(
    identity: 'sip:100@example.test',
    registrar: 'sip:example.test',
    username: '100',
    password: 'fake-test-password',
  );

  setUp(() {
    final original = LinphonePlatform.instance;
    fake = FakeEngine();
    LinphonePlatform.instance = fake;
    addTearDown(() => LinphonePlatform.instance = original);
  });

  test('exposes version diagnostics without opening a native Core', () {
    final info = LinphoneSdk.buildInfo;
    expect(info.pinnedNativeSdkVersion, matches(r'^\d+\.\d+\.\d+$'));
    expect(
      info.packageVersion.split(RegExp(r'[-+]')).first,
      info.pinnedNativeSdkVersion,
    );
    expect(fake.commands, isEmpty);
  });

  test('facade defaults to TLS and exposes typed platform events', () async {
    await register();
    expect(fake.transport, SipTransport.tls);
    expect((await sdk.events.first).kind, SipEventKind.registration);
    expect(await sdk.requestMicrophonePermission(), isTrue);
    await sdk.shutdown();
  });

  test(
    'facades share one shutdown and fence commands until it finishes',
    () async {
      final nativeShutdown = Completer<void>();
      fake.onShutdown = () => nativeShutdown.future;
      final first = sdk.shutdown();
      const other = LinphoneSdk();
      final second = other.shutdown();
      try {
        expect(second, same(first));
        expect(linphoneSdkMode.claimAdvanced, throwsStateError);
        await expectLater(other.hangUp(), throwsStateError);
        await expectLater(
          other.requestMicrophonePermission(),
          throwsStateError,
        );
        await expectLater(register(), throwsStateError);
        expect(fake.commands, ['shutdown']);
      } finally {
        nativeShutdown.complete();
        await Future.wait([first, second]);
      }
      await register();
      expect(fake.commands, ['shutdown', 'register']);
      await sdk.shutdown();
    },
  );

  test('failed shutdown retains ownership and can be retried', () async {
    await register();
    fake.onShutdown = () async => throw StateError('native stop failed');
    await expectLater(sdk.shutdown(), throwsStateError);
    expect(linphoneSdkMode.claimAdvanced, throwsStateError);
    fake.onShutdown = null;
    await sdk.shutdown();
    await register();
    await sdk.shutdown();
    expect(fake.commands, [
      'register',
      'shutdown',
      'shutdown',
      'register',
      'shutdown',
    ]);
  });
}
