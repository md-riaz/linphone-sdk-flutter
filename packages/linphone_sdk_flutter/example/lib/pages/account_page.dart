import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({required this.controller, super.key});

  final SipController controller;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _form = GlobalKey<FormState>();
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _authUser = TextEditingController();
  final _displayName = TextEditingController();
  SipTransport _transport = SipTransport.tls;
  bool _showPassword = false;

  @override
  void dispose() {
    for (final field in [_server, _user, _password, _authUser, _displayName]) {
      field.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    widget.controller.signIn(
      server: _server.text,
      user: _user.text,
      password: _password.text,
      authUser: _authUser.text,
      displayName: _displayName.text,
      transport: _transport,
    );
  }

  String? _required(String? value) =>
      (value ?? '').trim().isEmpty ? 'Required' : null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waiting = widget.controller.signingIn;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          Icons.phone_in_talk,
                          color: theme.colorScheme.onPrimary,
                        ),
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Text(
                          'Connect your SIP account',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Use the details from your phone service or PBX.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    TextFormField(
                      key: const Key('server'),
                      controller: _server,
                      enabled: !waiting,
                      validator: _required,
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Server',
                        hintText: 'sip.example.com:5061',
                        prefixIcon: Icon(Icons.dns_outlined),
                      ),
                    ),
                    TextFormField(
                      key: const Key('user'),
                      controller: _user,
                      enabled: !waiting,
                      validator: _required,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'User name or extension',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    if (widget.controller.supports(
                      SipCapability.accountOptions,
                    ))
                      TextFormField(
                        key: const Key('displayName'),
                        controller: _displayName,
                        enabled: !waiting,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: 'Display name (optional)',
                          prefixIcon: Icon(Icons.badge_outlined),
                        ),
                      ),
                    TextFormField(
                      key: const Key('password'),
                      controller: _password,
                      enabled: !waiting,
                      validator: _required,
                      autocorrect: false,
                      enableSuggestions: false,
                      obscureText: !_showPassword,
                      onFieldSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          tooltip: _showPassword
                              ? 'Hide password'
                              : 'Show password',
                          onPressed: () =>
                              setState(() => _showPassword = !_showPassword),
                          icon: Icon(
                            _showPassword
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                        ),
                      ),
                    ),
                    SegmentedButton<SipTransport>(
                      showSelectedIcon: false,
                      segments: [
                        for (final value in SipTransport.values)
                          ButtonSegment(
                            value: value,
                            label: Text(value.name.toUpperCase()),
                          ),
                      ],
                      selected: {_transport},
                      onSelectionChanged: waiting
                          ? null
                          : (value) =>
                                setState(() => _transport = value.single),
                    ),
                    if (_transport != SipTransport.tls)
                      Text(
                        'UDP and TCP send SIP messages without encryption.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                    ExpansionTile(
                      title: const Text('Advanced'),
                      shape: const Border(),
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.symmetric(vertical: 8),
                      children: [
                        TextFormField(
                          controller: _authUser,
                          enabled: !waiting,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Authentication user name',
                            helperText: 'Only if it differs from the user name',
                          ),
                        ),
                      ],
                    ),
                    if (waiting)
                      OutlinedButton.icon(
                        onPressed: widget.controller.signOut,
                        icon: const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        label: const Text('Signing in. Tap to cancel'),
                      )
                    else
                      FilledButton(
                        onPressed: widget.controller.busy ? null : _submit,
                        child: const Text('Sign in'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
