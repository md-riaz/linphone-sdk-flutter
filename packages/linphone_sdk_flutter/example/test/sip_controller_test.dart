import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_example/sip_controller.dart';

import 'fake_sip.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeSip native;
  late SipController sip;
  late List<String> messages;

  Future<void> signIn() =>
      sip.signIn(server: 'pbx.test', user: '100', password: 'test');

  setUp(() async {
    native = FakeSip();
    sip = SipController();
    messages = [];
    sip.messages.listen(messages.add);
    await sip.start();
    addTearDown(() async {
      sip.dispose();
      await pumpEventQueue();
    });
  });

  SipCall callWith(String user) =>
      sip.calls.singleWhere((call) => sip.nameOf(call) == user);

  Future<SipCall> talkTo(String user) async {
    await sip.dial(user);
    await native.connect(native.calls.keys.last);
    await pumpEventQueue();
    return callWith(user);
  }

  test('sign-in completes only on the registration event', () async {
    await signIn();
    expect(sip.signedIn, isTrue);
    expect(native.argumentsOf('register'), {
      'identity': 'sip:100@pbx.test',
      'registrar': 'sip:pbx.test',
      'username': '100',
      'password': 'test',
      'transport': 'tls',
    });
  });

  test('a rejected password can be corrected and tried again', () async {
    native.acceptPassword = false;
    await signIn();
    await pumpEventQueue();
    expect(sip.signedIn, isFalse);
    expect(sip.signingIn, isFalse);
    expect(messages, [contains('Sign-in failed')]);

    native.acceptPassword = true;
    await signIn();
    expect(sip.signedIn, isTrue);
  });

  test('sign-out unregisters, then shuts down and clears the state', () async {
    await signIn();
    await sip.signOut();
    expect(sip.signedIn, isFalse);
    expect(sip.account, isNull);
    expect(
      native.methods.indexOf('unregister'),
      lessThan(native.methods.lastIndexOf('shutdown')),
    );
  });

  test('do not disturb is applied again to a new session', () async {
    await signIn();
    await sip.setDoNotDisturb(true);
    await sip.signOut();
    native.log.clear();
    await signIn();
    expect(native.argumentsOf('setDoNotDisturb'), {'enabled': true});
  });

  test('no call is placed without microphone permission', () async {
    await signIn();
    native.microphone = false;
    expect(await sip.dial('101'), isFalse);
    await pumpEventQueue();
    expect(native.methods, isNot(contains('dialCall')));
    expect(messages.single, contains('microphone'));
  });

  test('a second call waits until the first one is held', () async {
    await signIn();
    await talkTo('101');
    await talkTo('102');
    expect(
      native.methods.indexOf('holdCall'),
      lessThan(native.methods.lastIndexOf('dialCall')),
    );
    expect(callWith('101').phase, SipCallPhase.held);
    expect(sip.nameOf(sip.selectedCall!), '102');

    await sip.switchTo(callWith('101'));
    await pumpEventQueue();
    expect(callWith('101').phase, SipCallPhase.mediaRunning);
    expect(callWith('102').phase, SipCallPhase.held);
    expect(sip.nameOf(sip.selectedCall!), '101');
  });

  test('the user cannot end a hold made by the other party', () async {
    await signIn();
    final call = await talkTo('101');
    await native.setState(call.id.value, 'PausedByRemote');
    await pumpEventQueue();
    expect(sip.selectedCall!.phase, SipCallPhase.held);
    expect(sip.canResume(sip.selectedCall!), isFalse);
    expect(sip.isHeldByOther(sip.selectedCall!), isTrue);
  });

  test('history tells completed, missed and declined calls apart', () async {
    await signIn();
    final call = await talkTo('101');
    await sip.hangUp(call);
    // `Released` follows `End` and must not add a second entry.
    await native.emit({
      'kind': 'call',
      'state': 'Released',
      'callId': call.id.value,
    });
    await native.setState(await native.receive('sip:102@pbx.test'), 'End');
    await native.receive('sip:103@pbx.test');
    await pumpEventQueue();
    await sip.reject(sip.incomingCall!);
    await sip.dial('104');
    await native.setState(native.calls.keys.last, 'Error');
    await pumpEventQueue();

    expect(sip.calls, isEmpty);
    expect(
      [for (final entry in sip.history) (entry.name, entry.result)],
      [
        ('104', CallResult.notCompleted),
        ('103', CallResult.declined),
        ('102', CallResult.missed),
        ('101', CallResult.completed),
      ],
    );
    expect(messages, ['The call with 104 could not be completed.']);
  });

  test('mute is applied again when the audio of a call restarts', () async {
    await signIn();
    final call = await talkTo('101');
    await sip.toggleMute();
    await sip.toggleHold(call);
    await pumpEventQueue();
    native.log.clear();
    await sip.toggleHold(callWith('101'));
    expect(native.argumentsOf('mute'), {'muted': true});
    await sip.hangUp(callWith('101'));
    expect(sip.muted, isFalse);
  });

  test('a recording is prepared, stopped before a hold and listed', () async {
    await signIn();
    sip.setAllowRecording(true);
    final call = await talkTo('101');
    final path =
        (native.argumentsOf('dialCall')! as Map)['recordFilePath'] as String;
    expect(sip.canRecord(call), isTrue);
    await sip.toggleRecording(call);
    expect(sip.isRecording(call.id), isTrue);
    expect(native.argumentsOf('startRecording'), {
      'callId': call.id.value,
      'filePath': path,
    });
    await sip.toggleHold(call);
    await pumpEventQueue();
    expect(
      native.methods.indexOf('stopRecording'),
      lessThan(native.methods.indexOf('holdCall')),
    );
    expect(sip.recordings, [path]);
    // The same file must not be used again.
    expect(sip.canRecord(callWith('101')), isFalse);
  });

  test('recording is not prepared unless it is allowed', () async {
    await signIn();
    final call = await talkTo('101');
    expect(native.argumentsOf('dialCall'), {'uri': 'sip:101@pbx.test'});
    expect(sip.canRecord(call), isFalse);
  });

  test('two calls merge into one conference', () async {
    await signIn();
    await talkTo('101');
    expect(sip.canMerge, isFalse);
    await talkTo('102');
    expect(sip.canMerge, isTrue);
    await sip.merge();
    await pumpEventQueue();
    expect(sip.conferenceId, const SipConferenceId('room'));
    expect(sip.calls.every((call) => call.conferenceId != null), isTrue);
    expect(sip.canMerge, isFalse);
  });

  Future<void> startConference() async {
    await signIn();
    await talkTo('101');
    await talkTo('102');
    await sip.merge();
    await pumpEventQueue();
  }

  test('the user can leave a conference and rejoin it', () async {
    await startConference();
    expect(sip.conferenceJoined, isTrue);
    await sip.leaveConference();
    await pumpEventQueue();
    expect(sip.inConference, isTrue);
    expect(sip.conferenceJoined, isFalse);
    expect(sip.conference!.callIds, hasLength(2));
    expect(sip.calls.every(sip.hasLeft), isTrue);
    expect(native.methods, isNot(contains('hangUpCall')));

    await sip.rejoinConference();
    await pumpEventQueue();
    expect(native.argumentsOf('rejoinConference'), {'conferenceId': 'room'});
    expect(sip.conferenceJoined, isTrue);
  });

  test('a new call takes the user out until they rejoin', () async {
    await startConference();
    await talkTo('103');
    expect(native.methods, isNot(contains('leaveConference')));
    expect(sip.conferenceJoined, isFalse);
    await sip.rejoinConference();
    await pumpEventQueue();
    expect(sip.conferenceJoined, isTrue);
    expect(callWith('103').phase, SipCallPhase.held);
  });

  test('a conference stays with one call until that call ends', () async {
    await startConference();
    await sip.hangUp(callWith('101'));
    await pumpEventQueue();
    expect(sip.inConference, isTrue);
    expect(sip.conference!.callIds, [callWith('102').id]);
    await sip.hangUp(callWith('102'));
    await pumpEventQueue();
    expect(sip.inConference, isFalse);
    expect(sip.conference, isNull);
  });

  test('a conference recording follows events through leave', () async {
    sip.setAllowRecording(true);
    await startConference();
    await sip.toggleConferenceRecording();
    final arguments = native.argumentsOf('startConferenceRecording')! as Map;
    expect(arguments['conferenceId'], 'room');
    expect(arguments['filePath'], endsWith('.wav'));
    expect(sip.isConferenceRecording(sip.conferenceId), isTrue);
    await sip.leaveConference();
    await pumpEventQueue();
    expect(sip.isConferenceRecording(sip.conferenceId), isTrue);
    expect(sip.recordings, isEmpty);
    await sip.toggleConferenceRecording();
    expect(sip.isConferenceRecording(sip.conferenceId), isFalse);
    expect(sip.recordings, [arguments['filePath']]);
  });

  test('ending a conference saves its recording', () async {
    sip.setAllowRecording(true);
    await startConference();
    await sip.toggleConferenceRecording();
    final path =
        (native.argumentsOf('startConferenceRecording')! as Map)['filePath'];
    const room = SipConferenceId('room');
    await sip.endConference();
    await pumpEventQueue();
    expect(sip.inConference, isFalse);
    expect(sip.isConferenceRecording(room), isFalse);
    expect(sip.recordings, [path]);
    expect(native.methods, isNot(contains('stopConferenceRecording')));
  });

  test('a refused conference recording shows no indicator', () async {
    sip.setAllowRecording(true);
    await startConference();
    native.failures['startConferenceRecording'] = PlatformException(
      code: 'RECORDING_ACTIVE',
      message: 'A recording is already active.',
    );
    await sip.toggleConferenceRecording();
    await pumpEventQueue();
    expect(sip.isConferenceRecording(sip.conferenceId), isFalse);
    expect(sip.recordings, isEmpty);
    expect(messages, ['A recording is already active.']);
  });

  test('a conference is not recorded unless it is allowed', () async {
    await startConference();
    await sip.toggleConferenceRecording();
    await pumpEventQueue();
    expect(native.methods, isNot(contains('startConferenceRecording')));
    expect(messages, [contains('Turn on call recording')]);
  });

  test('a failed change keeps the conference', () async {
    await startConference();
    await native.emit({
      'kind': 'conference',
      'state': 'RollbackFailed',
      'conferenceId': 'room',
      'conference': {
        'id': 'room',
        'state': 'RollbackFailed',
        'joined': true,
        'callIds': ['call-1'],
      },
    });
    await pumpEventQueue();
    expect(sip.inConference, isTrue);
    expect(messages, ['The conference could not be changed.']);
  });

  test('a conference works by ID without presence support', () async {
    native.presence = false;
    sip.dispose();
    sip = SipController();
    await sip.start();
    await startConference();
    expect(sip.conferenceId, const SipConferenceId('room'));
    expect(sip.conference, isNull);
    expect(sip.conferenceJoined, isTrue);
    expect(native.methods, isNot(contains('getConference')));
  });

  test('an SDK error is reported and does not block later actions', () async {
    await signIn();
    final call = await talkTo('101');
    native.failures['holdCall'] = PlatformException(
      code: 'CALL_STATE',
      message: 'Only a running call can be held.',
    );
    await sip.toggleHold(call);
    await pumpEventQueue();
    expect(messages, ['Only a running call can be held.']);
    expect(sip.busy, isFalse);
    await sip.hangUp(call);
    await pumpEventQueue();
    expect(sip.calls, isEmpty);
  });

  test('a failed blind transfer keeps the call', () async {
    await signIn();
    final call = await talkTo('101');
    expect(await sip.transfer(call, 'not valid'), isFalse);
    expect(sip.calls, hasLength(1));
    expect(await sip.transfer(call, '105'), isTrue);
    expect(native.argumentsOf('transferCall'), {
      'callId': call.id.value,
      'uri': 'sip:105@pbx.test',
    });
  });

  test('the background switch starts and stops the service', () async {
    await signIn();
    await sip.setKeepRunning(true);
    expect(sip.keepRunning, isTrue);
    expect(native.serviceRunning, isTrue);
    expect(native.methods, contains('requestNotificationPermission'));
    await sip.setKeepRunning(false);
    expect(sip.keepRunning, isFalse);
    expect(native.serviceRunning, isFalse);
  });

  test('a refused service leaves the switch off', () async {
    await signIn();
    native.failures['startForegroundService'] = PlatformException(
      code: 'SERVICE_NOT_DECLARED',
      message: 'Declare the service.',
    );
    await sip.setKeepRunning(true);
    await pumpEventQueue();
    expect(sip.keepRunning, isFalse);
    expect(messages, contains('Declare the service.'));
  });

  test('a new screen takes over the session that the service kept', () async {
    native
      ..foregroundService = true
      ..serviceRunning = true
      ..accounts = [
        {'id': 'account-1', 'identity': 'sip:100@pbx.test', 'state': 'Ok'},
      ];
    final next = SipController();
    await next.start();
    expect(next.keepRunning, isTrue);
    expect(next.signedIn, isTrue);
    expect(next.account?.user, '100');
    expect(native.methods, isNot(contains('shutdown')));
    // Closing the screen must not end what the service keeps.
    next.dispose();
    await pumpEventQueue();
    expect(native.methods, isNot(contains('shutdown')));
  });

  test(
    'a new screen keeps mute and do not disturb of a kept session',
    () async {
      native.foregroundService = true;
      sip.dispose();
      await pumpEventQueue(); // The session ends before the next one starts.
      sip = SipController();
      await sip.start();
      await signIn();
      await sip.setKeepRunning(true);
      await sip.setDoNotDisturb(true);
      final call = await talkTo('101');
      await sip.toggleMute();
      native.accounts = [
        {'id': 'account-1', 'identity': 'sip:100@pbx.test', 'state': 'Ok'},
      ];
      native.log.clear();

      final next = SipController();
      addTearDown(next.dispose);
      await next.start();
      // The adapter replays the running call to the new listener.
      await native.setState(call.id.value, 'StreamsRunning');
      await pumpEventQueue();

      expect(next.muted, isTrue);
      expect(next.doNotDisturb, isTrue);
      expect(native.methods, isNot(contains('setDoNotDisturb')));
      expect(
        native.log
            .where((call) => call.method == 'mute')
            .map((c) => c.arguments),
        everyElement(equals({'muted': true})),
      );
    },
  );

  test('a takeover without kept settings leaves the SDK as it is', () async {
    native
      ..foregroundService = true
      ..serviceRunning = true
      ..accounts = [
        {'id': 'account-1', 'identity': 'sip:100@pbx.test', 'state': 'Ok'},
      ];
    final next = SipController();
    addTearDown(next.dispose);
    await next.start();
    final id = await native.receive('sip:101@pbx.test');
    await native.connect(id);
    await pumpEventQueue();
    expect(native.methods, isNot(contains('mute')));
    expect(native.methods, isNot(contains('setDoNotDisturb')));
  });

  /// A controller of an app whose adapter keeps ended calls.
  Future<SipController> openWithEndedCalls() async {
    native.keepsEndedCalls = true;
    sip.dispose();
    await pumpEventQueue();
    sip = SipController();
    sip.messages.listen(messages.add);
    await sip.start();
    return sip;
  }

  test('without the capability no ended calls are asked for', () async {
    await signIn();
    await sip.hangUp(await talkTo('101'));
    await pumpEventQueue();
    expect(native.methods, isNot(contains('takeEndedCalls')));
    expect(sip.history, hasLength(1));
  });

  test('history comes from the SDK once per call', () async {
    await openWithEndedCalls();
    await signIn();
    final call = await talkTo('101');
    await sip.hangUp(call);
    await native.emit({
      'kind': 'call',
      'state': 'Released',
      'callId': call.id.value,
    });
    await pumpEventQueue();
    final entry = sip.history.single;
    expect(entry.name, '101');
    expect(entry.address, Uri.parse('sip:101@pbx.test'));
    // Only the SDK's entry has this start time.
    expect(entry.startedAt, DateTime.utc(2026, 1, 2, 3, 4).toLocal());

    await sip.dial('104');
    await native.setState(native.calls.keys.last, 'Error');
    await pumpEventQueue();
    expect([for (final entry in sip.history) entry.name], ['104', '101']);
    expect(messages, ['The call with 104 could not be completed.']);
  });

  test('outcome and duration of an ended call give its result', () async {
    await openWithEndedCalls();
    Map<String, Object?> entry(
      String direction, {
      int durationMs = 0,
      String? outcome,
    }) => native.endedCall(
      'old',
      {'direction': direction, 'remoteUri': 'sip:101@pbx.test'},
      durationMs: durationMs,
      outcome: outcome,
    );
    native.ended.addAll([
      entry('incoming', outcome: 'Missed'),
      entry('incoming', outcome: 'Declined'),
      entry('incoming', durationMs: 7000, outcome: 'Success'),
      entry('outgoing', outcome: 'Declined'),
      entry('outgoing', outcome: 'Success'),
    ]);
    await native.setState(await native.receive('sip:102@pbx.test'), 'End');
    await pumpEventQueue();
    expect(
      [for (final entry in sip.history.reversed) entry.result],
      [
        CallResult.missed,
        CallResult.declined,
        CallResult.completed,
        CallResult.notCompleted,
        CallResult.completed,
        CallResult.missed,
      ],
    );
    expect(sip.history[3].duration, const Duration(seconds: 7));
  });

  test('calls missed while the app was closed appear at start-up', () async {
    native
      ..foregroundService = true
      ..serviceRunning = true
      ..accounts = [
        {'id': 'account-1', 'identity': 'sip:100@pbx.test', 'state': 'Ok'},
      ];
    native.ended.add(
      native.endedCall('old', {
        'direction': 'incoming',
        'remoteUri': 'sip:101@pbx.test',
        'remoteDisplayName': 'Rahim',
      }, outcome: 'Missed'),
    );
    await openWithEndedCalls();
    expect(
      [for (final entry in sip.history) (entry.name, entry.result)],
      [('Rahim', CallResult.missed)],
    );
  });

  test('sign-out keeps one entry for a call that did not end', () async {
    await openWithEndedCalls();
    await signIn();
    await talkTo('101');
    // The end is not reported before the session closes.
    native.failures['hangUpCall'] = PlatformException(code: 'CALL_STATE');
    await sip.signOut();
    await pumpEventQueue();
    expect([for (final entry in sip.history) entry.name], ['101']);
  });

  test('a screen that takes over a call continues its timer', () async {
    await signIn();
    final id = await native.receive('sip:101@pbx.test');
    await native.connect(id);
    native.calls[id]!['durationMs'] = 90000;
    final next = SipController();
    addTearDown(next.dispose);
    await next.start();
    final before = DateTime.now();
    await native.setState(id, 'Paused');
    await pumpEventQueue();
    final since = next.connectedAt(SipCallId(id))!;
    expect(before.difference(since).inSeconds, inInclusiveRange(89, 90));
  });

  test('the display name is sent only with the capability', () async {
    Future<Object?> register(String name) async {
      await sip.signIn(
        server: 'pbx.test',
        user: '100',
        password: 'test',
        displayName: name,
      );
      return (native.argumentsOf('register')! as Map)['displayName'];
    }

    expect(await register('Rahim'), isNull);
    native.accountOptions = true;
    sip.dispose();
    await pumpEventQueue();
    sip = SipController();
    await sip.start();
    expect(await register(' Rahim '), 'Rahim');
    expect(await register('  '), isNull);
  });

  group('optional features', () {
    // Replaces the controller of [setUp], which asked before this was set.
    Future<void> restart(List<String> capabilities) async {
      sip.dispose();
      await pumpEventQueue();
      native.extraCapabilities = capabilities;
      native.log.clear();
      sip = SipController();
      sip.messages.listen(messages.add);
      await sip.start();
    }

    Future<void> signInWithAll() => sip.signIn(
      server: 'pbx.test',
      user: '100',
      password: 'test',
      outboundProxy: 'proxy.test:5061',
      encryption: SipMediaEncryption.srtp,
      requireEncryption: true,
    );

    test('proxy and encryption are sent only with their capability', () async {
      await signInWithAll();
      expect(native.methods, isNot(contains('setMediaEncryption')));
      final plain = native.argumentsOf('register')! as Map;
      expect(plain.containsKey('outboundProxy'), isFalse);
      await sip.signOut();

      await restart(['accountRouting', 'mediaEncryption']);
      await signInWithAll();
      expect(native.argumentsOf('setMediaEncryption'), {
        'encryption': 'srtp',
        'mandatory': true,
      });
      expect(
        native.methods.indexOf('setMediaEncryption'),
        lessThan(native.methods.indexOf('register')),
      );
      expect(
        (native.argumentsOf('register')! as Map)['outboundProxy'],
        'sip:proxy.test:5061;transport=tls',
      );
    });

    test('a failed sign-in shows the text of the server', () async {
      native
        ..acceptPassword = false
        ..failure = {'sipCode': 403, 'message': 'Account disabled'};
      await signIn();
      await pumpEventQueue();
      expect(messages, [
        allOf(contains('Sign-in failed'), endsWith('Server: Account disabled')),
      ]);
    });

    test('a failed call shows the text of the server', () async {
      await signIn();
      await sip.dial('101');
      final id = native.calls.keys.last;
      native.calls.remove(id);
      await native.emit({
        'kind': 'call',
        'callId': id,
        'state': 'Error',
        'direction': 'outgoing',
        'result': {'sipCode': 486, 'message': 'Busy Here'},
      });
      await pumpEventQueue();
      expect(messages, [endsWith('could not be completed. Server: Busy Here')]);
    });

    test('logs are kept in memory, bounded, and set again', () async {
      await restart(['logs']);
      await signIn();
      expect(native.methods, isNot(contains('setLogLevel')));
      await sip.setCollectLogs(true);
      expect(native.argumentsOf('setLogLevel'), {'level': 'info'});
      for (var i = 0; i < 501; i++) {
        await native.emit({
          'type': 'log',
          'level': 'info',
          'message': 'line $i',
          'timeMs': 0,
        });
      }
      await pumpEventQueue();
      expect(sip.logLines, hasLength(500));
      expect(sip.logLines.first, endsWith('line 1'));
      sip.clearLogs();
      expect(sip.logLines, isEmpty);

      await sip.signOut();
      // The switch stays on, so the logs are asked for again after shutdown.
      expect(
        native.methods.lastIndexOf('setLogLevel'),
        greaterThan(native.methods.lastIndexOf('shutdown')),
      );
      native.log.clear();
      await signIn();
      expect(native.methods, contains('setLogLevel'));
      await sip.setCollectLogs(false);
      expect(native.argumentsOf('setLogLevel'), isEmpty);
    });
  });
}
