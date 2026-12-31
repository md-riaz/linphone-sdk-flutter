import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show LinphonePlatform, MethodChannelLinphone;

// Overrides with the signatures from before accounts, which must still compile.
final class _OlderEngine extends LinphonePlatform {
  final used = <String>[];

  @override
  Future<SipCallId> dialCall(
    Uri uri, {
    SipRecordingPath? recordFilePath,
  }) async {
    used.add('dialCall');
    return const SipCallId('c1');
  }

  @override
  Future<void> refreshRegistration() async => used.add('refreshRegistration');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.accounts/methods');
  const events = EventChannel('linphone.accounts/events');
  const eventControl = MethodChannel('linphone.accounts/events');
  const sip = LinphoneSdk();
  const account = SipAccountId('a1');
  final target = Uri.parse('sip:101@example.test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final commands = <MethodCall>[];
  final replies = <String, Object?>{};

  Future<SipAccountId> add() => sip.addAccount(
    identity: 'sip:100@example.test',
    registrar: 'sip:example.test',
    username: '100',
    password: 'fake-test-password',
  );

  setUp(() {
    final previous = LinphonePlatform.instance;
    LinphonePlatform.instance = MethodChannelLinphone(
      methods: methods,
      nativeEvents: events,
    );
    commands.clear();
    replies.clear();
    messenger.setMockMethodCallHandler(methods, (command) async {
      commands.add(command);
      return replies[command.method];
    });
    messenger.setMockMethodCallHandler(eventControl, (_) async => null);
    addTearDown(() {
      LinphonePlatform.instance = previous;
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(eventControl, null);
    });
  });

  List<List<Object?>> sent() => [
    for (final command in commands) [command.method, command.arguments],
  ];

  test('account and service commands send stable wire arguments', () async {
    replies['addAccount'] = 'a1';
    replies['dialCall'] = 'c1';
    replies['getAccounts'] = <Object?>[];
    replies['isForegroundServiceRunning'] = true;
    expect(await add(), account);
    await sip.removeAccount(account);
    expect(await sip.getAccounts(), isEmpty);
    await sip.dialCall(target, accountId: account);
    await sip.refreshRegistration(accountId: account);
    await sip.startForegroundService();
    expect(await sip.isForegroundServiceRunning(), isTrue);
    await sip.stopForegroundService();
    replies['requestNotificationPermission'] = true;
    replies['canUseFullScreenIntent'] = false;
    expect(await sip.requestNotificationPermission(), isTrue);
    expect(await sip.canUseFullScreenIntent(), isFalse);
    await sip.openFullScreenIntentSettings();
    expect(sent(), [
      [
        'addAccount',
        {
          'identity': 'sip:100@example.test',
          'registrar': 'sip:example.test',
          'username': '100',
          'password': 'fake-test-password',
          'transport': 'tls',
        },
      ],
      [
        'removeAccount',
        {'accountId': 'a1'},
      ],
      ['getAccounts', null],
      [
        'dialCall',
        {'uri': 'sip:101@example.test', 'accountId': 'a1'},
      ],
      [
        'refreshRegistration',
        {'accountId': 'a1'},
      ],
      ['startForegroundService', null],
      ['isForegroundServiceRunning', null],
      ['stopForegroundService', null],
      ['requestNotificationPermission', null],
      ['canUseFullScreenIntent', null],
      ['openFullScreenIntentSettings', null],
    ]);
  });

  test('calls without an account keep their former wire form', () async {
    replies['dialCall'] = 'c1';
    await sip.dialCall(target);
    await sip.refreshRegistration();
    await sip.dial('sip:101@example.test');
    expect(sent(), [
      [
        'dialCall',
        {'uri': 'sip:101@example.test'},
      ],
      ['refreshRegistration', null],
      [
        'dial',
        {'uri': 'sip:101@example.test'},
      ],
    ]);
  });

  test('empty account IDs never reach the native adapter', () async {
    const empty = SipAccountId(' ');
    for (final invalid in <Future<Object?> Function()>[
      () => sip.removeAccount(empty),
      () => sip.dialCall(target, accountId: empty),
      () => sip.refreshRegistration(accountId: empty),
    ]) {
      await expectLater(invalid(), throwsArgumentError);
    }
    expect(commands, isEmpty);
  });

  test('reads accounts in native order without credentials', () async {
    replies['getAccounts'] = [
      {'id': 'a2', 'identity': 'sip:200@example.test', 'state': 'Ok'},
      {
        'id': 'a1',
        'identity': 'sips:100@example.test',
        'state': 'Failed',
        'result': {'sipCode': 403, 'reason': 'Forbidden'},
      },
    ];
    final accounts = await sip.getAccounts();
    expect(accounts.map((a) => a.id.value), ['a2', 'a1']);
    expect(accounts.first.identity, Uri.parse('sip:200@example.test'));
    expect(accounts.first.phase, SipRegistrationPhase.registered);
    expect(accounts.first.result, isNull);
    expect(accounts.last.state, 'Failed');
    expect(accounts.last.phase, SipRegistrationPhase.failed);
    expect(accounts.last.result?.sipCode, 403);
    expect(() => accounts.clear(), throwsUnsupportedError);
  });

  test('bad native account data is rejected', () async {
    const good = {
      'id': 'a1',
      'identity': 'sip:100@example.test',
      'state': 'Ok',
    };
    for (final bad in <Object?>[
      'a1',
      {...good, 'id': ''},
      {...good, 'id': 1},
      {...good}..remove('identity'),
      {...good, 'identity': 'example.test'},
      {...good, 'identity': 'https://example.test'},
      {...good}..remove('state'),
      {...good, 'result': 'Forbidden'},
    ]) {
      replies['getAccounts'] = [bad];
      await expectLater(sip.getAccounts(), throwsFormatException);
    }
    replies.remove('getAccounts');
    await expectLater(sip.getAccounts(), throwsFormatException);
    await expectLater(add(), throwsFormatException);
    replies['isForegroundServiceRunning'] = 'yes';
    await expectLater(sip.isForegroundServiceRunning(), throwsFormatException);
    for (final read in <Future<bool> Function()>[
      sip.requestNotificationPermission,
      sip.canUseFullScreenIntent,
    ]) {
      await expectLater(read(), throwsFormatException);
    }
    replies['requestNotificationPermission'] = 1;
    replies['canUseFullScreenIntent'] = 'no';
    await expectLater(
      sip.requestNotificationPermission(),
      throwsFormatException,
    );
    await expectLater(sip.canUseFullScreenIntent(), throwsFormatException);
    replies['getCalls'] = [
      {'id': 'c1', 'state': 'End', 'accountId': 1},
    ];
    await expectLater(sip.getCalls(), throwsFormatException);
  });

  test('calls carry the account only when the adapter knows it', () async {
    replies['getCalls'] = [
      {'id': 'c1', 'state': 'StreamsRunning', 'accountId': 'a1'},
      {'id': 'c2', 'state': 'Paused'},
    ];
    final calls = await sip.getCalls();
    expect(calls.first.accountId, account);
    expect(calls.last.accountId, isNull);
  });

  test('registration and call events carry the account', () async {
    final received = <SipEvent>[];
    final errors = <Object>[];
    final subscription = sip.events.listen(received.add, onError: errors.add);
    addTearDown(subscription.cancel);
    for (final event in <Map<String, Object?>>[
      {'kind': 'registration', 'state': 'Cleared', 'accountId': 'a1'},
      {'kind': 'call', 'state': 'End', 'callId': 'c1', 'accountId': 'a1'},
      {'kind': 'registration', 'state': 'Ok'},
      {'kind': 'registration', 'state': 'Ok', 'accountId': ''},
    ]) {
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) {},
      );
    }
    await pumpEventQueue();
    expect(received.map((event) => event.accountId), [account, account, null]);
    expect(errors.single, isFormatException);
  });

  test('an older platform still serves calls without an account', () async {
    final platform = _OlderEngine();
    LinphonePlatform.instance = platform;
    expect(await sip.dialCall(target), const SipCallId('c1'));
    await sip.refreshRegistration();
    expect(platform.used, ['dialCall', 'refreshRegistration']);
  });

  test('a platform without the new methods reports them unimplemented', () {
    final platform = _OlderEngine();
    LinphonePlatform.instance = platform;
    for (final missing in <Future<Object?> Function()>[
      add,
      () => sip.removeAccount(account),
      sip.getAccounts,
      sip.startForegroundService,
      sip.stopForegroundService,
      sip.isForegroundServiceRunning,
      sip.requestNotificationPermission,
      sip.canUseFullScreenIntent,
      sip.openFullScreenIntentSettings,
      () => sip.dialCall(target, accountId: account),
      () => sip.refreshRegistration(accountId: account),
    ]) {
      expect(missing(), throwsUnimplementedError);
    }
  });
}
