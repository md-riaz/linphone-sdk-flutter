import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';

Future<void> showDiagnostics(BuildContext context, SipController controller) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DiagnosticsPage(controller: controller),
      ),
    );

/// The SDK log of this run. Nothing is written to disk.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({required this.controller, super.key});

  final SipController controller;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  SipController get _sip => widget.controller;

  @override
  void initState() {
    super.initState();
    _sip.addListener(_showIncomingCall);
  }

  @override
  void dispose() {
    _sip.removeListener(_showIncomingCall);
    super.dispose();
  }

  // The call screen is below this page.
  void _showIncomingCall() {
    if (_sip.incomingCall != null && ModalRoute.of(context)!.isCurrent) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _copy() =>
      Clipboard.setData(ClipboardData(text: _sip.logLines.join('\n')));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Diagnostics')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([_sip, _sip.logRevision]),
        builder: (context, _) {
          final lines = _sip.logLines.toList();
          return CustomScrollView(
            slivers: [
              SliverList.list(
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Logs can hold phone numbers, SIP addresses and '
                      'authentication data. They stay in memory and this app '
                      'does not save them. Check them before you share them.',
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('Collect SDK logs'),
                    value: _sip.collectingLogs,
                    onChanged: _sip.busy ? null : _sip.setCollectLogs,
                  ),
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: lines.isEmpty
                            ? null
                            : () => unawaited(_copy()),
                        child: const Text('Copy'),
                      ),
                      TextButton(
                        onPressed: lines.isEmpty ? null : _sip.clearLogs,
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                ],
              ),
              SliverPadding(
                padding: const EdgeInsets.all(16),
                sliver: SliverList.builder(
                  itemCount: lines.length,
                  itemBuilder: (context, index) => Text(
                    lines[index],
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
