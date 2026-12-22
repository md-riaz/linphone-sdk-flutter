import 'package:material_ui/material_ui.dart';
import 'package:linphone_sdk_flutter/android_typed.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String message;
  try {
    final catalog = await describeAndroidLinphone();
    final sdk = await openAndroidLinphone();
    try {
      final version = await sdk.javaCore.getVersion();
      if (version != catalog.sdkVersion) {
        throw StateError('SDK and catalog do not match: $version');
      }
      final address = await sdk.javaFactory.createAddress(
        'sip:demo@example.test',
      );
      if (address == null) {
        throw StateError('Could not parse test SIP address.');
      }
      final uri = await address.asStringUriOnly();
      await address.disposeHandle();
      if (uri != 'sip:demo@example.test') {
        throw StateError('Unexpected test URI: $uri');
      }
      if (await sdk.javaCore.getCurrentCall() != null) {
        throw StateError('A fresh core unexpectedly has a current call.');
      }
      message =
          'PASS: Liblinphone $version. Core and typed Java calls completed.';
    } finally {
      await sdk.close();
    }
  } on Object catch (error) {
    message = 'FAIL: $error';
  }
  debugPrint(message);
  runApp(
    MaterialApp(
      home: Scaffold(body: Center(child: Text(message))),
    ),
  );
}
