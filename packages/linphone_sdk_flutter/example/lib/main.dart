import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pages/account_page.dart';
import 'pages/home_page.dart';
import 'sip_controller.dart';
import 'theme.dart';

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
    _messages = _controller.messages.listen(_showMessage);
    unawaited(_controller.start());
  }

  void _showMessage(String text) {
    final messenger = _messenger.currentState;
    if (messenger == null) return;
    final wide = MediaQuery.sizeOf(messenger.context).width >= 600;
    // Keep the hang-up button free during a call.
    final bottom = _controller.calls.isEmpty ? 16.0 : 136.0;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          // A server's text can be long.
          content: Text(text, maxLines: 4, overflow: TextOverflow.ellipsis),
          behavior: SnackBarBehavior.floating,
          width: wide ? 420 : null,
          margin: wide ? null : EdgeInsets.fromLTRB(16, 0, 16, bottom),
        ),
      );
  }

  @override
  void dispose() {
    unawaited(_messages.cancel());
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Softphone example',
    debugShowCheckedModeBanner: false,
    scaffoldMessengerKey: _messenger,
    theme: appTheme(Brightness.light),
    darkTheme: appTheme(Brightness.dark),
    home: ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _controller.signedIn
          ? HomePage(controller: _controller)
          : AccountPage(controller: _controller),
    ),
  );
}
