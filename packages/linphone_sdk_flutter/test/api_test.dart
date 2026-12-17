import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

final class FakeEngine extends LinphonePlatform {
  SipTransport? transport;
  @override
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
  }) async {
    this.transport = transport;
  }

  @override
  Stream<SipEvent> get events =>
      Stream.value(const SipEvent(SipEventKind.registration, 'Ok'));
}

void main() {
  test('facade defaults to TLS and exposes typed platform events', () async {
    final original = LinphonePlatform.instance;
    final fake = FakeEngine();
    LinphonePlatform.instance = fake;
    addTearDown(() => LinphonePlatform.instance = original);
    const sdk = LinphoneSdk();
    await sdk.register(
      identity: 'sip:100@example.test',
      registrar: 'sip:example.test',
      username: '100',
      password: 'fake-test-password',
    );
    expect(fake.transport, SipTransport.tls);
    expect((await sdk.events.first).kind, SipEventKind.registration);
  });
}
