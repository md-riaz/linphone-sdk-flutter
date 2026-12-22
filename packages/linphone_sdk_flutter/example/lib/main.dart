import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';

void main() => runApp(const MaterialApp(home: SipDemo()));

class SipDemo extends StatefulWidget {
  const SipDemo({super.key});

  @override
  State<SipDemo> createState() => _SipDemoState();
}

class _SipDemoState extends State<SipDemo> {
  final sip = const LinphoneSdk();
  final identity = TextEditingController();
  final registrar = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  final destination = TextEditingController();
  late final StreamSubscription<SipEvent> subscription;
  SipTransport transport = SipTransport.tls;
  String registration = 'Not registered';
  String callState = 'Idle';
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    subscription = sip.events.listen(
      (event) {
        if (!mounted) return;
        setState(() {
          if (event.kind == SipEventKind.registration) {
            registration = event.state;
          }
          if (event.kind == SipEventKind.call) callState = event.state;
        });
      },
      onError: (Object _) {
        if (mounted) {
          setState(() => error = 'Could not subscribe to SDK events.');
        }
      },
    );
  }

  Future<void> run(
    Future<void> Function() action, {
    bool needsMic = false,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (needsMic && !await sip.requestMicrophonePermission()) {
        throw PlatformException(
          code: 'MIC_PERMISSION',
          message: 'Microphone permission was not granted.',
        );
      }
      await action();
    } on PlatformException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    unawaited(subscription.cancel());
    unawaited(sip.shutdown().catchError((Object _) {}));
    for (final controller in [
      identity,
      registrar,
      username,
      password,
      destination,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget field(
    TextEditingController controller,
    String label, {
    bool secret = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(labelText: label),
        obscureText: secret,
        enableSuggestions: false,
        autocorrect: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Linphone Flutter test client')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        field(identity, 'SIP identity'),
        field(registrar, 'Registrar URI'),
        field(username, 'Authentication username'),
        field(password, 'Password', secret: true),
        DropdownButton<SipTransport>(
          value: transport,
          items: SipTransport.values
              .map(
                (value) => DropdownMenuItem(
                  value: value,
                  child: Text(value.name.toUpperCase()),
                ),
              )
              .toList(),
          onChanged: busy
              ? null
              : (value) {
                  if (value != null) setState(() => transport = value);
                },
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: busy
                  ? null
                  : () => run(() async {
                      await sip.register(
                        identity: identity.text,
                        registrar: registrar.text,
                        username: username.text,
                        password: password.text,
                        transport: transport,
                      );
                      if (mounted) password.clear();
                    }),
              child: const Text('Register'),
            ),
            OutlinedButton(
              onPressed: busy ? null : () => run(sip.unregister),
              child: const Text('Unregister'),
            ),
          ],
        ),
        Text('Registration: $registration'),
        field(destination, 'Destination SIP URI'),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: busy
                  ? null
                  : () => run(() => sip.dial(destination.text), needsMic: true),
              child: const Text('Dial'),
            ),
            OutlinedButton(
              onPressed: busy ? null : () => run(sip.answer, needsMic: true),
              child: const Text('Answer'),
            ),
            OutlinedButton(
              onPressed: busy ? null : () => run(sip.hangUp),
              child: const Text('Hang up'),
            ),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => run(() => sip.setMicrophoneMuted(true)),
              child: const Text('Mute'),
            ),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => run(() => sip.setMicrophoneMuted(false)),
              child: const Text('Unmute'),
            ),
          ],
        ),
        Text('Call: $callState'),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
  );
}
