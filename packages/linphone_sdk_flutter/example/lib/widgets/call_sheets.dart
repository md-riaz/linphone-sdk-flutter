import 'dart:async';

import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import 'keypad.dart';

Future<void> _showSheet(BuildContext context, WidgetBuilder builder) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: builder(context),
      ),
    );

/// Closes its sheet when [call] ends while the sheet is open.
class _WhileLive extends StatefulWidget {
  const _WhileLive({
    required this.controller,
    required this.call,
    required this.child,
  });

  final SipController controller;
  final SipCall call;
  final Widget child;

  @override
  State<_WhileLive> createState() => _WhileLiveState();
}

class _WhileLiveState extends State<_WhileLive> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_check);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_check);
    super.dispose();
  }

  void _check() {
    final live = widget.controller.calls.any(
      (call) => call.id == widget.call.id,
    );
    if (!live) _closeSheet(context);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Pops the sheet once, even if it is already closing.
void _closeSheet(BuildContext context) {
  if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop();
}

/// Sends one tone per key, for example to a voice menu.
Future<void> showDtmfSheet(
  BuildContext context,
  SipController controller,
  SipCall call,
) => _showSheet(
  context,
  (context) => _WhileLive(
    controller: controller,
    call: call,
    child: Center(
      child: Keypad(onKey: (key) => controller.sendDtmf(call, key)),
    ),
  ),
);

Future<void> showAudioSheet(
  BuildContext context,
  SipController controller,
) async {
  final devices = await controller.loadAudioDevices();
  if (!context.mounted) return;
  await _showSheet(
    context,
    (context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (devices.isEmpty) const Text('No audio devices were reported.'),
          for (final (title, choices, current, select) in [
            (
              'Speaker',
              devices.where((device) => device.canPlay),
              controller.outputDevice,
              controller.selectOutput,
            ),
            (
              'Microphone',
              devices.where((device) => device.canRecord),
              controller.inputDevice,
              controller.selectInput,
            ),
          ])
            if (choices.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              for (final device in choices)
                ListTile(
                  title: Text(device.name),
                  selected: device.id == current,
                  trailing: device.id == current
                      ? const Icon(Icons.check)
                      : null,
                  onTap: controller.busy ? null : () => select(device),
                ),
            ],
        ],
      ),
    ),
  );
}

/// Read-only audio statistics of the conference.
Future<void> showStatisticsSheet(
  BuildContext context,
  SipController controller,
) => _showSheet(context, (context) => _Statistics(controller: controller));

/// Asks for a snapshot only while it is on screen.
class _Statistics extends StatefulWidget {
  const _Statistics({required this.controller});

  final SipController controller;

  @override
  State<_Statistics> createState() => _StatisticsState();
}

class _StatisticsState extends State<_Statistics> {
  late final Timer _timer;
  SipConferenceStatistics? _latest;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_closeWithoutConference);
    // The SDK updates the values every second or slower.
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _load());
    unawaited(_load());
  }

  @override
  void dispose() {
    _timer.cancel();
    widget.controller.removeListener(_closeWithoutConference);
    super.dispose();
  }

  void _closeWithoutConference() {
    if (!widget.controller.inConference) _closeSheet(context);
  }

  Future<void> _load() async {
    if (_asking) return;
    _asking = true;
    final latest = await widget.controller.loadConferenceStatistics();
    _asking = false;
    if (!mounted) return;
    setState(() => _latest = latest);
    // The conference can end before the listener above is added.
    _closeWithoutConference();
  }

  String _name(SipCallId id) {
    final call = widget.controller.calls
        .where((call) => call.id == id)
        .firstOrNull;
    return call == null ? 'Call' : widget.controller.nameOf(call);
  }

  static String _show(Object? value, [String unit = '']) => switch (value) {
    null => 'Not measured',
    final double number => '${number.toStringAsFixed(1)}$unit',
    _ => '$value$unit',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final latest = _latest;
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        spacing: 12,
        children: [
          Expanded(child: Text(label)),
          Flexible(child: Text(value, textAlign: TextAlign.end)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Conference statistics', style: theme.textTheme.titleLarge),
        if (latest == null)
          const Text('No statistics are available.')
        else ...[
          row('You', latest.joined ? 'In the conference' : 'Left'),
          row(
            'Echo cancellation',
            latest.echoCancellationEnabled ? 'On' : 'Off',
          ),
          row('Echo canceller', latest.echoCancellerFilter ?? 'SDK default'),
          row('Input route', latest.inputRoute ?? 'Not available'),
          row('Output route', latest.outputRoute ?? 'Not available'),
          for (final leg in latest.legs) ...[
            const SizedBox(height: 12),
            Text(_name(leg.callId), style: theme.textTheme.titleMedium),
            row('Codec', _show(leg.codec)),
            row('Clock rate', _show(leg.clockRateHz, ' Hz')),
            row('Packets sent', _show(leg.packetsSent)),
            row('Packets received', _show(leg.packetsReceived)),
            row('Packets lost', _show(leg.packetsLost)),
            row('Packets late', _show(leg.packetsLate)),
            row('Loss', _show(leg.lossPercent, ' %')),
            row('Late', _show(leg.latePercent, ' %')),
            row('Loss at the other end', _show(leg.remoteLossPercent, ' %')),
            row('Round trip', _show(leg.roundTripMs, ' ms')),
            row('Jitter buffer', _show(leg.jitterBufferMs, ' ms')),
            row('Receiving', _show(leg.receiveKbps, ' kbit/s')),
            row('Sending', _show(leg.sendKbps, ' kbit/s')),
            if (widget.controller.supports(SipCapability.audioLevels)) ...[
              row('Quality (0 to 5)', _show(leg.quality)),
              row('Received level', _show(leg.receivedLevelDb, ' dBm0')),
              row('Sent level', _show(leg.sentLevelDb, ' dBm0')),
            ],
          ],
        ],
      ],
    );
  }
}

Future<void> showTransferSheet(
  BuildContext context,
  SipController controller,
  SipCall call,
) => _showSheet(
  context,
  (context) => _WhileLive(
    controller: controller,
    call: call,
    child: _TransferForm(controller: controller, call: call),
  ),
);

class _TransferForm extends StatefulWidget {
  const _TransferForm({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  State<_TransferForm> createState() => _TransferFormState();
}

class _TransferFormState extends State<_TransferForm> {
  final _target = TextEditingController();

  @override
  void dispose() {
    _target.dispose();
    super.dispose();
  }

  Future<void> _close(Future<bool> request) async {
    if (await request && mounted) _closeSheet(context);
  }

  void _transfer() =>
      _close(widget.controller.transfer(widget.call, _target.text));

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      Text('Transfer call', style: Theme.of(context).textTheme.titleLarge),
      TextField(
        key: const Key('transfer target'),
        controller: _target,
        autocorrect: false,
        keyboardType: TextInputType.url,
        onSubmitted: (_) => _transfer(),
        decoration: const InputDecoration(labelText: 'Number or SIP address'),
      ),
      FilledButton(onPressed: _transfer, child: const Text('Transfer now')),
      // An attended transfer connects two calls that are already established.
      for (final other in widget.controller.transferTargets(widget.call))
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.phone_forwarded),
          title: Text('Connect to ${widget.controller.nameOf(other)}'),
          subtitle: const Text('Joins your two calls and leaves you out'),
          onTap: () => _close(widget.controller.transferTo(widget.call, other)),
        ),
    ],
  );
}
