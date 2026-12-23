import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter_example/sip_address.dart';

void main() {
  final account = SipAccount(
    user: ' 100 ',
    server: 'sip:pbx.example.test:5061',
  );

  test('builds the identity without the port and the registrar with it', () {
    expect(account.identity, 'sip:100@pbx.example.test');
    expect(account.registrar, 'sip:pbx.example.test:5061');
    expect(
      SipAccount(user: 'a', server: '[2001:db8::1]:5060').identity,
      'sip:a@[2001:db8::1]',
    );
  });

  test('completes short numbers and keeps full addresses', () {
    for (final (input, expected) in [
      ('101', 'sip:101@pbx.example.test'),
      ('+8801', 'sip:+8801@pbx.example.test'),
      ('*97', 'sip:*97@pbx.example.test'),
      ('#31#101', 'sip:%2331%23101@pbx.example.test'),
      ('bob@other.test', 'sip:bob@other.test'),
      ('sips:bob@other.test:5061', 'sips:bob@other.test:5061'),
      ('sip:%2331@other.test', 'sip:%2331@other.test'),
    ]) {
      expect('${account.resolve(input)}', expected, reason: input);
    }
  });

  test('a history address can be dialed again unchanged', () {
    final uri = account.resolve('#31#101');
    expect(account.resolve('$uri'), uri);
    expect(shortAddress(uri), '#31#101');
  });

  test('rejects unusable input', () {
    for (final input in ['', '  ', '1 2', '@host.test', 'bob@']) {
      expect(() => account.resolve(input), throwsFormatException);
    }
    expect(
      () => SipAccount(user: '100', server: 'https://pbx.test/'),
      throwsFormatException,
    );
    expect(
      () => SipAccount(user: 'a@b', server: 'pbx.test'),
      throwsFormatException,
    );
  });
}
