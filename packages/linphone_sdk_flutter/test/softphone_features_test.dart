import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show LinphonePlatform, MethodChannelLinphone;

// A platform from before these operations.
final class _OlderEngine extends LinphonePlatform {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.softphone/methods');
  const sip = LinphoneSdk();
  const call = SipCallId('c1');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final commands = <MethodCall>[];
  final replies = <String, Object?>{};

  setUp(() {
    final previous = LinphonePlatform.instance;
    LinphonePlatform.instance = MethodChannelLinphone(methods: methods);
    commands.clear();
    replies.clear();
    messenger.setMockMethodCallHandler(methods, (command) async {
      commands.add(command);
      return replies[command.method];
    });
    addTearDown(() {
      LinphonePlatform.instance = previous;
      messenger.setMockMethodCallHandler(methods, null);
    });
  });

  List<List<Object?>> sent() => [
    for (final command in commands) [command.method, command.arguments],
  ];

  Future<void> register({String? displayName, Duration? expiry}) =>
      sip.register(
        identity: 'sip:100@example.test',
        registrar: 'sip:example.test',
        username: '100',
        password: 'fake-test-password',
        displayName: displayName,
        registrationExpiry: expiry,
      );

  Future<SipAccountId> add({String? displayName, Duration? expiry}) =>
      sip.addAccount(
        identity: 'sip:100@example.test',
        registrar: 'sip:example.test',
        username: '100',
        password: 'fake-test-password',
        displayName: displayName,
        registrationExpiry: expiry,
      );

  const account = {
    'identity': 'sip:100@example.test',
    'registrar': 'sip:example.test',
    'username': '100',
    'password': 'fake-test-password',
    'transport': 'tls',
  };

  test('sends stable wire arguments', () async {
    replies['takeEndedCalls'] = <Object?>[];
    await sip.setRecordingDirectory('/tmp/records');
    await sip.setRecordingDirectory(r'C:\calls\Ünï');
    await sip.setRecordingDirectory(null);
    expect(await sip.takeEndedCalls(), isEmpty);
    await sip.setIncomingCallTimeout(const Duration(minutes: 1));
    await sip.setCallMicrophoneMuted(call, true);
    await sip.setCallMicrophoneMuted(call, false);
    expect(sent(), [
      [
        'setRecordingDirectory',
        {'directoryPath': '/tmp/records'},
      ],
      [
        'setRecordingDirectory',
        {'directoryPath': r'C:\calls\Ünï'},
      ],
      ['setRecordingDirectory', <String, Object?>{}],
      ['takeEndedCalls', null],
      [
        'setIncomingCallTimeout',
        {'seconds': 60},
      ],
      [
        'setCallMicrophoneMuted',
        {'callId': 'c1', 'muted': true},
      ],
      [
        'setCallMicrophoneMuted',
        {'callId': 'c1', 'muted': false},
      ],
    ]);
  });

  test('account options are trimmed and omitted when unset', () async {
    replies['addAccount'] = 'a1';
    await register();
    await register(displayName: '  ', expiry: const Duration(seconds: 1));
    await add(displayName: ' Zoë "Desk" ', expiry: const Duration(minutes: 10));
    await add(displayName: '');
    expect(sent(), [
      ['register', account],
      [
        'register',
        {...account, 'expirySeconds': 1},
      ],
      [
        'addAccount',
        {...account, 'displayName': 'Zoë "Desk"', 'expirySeconds': 600},
      ],
      ['addAccount', account],
    ]);
  });

  test('invalid arguments never reach the native adapter', () async {
    for (final invalid in <Future<Object?> Function()>[
      () => sip.setRecordingDirectory(''),
      () => sip.setRecordingDirectory('records'),
      () => sip.setRecordingDirectory('/tmp/a\u0000b'),
      () => sip.setRecordingDirectory('/tmp/a.wav'),
      () => sip.setRecordingDirectory('/tmp/a.wave/records'),
      () => register(displayName: 'Name\r\nX-Header: 1'),
      () => register(displayName: 'Name\n'),
      () => add(displayName: 'Na\u0085me'),
      () => register(expiry: Duration.zero),
      () => add(expiry: const Duration(seconds: -1)),
      () => add(expiry: const Duration(milliseconds: 1500)),
      () => register(expiry: const Duration(seconds: 0x80000000)),
      () => sip.setIncomingCallTimeout(Duration.zero),
      () => sip.setIncomingCallTimeout(const Duration(milliseconds: 999)),
      () => sip.setIncomingCallTimeout(const Duration(milliseconds: 30500)),
      () => sip.setCallMicrophoneMuted(const SipCallId(' '), true),
    ]) {
      await expectLater(invalid(), throwsArgumentError);
    }
    expect(commands, isEmpty);
  });

