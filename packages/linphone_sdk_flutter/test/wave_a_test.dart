import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show LinphonePlatform, MethodChannelLinphone;

// A platform from before these operations.
final class _OlderEngine extends LinphonePlatform {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.wave_a/methods');
  const events = EventChannel('linphone.wave_a/events');
  const eventControl = MethodChannel('linphone.wave_a/events');
  const sip = LinphoneSdk();
  const call = SipCallId('c1');
  const turn = SipTurnServer(
    host: 'turn.example.test',
    username: 'lab',
    password: 'fake-turn-password',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final commands = <MethodCall>[];
  final subscriptions = <String>[];
  final replies = <String, Object?>{};

  setUp(() {
    final previous = LinphonePlatform.instance;
    LinphonePlatform.instance = MethodChannelLinphone(
      methods: methods,
      nativeEvents: events,
    );
    commands.clear();
    subscriptions.clear();
    replies.clear();
    messenger.setMockMethodCallHandler(methods, (command) async {
      commands.add(command);
      return replies[command.method];
    });
    messenger.setMockMethodCallHandler(eventControl, (command) async {
      subscriptions.add(command.method);
      return null;
    });
    addTearDown(() {
      LinphonePlatform.instance = previous;
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(eventControl, null);
    });
  });

  List<List<Object?>> sent() => [
    for (final command in commands) [command.method, command.arguments],
  ];

  Future<void> emit(Object? event) => messenger.handlePlatformMessage(
    events.name,
    const StandardMethodCodec().encodeSuccessEnvelope(event),
    (_) {},
  );

  Future<void> register({String? proxy, Map<String, String>? headers}) =>
      sip.register(
        identity: 'sip:100@example.test',
        registrar: 'sip:example.test',
        username: '100',
        password: 'fake-test-password',
        outboundProxy: proxy,
        headers: headers,
      );

  const account = {
    'identity': 'sip:100@example.test',
    'registrar': 'sip:example.test',
    'username': '100',
    'password': 'fake-test-password',
    'transport': 'tls',
  };

  test('sends stable wire arguments', () async {
    await sip.setLogLevel(SipLogLevel.debug);
    await sip.setLogLevel(null);
    await sip.setMediaEncryption(SipMediaEncryption.dtlsSrtp);
    await sip.setMediaEncryption(SipMediaEncryption.srtp, mandatory: true);
    await sip.setNatPolicy(iceEnabled: true, turnServer: turn);
    await sip.setAudioProcessing(noiseSuppression: false);
    await sip.setAudioProcessing(echoCancellation: true, automaticGain: true);
    await sip.setSpeakerGain(-6);
    await sip.setCallSpeakerMuted(call, true);
    await sip.setDtmfMode(SipDtmfMode.sipInfo);
    await sip.setTlsPolicy();
    await sip.setTlsPolicy(
      rootCertificatesPath: '/tmp/ca.pem',
      verifyServer: false,
    );
    await sip.setAudioDevices(
      callId: call,
      outputId: const SipAudioDeviceId('d1'),
    );
    await sip.setAudioDevices(inputId: const SipAudioDeviceId('d2'));
    expect(sent(), [
      [
        'setLogLevel',
        {'level': 'debug'},
      ],
      ['setLogLevel', <String, Object?>{}],
      [
        'setMediaEncryption',
        {'encryption': 'dtlsSrtp', 'mandatory': false},
      ],
      [
        'setMediaEncryption',
        {'encryption': 'srtp', 'mandatory': true},
      ],
      [
        'setNatPolicy',
        {
          'iceEnabled': true,
          'turnHost': 'turn.example.test',
          'turnPort': 3478,
          'turnUsername': 'lab',
          'turnPassword': 'fake-turn-password',
          'turnTransport': 'udp',
        },
      ],
      [
        'setAudioProcessing',
        {'noiseSuppression': false},
      ],
      [
        'setAudioProcessing',
        {'echoCancellation': true, 'automaticGain': true},
      ],
      [
        'setSpeakerGain',
        {'decibels': -6.0},
      ],
      [
        'setCallSpeakerMuted',
        {'callId': 'c1', 'muted': true},
      ],
      [
        'setDtmfMode',
        {'mode': 'sipInfo'},
      ],
      [
        'setTlsPolicy',
        {'verifyServer': true},
      ],
      [
        'setTlsPolicy',
        {'rootCertificatesPath': '/tmp/ca.pem', 'verifyServer': false},
      ],
      [
        'setAudioDevices',
        {'callId': 'c1', 'outputId': 'd1'},
      ],
      [
        'setAudioDevices',
        {'inputId': 'd2'},
      ],
    ]);
  });

  test('events listened to after logs still gets the replay', () async {
    // Native code sends the current state when it is listened to.
    messenger.setMockMethodCallHandler(eventControl, (command) async {
      subscriptions.add(command.method);
      if (command.method == 'listen') {
        scheduleMicrotask(() => emit({'kind': 'registration', 'state': 'Ok'}));
      }
      return null;
    });
    final entries = <SipLogEntry>[];
    final logs = sip.logs.listen(entries.add);
    await pumpEventQueue();
    final states = <SipEvent>[];
    final first = sip.events.listen(states.add);
    await pumpEventQueue();
    expect(states.map((event) => event.state), ['Ok']);
    await emit({'type': 'log', 'level': 'info', 'message': 'one', 'timeMs': 0});
    expect(entries.map((entry) => entry.message), ['one']);
    await first.cancel();
    expect(subscriptions, ['listen', 'cancel', 'listen']);
    await logs.cancel();
    expect(subscriptions.last, 'cancel');
  });

  test('routing and headers are sent only when given', () async {
    replies['addAccount'] = 'a1';
    replies['dialCall'] = 'c1';
    const headers = {'X-Lab': 'one: two'};
    final target = Uri.parse('sip:101@example.test');
    await register(headers: {});
    await register(proxy: 'sip:proxy.example.test;transport=tcp');
    await sip.addAccount(
      identity: 'sip:100@example.test',
      registrar: 'sip:example.test',
      username: '100',
      password: 'fake-test-password',
      headers: headers,
    );
    await sip.dialCall(target, headers: {});
    await sip.dialCall(
      target,
      headers: headers,
      accountId: const SipAccountId('a1'),
    );
    expect(sent(), [
      ['register', account],
      [
        'register',
        {...account, 'outboundProxy': 'sip:proxy.example.test;transport=tcp'},
      ],
      [
        'addAccount',
        {...account, 'headers': headers},
      ],
      [
        'dialCall',
        {'uri': 'sip:101@example.test'},
      ],
      [
        'dialCall',
        {'uri': 'sip:101@example.test', 'accountId': 'a1', 'headers': headers},
      ],
    ]);
  });

  test('invalid arguments never reach the native adapter', () async {
    final target = Uri.parse('sip:101@example.test');
    for (final invalid in <Future<Object?> Function()>[
      () => sip.setMediaEncryption(SipMediaEncryption.zrtp),
      () => sip.setMediaEncryption(SipMediaEncryption.none, mandatory: true),
      () => sip.setNatPolicy(turnServer: turn),
      () => sip.setNatPolicy(
        iceEnabled: true,
        turnServer: turn,
        stunServer: 'stun.example.test',
      ),
      for (final bad in const [
        SipTurnServer(host: 'a b', username: 'u', password: 'p'),
        SipTurnServer(host: 'h', port: 0, username: 'u', password: 'p'),
        SipTurnServer(host: 'h', port: 65536, username: 'u', password: 'p'),
        SipTurnServer(host: 'h', username: '', password: 'p'),
        SipTurnServer(host: 'h', username: 'u\n', password: 'p'),
        SipTurnServer(host: 'h', username: 'u', password: 'p\u0000'),
      ])
        () => sip.setNatPolicy(iceEnabled: true, turnServer: bad),
      for (final proxy in [
        'proxy.example.test',
        'http://example.test',
        'sip:',
        'sip:a\r\nX: 1',
      ])
        () => register(proxy: proxy),
      for (final headers in [
        {'From': 'x'},
        {'call-id': 'x'},
        {'AUTHORIZATION': 'x'},
        {'v': 'x'},
        {'Bad Name': 'x'},
        {'X-A:': 'x'},
        {'X-A\n': 'x'},
        {'': 'x'},
        {'X-A': 'x\r\nFrom: y'},
        {'X-A': 'x\u0000'},
      ]) ...[
        () => register(headers: headers),
        () => sip.dialCall(target, headers: headers),
      ],
      () => sip.getCallHeader(call, 'Bad Name'),
      () => sip.getCallHeader(const SipCallId(' '), 'X-A'),
      sip.setAudioProcessing,
      () => sip.setSpeakerGain(double.nan),
      () => sip.setCallSpeakerMuted(const SipCallId(''), true),
      () => sip.setTlsPolicy(rootCertificatesPath: 'ca.pem'),
      () => sip.setTlsPolicy(rootCertificatesPath: '/tmp/ca\n.pem'),
      () => sip.setAudioDevices(callId: call),
      () => sip.setAudioDevices(
        callId: const SipCallId(''),
        inputId: const SipAudioDeviceId('d1'),
      ),
    ]) {
      await expectLater(invalid(), throwsArgumentError);
    }
    expect(commands, isEmpty);
  });

  test('a TURN server never prints its password', () {
    expect('$turn', contains('turn.example.test:3478'));
    expect('$turn', isNot(contains(turn.password)));
  });

  test('reads call headers', () async {
    expect(await sip.getCallHeader(call, 'X-Lab'), isNull);
    replies['getCallHeader'] = 'value';
    expect(await sip.getCallHeader(call, 'X-Lab'), 'value');
    expect(commands.last.arguments, {'callId': 'c1', 'name': 'X-Lab'});
    replies['getCallHeader'] = 1;
    await expectLater(sip.getCallHeader(call, 'X-Lab'), throwsFormatException);
  });

  test('reads the new call, conference and statistics values', () async {
    const conference = {
      'id': 'm1',
      'state': 'Created',
      'joined': true,
      'callIds': ['c1', 'c2'],
    };
    replies['getConference'] = conference;
    final older = (await sip.getConference())!;
    expect(older.speakingCallIds, isNull);
    expect(older.localSpeaking, isNull);
    replies['getConference'] = {
      ...conference,
      'speakingCallIds': ['c2'],
      'localSpeaking': false,
    };
    final speaking = (await sip.getConference())!;
    expect(speaking.speakingCallIds, [const SipCallId('c2')]);
    expect(speaking.localSpeaking, isFalse);
    for (final bad in <String, Object?>{
      'speakingCallIds': 'c1',
      'localSpeaking': 1,
    }.entries) {
      replies['getConference'] = {...conference, bad.key: bad.value};
      await expectLater(sip.getConference(), throwsFormatException);
    }

    replies['getCalls'] = [
      {'id': 'c1', 'state': 'Paused', 'speakerMuted': true},
      {
        'id': 'c2',
        'state': 'End',
        'details': {
          'result': {'sipCode': 486, 'message': 'Busy Here'},
        },
      },
    ];
    final calls = await sip.getCalls();
    expect(calls.first.speakerMuted, isTrue);
    expect(calls.last.speakerMuted, isNull);
    expect(calls.last.details?.result?.message, 'Busy Here');

    replies['getCallStatistics'] = {'callId': 'c1'};
    final empty = await sip.getCallStatistics(call);
    expect([
      empty.receivedLevelDb,
      empty.sentLevelDb,
      empty.quality,
      empty.mediaEncryption,
    ], everyElement(isNull));
    replies['getCallStatistics'] = {
      'callId': 'c1',
      'receivedLevelDb': -18.5,
      'sentLevelDb': -40,
      'quality': 4.5,
      'mediaEncryption': 'zrtp',
    };
    final measured = await sip.getCallStatistics(call);
    expect(measured.receivedLevelDb, -18.5);
    expect(measured.sentLevelDb, -40.0);
    expect(measured.quality, 4.5);
    expect(measured.mediaEncryption, SipMediaEncryption.zrtp);
    for (final bad in <String, Object?>{
      'receivedLevelDb': '-18',
      'quality': true,
      'mediaEncryption': 'SRTP',
    }.entries) {
      replies['getCallStatistics'] = {'callId': 'c1', bad.key: bad.value};
      await expectLater(sip.getCallStatistics(call), throwsFormatException);
    }
  });

  test('log entries and state events share one native stream', () async {
    final states = <SipEvent>[];
    final logs = <SipLogEntry>[];
    final errors = <Object>[];
    final stateSubscription = sip.events.listen(states.add);
    final logSubscription = sip.logs.listen(logs.add, onError: errors.add);
    await Future<void>.delayed(Duration.zero);
    await emit({
      'type': 'log',
      'level': 'warning',
      'domain': 'liblinphone',
      'message': '',
      'timeMs': 1700000000000,
    });
    await emit({
      'kind': 'audioFault',
      'state': 'Failed',
      'audioFault': {'direction': 'output', 'code': '0x8889000A'},
    });
    await emit({
      'kind': 'audioFault',
      'state': 'Failed',
      'audioFault': {'direction': 'input'},
    });
    await Future<void>.delayed(Duration.zero);
    expect(subscriptions, ['listen']);
    expect(logs.single.level, SipLogLevel.warning);
    expect(logs.single.domain, 'liblinphone');
    expect(logs.single.message, isEmpty);
    expect(
      logs.single.time,
      DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
    );
    expect(states.map((event) => event.kind), [
      SipEventKind.audioFault,
      SipEventKind.audioFault,
    ]);
    expect(states.first.audioFault?.direction, SipAudioDirection.output);
    expect(states.first.audioFault?.code, '0x8889000A');
    expect(states.last.audioFault?.direction, SipAudioDirection.input);
    expect(states.last.audioFault?.code, isNull);

    const entry = {'type': 'log', 'level': 'info', 'message': 'm', 'timeMs': 1};
    for (final bad in <Map<String, Object?>>[
      {...entry, 'level': 'trace'},
      {...entry, 'message': 1},
      {...entry}..remove('timeMs'),
    ]) {
      await emit(bad);
    }
    await Future<void>.delayed(Duration.zero);
    expect(errors, everyElement(isFormatException));
    expect(errors, hasLength(3));
    expect(states, hasLength(2));
    await stateSubscription.cancel();
    await logSubscription.cancel();
    expect(subscriptions, ['listen', 'cancel']);
  });

  test('bad audio fault events are rejected', () async {
    final errors = <Object>[];
    final subscription = sip.events.listen((_) {}, onError: errors.add);
    await Future<void>.delayed(Duration.zero);
    for (final fault in <Object?>[
      null,
      {'direction': 'both'},
      {'direction': 'input', 'code': 5},
    ]) {
      await emit({
        'kind': 'audioFault',
        'state': 'Failed',
        'audioFault': ?fault,
      });
    }
    await Future<void>.delayed(Duration.zero);
    expect(errors, hasLength(3));
    expect(errors, everyElement(isFormatException));
    await subscription.cancel();
  });

  test('a platform without the new methods reports them unimplemented', () {
    LinphonePlatform.instance = _OlderEngine();
    final target = Uri.parse('sip:101@example.test');
    const headers = {'X-Lab': '1'};
    for (final missing in <Future<Object?> Function()>[
      () => sip.setLogLevel(null),
      () => sip.setMediaEncryption(SipMediaEncryption.none),
      () => sip.setNatPolicy(iceEnabled: true, turnServer: turn),
      () => register(headers: headers),
      () => sip.addAccount(
        identity: 'sip:100@example.test',
        registrar: 'sip:example.test',
        username: '100',
        password: 'fake-test-password',
        headers: headers,
      ),
      () => sip.dialCall(target, headers: headers),
      () => sip.getCallHeader(call, 'X-Lab'),
      () => sip.setAudioProcessing(echoCancellation: true),
      () => sip.setSpeakerGain(0),
      () => sip.setCallSpeakerMuted(call, true),
      () => sip.setDtmfMode(SipDtmfMode.rfc4733),
      sip.setTlsPolicy,
      () => sip.setAudioDevices(
        callId: call,
        inputId: const SipAudioDeviceId('d1'),
      ),
    ]) {
      expect(missing(), throwsUnimplementedError);
    }
    expect(() => sip.logs, throwsUnimplementedError);
  });
}
