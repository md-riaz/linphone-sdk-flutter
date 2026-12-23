import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../theme.dart';
import '../widgets/fill_or_scroll.dart';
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
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _number,
    builder: (context, value, _) {
      final empty = value.text.trim().isEmpty;
      final ready = widget.controller.online && !widget.controller.busy;
      return FillOrScroll(
        maxWidth: 340,
        alignment: MediaQuery.sizeOf(context).width >= 600
            ? MainAxisAlignment.center
            : MainAxisAlignment.spaceEvenly,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        children: [
          TextField(
            key: const Key('number'),
            controller: _number,
            autocorrect: false,
            keyboardType: TextInputType.url,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: empty ? 20 : 34),
            onSubmitted: empty || !ready ? null : widget.onCall,
            decoration: const InputDecoration(
              hintText: 'Number or SIP address',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
            ),
          ),
          Column(
            spacing: 20,
            children: [
              Keypad(onKey: _append, onLongPressZero: () => _append('+')),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 24,
                children: [
                  const SizedBox(width: 76), // Keeps the call button centered.
                  SizedBox.square(
                    dimension: 76,
                    child: IconButton(
                      tooltip: 'Call',
                      iconSize: 34,
                      style: IconButton.styleFrom(
                        backgroundColor: CallColors.answer,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: CallColors.answer.withValues(
                          alpha: 0.35,
                        ),
                        disabledForegroundColor: Colors.white70,
                      ),
                      onPressed: empty || !ready
                          ? null
                          : () => widget.onCall(_number.text),
                      icon: const Icon(Icons.call),
                    ),
                  ),
                  SizedBox(
                    width: 76,
                    child: empty
                        ? null
                        : IconButton(
                            tooltip: 'Delete',
                            onPressed: _backspace,
                            icon: const Icon(Icons.backspace_outlined),
                          ),
                  ),
                ],
              ),
            ],
          ),
        ],
      );
    },
  );
}