  const ended = {
    'id': 'c1',
    'direction': 'incoming',
    'startedAtMs': 1700000000000,
    'durationMs': 0,
  };

  test('reads ended calls in native order', () async {
    replies['takeEndedCalls'] = [
      ended,
      {
        'id': 'c2',
        'direction': 'outgoing',
        'remoteUri': 'sip:101@example.test',
        'remoteDisplayName': 'Lab peer',
        'accountId': 'a1',
        'startedAtMs': 1700000060000,
        'durationMs': 42000,
        'outcome': 'Success',
        'result': {'sipCode': 200, 'reason': 'None'},
        'recordFilePath': '/tmp/records/call-1.wav',
      },
    ];
    final calls = await sip.takeEndedCalls();
    final missed = calls.first;
    expect(missed.id, call);
    expect(missed.direction, SipCallDirection.incoming);
    expect(
      missed.startedAt,
      DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
    );
    expect(missed.startedAt.isUtc, isTrue);
    expect(missed.duration, Duration.zero);
    expect([
      missed.remoteUri,
      missed.remoteDisplayName,
      missed.accountId,
      missed.outcome,
      missed.result,
      missed.recordFilePath,
    ], everyElement(isNull));
    final answered = calls.last;
    expect(answered.direction, SipCallDirection.outgoing);
    expect(answered.remoteUri, Uri.parse('sip:101@example.test'));
    expect(answered.remoteDisplayName, 'Lab peer');
    expect(answered.accountId, const SipAccountId('a1'));
    expect(answered.duration, const Duration(seconds: 42));
    expect(answered.outcome, SipCallOutcome.completed);
    expect(answered.result?.sipCode, 200);
    expect(
      answered.recordFilePath,
      SipRecordingPath('/tmp/records/call-1.wav'),
    );
    expect(() => calls.clear(), throwsUnsupportedError);
  });

  test('bad ended-call data is rejected', () async {
    for (final bad in <Object?>[
      'c1',
      {...ended, 'id': ''},
      {...ended}..remove('startedAtMs'),
      {...ended}..remove('durationMs'),
      {...ended, 'durationMs': 1.5},
      {...ended, 'accountId': 1},
      {...ended, 'outcome': 1},
      {...ended, 'result': 'Busy'},
      {...ended, 'recordFilePath': 'call.wav'},
      {...ended, 'recordFilePath': 1},
    ]) {
      replies['takeEndedCalls'] = [bad];
      await expectLater(sip.takeEndedCalls(), throwsFormatException);
    }
    replies.remove('takeEndedCalls');
    await expectLater(sip.takeEndedCalls(), throwsFormatException);
  });

  test('call snapshots carry path, timing and microphone state', () async {
    replies['getCalls'] = [
      {
        'id': 'c1',
        'state': 'StreamsRunning',
        'recordFilePath': r'C:\records\call-1.wav',
        'startedAtMs': 1700000000000,
        'durationMs': 1000,
        'microphoneMuted': false,
      },
      {'id': 'c2', 'state': 'Paused'},
    ];
    final calls = await sip.getCalls();
    final full = calls.first;
    expect(full.recordFilePath?.value, r'C:\records\call-1.wav');
    expect(
      full.startedAt,
      DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
    );
    expect(full.duration, const Duration(seconds: 1));
    expect(full.microphoneMuted, isFalse);
    final older = calls.last;
    expect([
      older.recordFilePath,
      older.startedAt,
      older.duration,
      older.microphoneMuted,
    ], everyElement(isNull));
    for (final bad in <String, Object?>{
      'recordFilePath': '/tmp/a.mp3',
      'startedAtMs': '0',
      'durationMs': 1.5,
      'microphoneMuted': 1,
    }.entries) {
      replies['getCalls'] = [
        {'id': 'c1', 'state': 'End', bad.key: bad.value},
      ];
      await expectLater(sip.getCalls(), throwsFormatException);
    }
  });

  test('a platform without the new methods reports them unimplemented', () {
    LinphonePlatform.instance = _OlderEngine();
    for (final missing in <Future<Object?> Function()>[
      () => sip.setRecordingDirectory(null),
      sip.takeEndedCalls,
      () => sip.setIncomingCallTimeout(const Duration(seconds: 30)),
      () => sip.setCallMicrophoneMuted(call, true),
    ]) {
      expect(missing(), throwsUnimplementedError);
    }
  });

  test('the contract lists every capability', () {
    final contract = jsonDecode(
      File('doc/managed-contract.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect((contract['capabilities']! as Map).keys.toSet(), {
      for (final capability in SipCapability.values) capability.name,
    });
  });
}
