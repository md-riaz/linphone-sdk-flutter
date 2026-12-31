import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter_example/main.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_sip.dart';

void main() {
  late FakeSip native;

  Future<void> openApp(
    WidgetTester tester,
    Size size, {
    bool conferenceRecording = true,
    bool conferenceStatistics = true,
    bool foregroundService = false,
    bool accountOptions = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    native = FakeSip()
      ..conferenceRecording = conferenceRecording
      ..conferenceStatistics = conferenceStatistics
      ..foregroundService = foregroundService
      ..accountOptions = accountOptions;
    await tester.pumpWidget(const SoftphoneApp());
    await tester.pumpAndSettle();
  }

  Future<void> signIn(WidgetTester tester) async {
    await tester.enterText(find.byKey(const Key('server')), 'pbx.test');
    await tester.enterText(find.byKey(const Key('user')), '100');
    await tester.enterText(find.byKey(const Key('password')), 'test');
    await tester.ensureVisible(find.text('Sign in'));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
  }

  // Removes the app so that its call timer does not outlive the test.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  const phone = Size(360, 640);

  testWidgets('the form asks for the required fields', (tester) async {
    await openApp(tester, phone);
    await tester.ensureVisible(find.text('Sign in'));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Required'), findsNWidgets(3));
    expect(native.methods, isNot(contains('register')));
    await closeApp(tester);
  });

  testWidgets('the account page offers a display name if supported', (
    tester,
  ) async {
    await openApp(tester, phone);
    expect(find.byKey(const Key('displayName')), findsNothing);
    await closeApp(tester);

    await openApp(tester, phone, accountOptions: true);
    await tester.enterText(find.byKey(const Key('displayName')), 'Rahim');
    await signIn(tester);
    expect((native.argumentsOf('register')! as Map)['displayName'], 'Rahim');
    await closeApp(tester);
  });

  testWidgets('a wrong password leaves the user on the form', (tester) async {
    await openApp(tester, phone);
    native.acceptPassword = false;
    await signIn(tester);
    expect(find.textContaining('Sign-in failed'), findsOneWidget);
    expect(find.byKey(const Key('password')), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('dial with the keypad, send a tone and hang up', (tester) async {
    await openApp(tester, phone);
    await signIn(tester);
    for (final key in ['1', '0', '1']) {
      await tester.ensureVisible(find.byKey(Key('key $key')));
      await tester.tap(find.byKey(Key('key $key')));
      await tester.pump();
    }
    await tester.ensureVisible(find.byTooltip('Call'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Call'));
    await tester.pumpAndSettle();
    expect(find.text('Calling'), findsOneWidget);

    await native.connect('call-1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('Keypad')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('key 5')));
    await tester.pump();
    expect(native.argumentsOf('sendDtmf'), {'callId': 'call-1', 'tone': '5'});

    // The other side hangs up while the sheet is open.
    await native.setState('call-1', 'End');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('Hang up')), findsNothing);
    expect(find.byKey(const Key('number')), findsOneWidget);
    await tester.tap(find.text('Recent'));
    await tester.pumpAndSettle();
    expect(find.text('101'), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('one switch keeps the app running on Android', (tester) async {
    await openApp(tester, phone, foregroundService: true);
    await signIn(tester);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep running in the background'));
    await tester.pumpAndSettle();
    expect(native.serviceRunning, isTrue);
    await closeApp(tester);
  });

  testWidgets('an incoming call opens over any page', (tester) async {
    await openApp(tester, phone);
    await signIn(tester);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await native.receive('sip:200@pbx.test', name: 'Rahim');
    await tester.pumpAndSettle();
    expect(find.text('Rahim'), findsOneWidget);
    await tester.tap(find.byKey(const Key('Answer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('Hang up')), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('a call that cannot be held keeps the new one ringing', (
    tester,
  ) async {
    await openApp(tester, phone);
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await native.receive('sip:201@pbx.test');
    await tester.pumpAndSettle();
    native.confirmHold = false;
    await tester.tap(find.byKey(const Key('Answer')));
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text('The current call could not be held.'), findsOneWidget);
    expect(native.methods, isNot(contains('answerCall')));
    expect(find.byKey(const Key('Answer')), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('the user can add a call and return to the first', (
    tester,
  ) async {
    await openApp(tester, phone);
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('Add call')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('number')), findsOneWidget);
    await tester.tap(find.text('Return to call'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('Hang up')), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('leave a conference and rejoin it', (tester) async {
    await openApp(tester, const Size(320, 568));
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await native.receive('sip:201@pbx.test');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('Answer')));
    await tester.pumpAndSettle();

    Future<void> press(String key) async {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    expect(find.byKey(const Key('Leave')), findsNothing);
    await press('Merge');
    await press('Leave');
    expect(find.text('Conference · you left'), findsOneWidget);
    expect(find.text('In conference · you left'), findsOneWidget);
    await press('Rejoin');
    expect(find.text('Conference'), findsOneWidget);
    expect(find.byKey(const Key('Leave')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeApp(tester);
  });

  for (final supported in [true, false]) {
    final name = supported ? 'can be recorded' : 'cannot be recorded';
    testWidgets('a conference $name', (tester) async {
      await openApp(
        tester,
        const Size(320, 568),
        conferenceRecording: supported,
      );
      await signIn(tester);

      Future<void> press(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await native.connect(await native.receive('sip:200@pbx.test'));
      await native.receive('sip:201@pbx.test');
      await tester.pumpAndSettle();
      await press(find.byKey(const Key('Answer')));
      await press(find.byKey(const Key('Merge')));
      // Allowed only now: preparing the calls would need real file I/O.
      await press(find.byKey(const Key('Add call')));
      await press(find.text('Settings'));
      await press(find.text('Allow call recording'));
      await press(find.text('Return to call'));

      final record = find.byKey(const Key('Record'));
      final indicator = find.byWidgetPredicate(
        (widget) => widget is Icon && widget.semanticLabel == 'Recording',
      );
      if (supported) {
        await tester.ensureVisible(record);
        await tester.pumpAndSettle();
        // Creating the folder for the file is real I/O.
        await tester.runAsync(() async {
          await tester.tap(record);
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();
        expect(indicator, findsOneWidget);
        await press(find.byKey(const Key('Stop')));
        expect(indicator, findsNothing);
      } else {
        // The per-call button does not work on a conference.
        expect(tester.widget<IconButton>(record).onPressed, isNull);
      }
      expect(tester.takeException(), isNull);
      await closeApp(tester);
    });
  }

  testWidgets('conference statistics are polled only while open', (
    tester,
  ) async {
    await openApp(tester, const Size(320, 568));
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await native.receive('sip:201@pbx.test');
    await tester.pumpAndSettle();

    Future<void> press(String key) async {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    int asked() => native.methods
        .where((method) => method == 'getConferenceStatistics')
        .length;

    await press('Answer');
    expect(find.byKey(const Key('Stats')), findsNothing);
    await press('Merge');
    expect(asked(), 0);
    await press('Stats');
    expect(find.text('Conference statistics'), findsOneWidget);
    expect(find.text('opus'), findsNWidgets(2));
    expect(find.text('Not measured'), findsWidgets);
    expect(find.text('0'), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 2));
    expect(asked(), 2);

    Navigator.of(tester.element(find.text('Conference statistics'))).pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    expect(asked(), 2);

    // It closes by itself when the conference ends.
    await press('Stats');
    await native.setState('call-1', 'End');
    await native.setState('call-2', 'End');
    await tester.pumpAndSettle();
    expect(find.text('Conference statistics'), findsNothing);
    expect(tester.takeException(), isNull);
    await closeApp(tester);
  });

  testWidgets('no statistics control without support', (tester) async {
    await openApp(tester, phone, conferenceStatistics: false);
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await native.receive('sip:201@pbx.test');
    await tester.pumpAndSettle();
    for (final key in ['Answer', 'Merge']) {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const Key('Leave')), findsOneWidget);
    expect(find.byKey(const Key('Stats')), findsNothing);
    await closeApp(tester);
  });

  testWidgets('a message does not cover the hang-up button', (tester) async {
    await openApp(tester, phone);
    await signIn(tester);
    await native.connect(await native.receive('sip:200@pbx.test'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('Record')));
    await tester.tap(find.byKey(const Key('Record')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Turn on call recording'), findsOneWidget);
    expect(native.methods, isNot(contains('startRecording')));
    await tester.ensureVisible(find.byKey(const Key('Hang up')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('Hang up')));
    await tester.pumpAndSettle();
    expect(native.methods, contains('hangUpCall'));
    await closeApp(tester);
  });

  for (final (name, size, scale) in [
    ('a small phone', const Size(320, 568), 1.0),
    ('a phone on its side', const Size(640, 360), 1.0),
    ('a phone with large text', phone, 2.0),
    ('a desktop window', const Size(1200, 760), 1.0),
  ]) {
    testWidgets('all pages fit on $name', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await openApp(tester, size);
      await signIn(tester);
      for (final tab in [Icons.history, Icons.settings_outlined]) {
        await tester.tap(find.byIcon(tab));
        await tester.pumpAndSettle();
      }
      await native.connect(await native.receive('sip:200@pbx.test'));
      await native.receive('sip:201@pbx.test', name: 'A long display name');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('Answer')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeApp(tester);
    });
  }
}
