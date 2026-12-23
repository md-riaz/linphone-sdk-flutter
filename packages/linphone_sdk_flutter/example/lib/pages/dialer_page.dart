import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../widgets/keypad.dart';

class DialerPage extends StatefulWidget {
  const DialerPage({required this.controller, required this.onCall, super.key});

  final SipController controller;
  final ValueChanged<String> onCall;

  @override
  State<DialerPage> createState() => _DialerPageState();
}

class _DialerPageState extends State<DialerPage> {
  final _number = TextEditingController();

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _append(String key) => _number.text += key;

  void _backspace() {
    final text = _number.text;
    if (text.isNotEmpty) _number.text = text.substring(0, text.length - 1);
  }

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: ValueListenableBuilder(
          valueListenable: _number,
          builder: (context, value, _) {
            final empty = value.text.trim().isEmpty;
            final ready = widget.controller.online && !widget.controller.busy;
            return Column(
              spacing: 16,
              children: [
                TextField(
                  key: const Key('number'),
                  controller: _number,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall,
                  onSubmitted: empty || !ready ? null : widget.onCall,
                  decoration: InputDecoration(
                    hintText: 'Number or SIP address',
                    border: InputBorder.none,
                    // Balances the delete button, so the text stays centered.
                    prefixIcon: const SizedBox(width: 48),
                    suffixIcon: empty
                        ? const SizedBox(width: 48)
                        : IconButton(
                            tooltip: 'Delete',
                            onPressed: _backspace,
                            icon: const Icon(Icons.backspace_outlined),
                          ),
                  ),
                ),
                Keypad(onKey: _append, onLongPressZero: () => _append('+')),
                SizedBox.square(
                  dimension: 72,
                  child: IconButton.filled(
                    tooltip: 'Call',
                    iconSize: 32,
                    onPressed: empty || !ready
                        ? null
                        : () => widget.onCall(_number.text),
                    icon: const Icon(Icons.call),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
