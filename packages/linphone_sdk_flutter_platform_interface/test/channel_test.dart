import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.test/methods');
  const events = EventChannel('linphone.test/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  const codec = StandardMethodCodec();

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'requestMicrophonePermission' ? true : null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(methods, null));

  test(
    'sends registration and foreground call commands with stable wire keys',
    () async {
      final engine = MethodChannelLinphone(methods: methods);
      await engine.register(
        identity: 'sip:100@example.test',
        registrar: 'sip:example.test:5061',
        username: '100',
        password: 'fake-test-password',
        transport: SipTransport.tls,
      );
      expect(await engine.requestMicrophonePermission(), true);
      await engine.dial('sip:101@example.test');
      await engine.answer();
      await engine.setMicrophoneMuted(true);
      await engine.hangUp();
      await engine.unregister();
      await engine.shutdown();
      expect(calls.map((c) => c.method), [
        'register',
        'requestMicrophonePermission',
        'dial',
        'answer',
        'mute',
        'hangUp',
        'unregister',
        'shutdown',
      ]);
      expect(calls.first.arguments, {
        'identity': 'sip:100@example.test',
        'registrar': 'sip:example.test:5061',
        'username': '100',
        'password': 'fake-test-password',
        'transport': 'tls',
      });
      expect(calls[2].arguments, {'uri': 'sip:101@example.test'});
      expect(calls[4].arguments, {'muted': true});
    },
  );

  test(
    'keeps native events broadcast and translates event categories',
    () async {
      final engine = MethodChannelLinphone(nativeEvents: events);
      const eventMethods = MethodChannel('linphone.test/events');
      final subscriptions = <String>[];
      messenger.setMockMethodCallHandler(eventMethods, (call) async {
        subscriptions.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(eventMethods, null));
      final first = engine.events.first;
      final second = engine.events.first;
      await Future<void>.delayed(Duration.zero);
      await messenger.handlePlatformMessage(
        events.name,
        codec.encodeSuccessEnvelope({
          'kind': 'call',
          'state': 'StreamsRunning',
        }),
        (_) {},
      );
      expect((await first).kind, SipEventKind.call);
      expect((await second).state, 'StreamsRunning');
      expect(subscriptions, ['listen', 'cancel']);
    },
  );

  test(
    'reports invalid native event data rather than silently mutating state',
    () async {
      final engine = MethodChannelLinphone(nativeEvents: events);
      const eventMethods = MethodChannel('linphone.test/events');
      messenger.setMockMethodCallHandler(eventMethods, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(eventMethods, null));
      final bad = expectLater(engine.events.first, throwsFormatException);
      await Future<void>.delayed(Duration.zero);
      await messenger.handlePlatformMessage(
        events.name,
        codec.encodeSuccessEnvelope({'kind': 'call', 'state': 3}),
        (_) {},
      );
      await bad;
    },
  );
}
