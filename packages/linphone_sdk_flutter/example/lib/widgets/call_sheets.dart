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
