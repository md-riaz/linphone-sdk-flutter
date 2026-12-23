import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pages/account_page.dart';
import 'pages/home_page.dart';
import 'sip_controller.dart';

void main() => runApp(const SoftphoneApp());

/// A small SIP softphone. Start reading at [SipController].
class SoftphoneApp extends StatefulWidget {
  const SoftphoneApp({super.key});

  @override
  State<SoftphoneApp> createState() => _SoftphoneAppState();
}

class _SoftphoneAppState extends State<SoftphoneApp> {
  final _controller = SipController();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late final StreamSubscription<String> _messages;

  @override
  void initState() {
    super.initState();
    _messages = _controller.messages.listen((text) {
      _messenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
        );
    });
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    unawaited(_messages.cancel());
    _controller.dispose();
    super.dispose();
  }

  static ThemeData _theme(Brightness brightness) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F766E),
      brightness: brightness,
    ),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
    ),
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Softphone example',
    debugShowCheckedModeBanner: false,
    scaffoldMessengerKey: _messenger,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _controller.signedIn
          ? HomePage(controller: _controller)
          : AccountPage(controller: _controller),
    ),
  );
}
