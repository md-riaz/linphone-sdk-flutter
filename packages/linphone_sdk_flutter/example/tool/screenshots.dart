// Renders the pictures in screenshots/ from the real widgets and demo data:
//   flutter test --update-goldens tool/screenshots.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter_example/main.dart';
import 'package:material_ui/material_ui.dart';

import '../test/fake_sip.dart';

const _phone = Size(390, 844);
const _desktop = Size(1120, 760);

void main() {
  setUpAll(() async {
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    for (final (family, files) in [
      (
        'Roboto',
        ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf'],
      ),
      ('MaterialIcons', ['MaterialIcons-Regular.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final file in files) {
        loader.addFont(
          File('$fonts/$file')
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)),
        );
      }
      await loader.load();
    }
  });

  void shot(
    String name,
    Size size,
    Brightness brightness,
    Future<void> Function(WidgetTester tester, FakeSip sip) prepare,
  ) => testWidgets(name, (tester) async {
    debugDisableShadows = false;
    tester.view
      ..devicePixelRatio = 2
      ..physicalSize = size * 2;
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final sip = FakeSip();
    await tester.pumpWidget(const SoftphoneApp());
    await tester.pumpAndSettle();
    await prepare(tester, sip);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(SoftphoneApp),
      matchesGoldenFile('../screenshots/$name.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    debugDisableShadows = true;
  });

  shot('account-light', _phone, Brightness.light, (_, _) async {});
  shot('dialer-light', _phone, Brightness.light, (tester, sip) async {
    await _signIn(tester);
    await tester.enterText(find.byKey(const Key('number')), '102');
    FocusManager.instance.primaryFocus?.unfocus();
  });
  shot('incoming-light', _phone, Brightness.light, (tester, sip) async {
    await _signIn(tester);
    await sip.receive('sip:102@sip.example.com', name: 'Reception');
  });
  shot('call', _phone, Brightness.light, (tester, sip) async {
    await _signIn(tester);
    await _twoCalls(tester, sip);
  });
  shot('recent-dark', _phone, Brightness.dark, (tester, sip) async {
    await _signIn(tester);
    await _history(sip);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recent'));
  });
  shot('settings-light', _phone, Brightness.light, (tester, sip) async {
    await _signIn(tester);
    await tester.tap(find.text('Settings'));
  });
  shot('desktop-light', _desktop, Brightness.light, (tester, sip) async {
    await _signIn(tester);
    await _history(sip);
    await _twoCalls(tester, sip);
    await tester.tap(find.text('Recent'));
  });
}

Future<void> _signIn(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('server')), 'sip.example.com');
  await tester.enterText(find.byKey(const Key('user')), '100');
  await tester.enterText(find.byKey(const Key('password')), 'demo');
  await tester.tap(find.text('Sign in'));
  await tester.pumpAndSettle();
}

Future<void> _twoCalls(WidgetTester tester, FakeSip sip) async {
  final first = await sip.receive(
    'sip:101@sip.example.com',
    name: 'Support Desk',
  );
  await sip.connect(first);
  await sip.setState(first, 'Paused');
  await sip.connect(
    await sip.receive('sip:102@sip.example.com', name: 'Reception'),
  );
  await tester.pumpAndSettle();
}

Future<void> _history(FakeSip sip) async {
  for (final (user, name, answered) in [
    ('110', 'Nadia Karim', true),
    ('111', 'Warehouse', false),
    ('112', null, true),
    ('113', 'Support Desk', true),
  ]) {
    final id = await sip.receive('sip:$user@sip.example.com', name: name);
    if (answered) await sip.connect(id);
    await sip.setState(id, 'End');
  }
}
