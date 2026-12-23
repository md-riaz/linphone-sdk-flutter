import 'dart:async';

import 'package:material_ui/material_ui.dart';

String formatDuration(Duration duration) {
  String two(int value) => value.toString().padLeft(2, '0');
  final minutes =
      '${two(duration.inMinutes % 60)}:${two(duration.inSeconds % 60)}';
  return duration.inHours > 0 ? '${duration.inHours}:$minutes' : minutes;
}

/// Shows the time since [since]. This timer only redraws text. The plugin runs
/// the SIP event loop itself.
class CallTimer extends StatefulWidget {
  const CallTimer({required this.since, this.style, super.key});

  final DateTime since;
  final TextStyle? style;

  @override
  State<CallTimer> createState() => _CallTimerState();
}

class _CallTimerState extends State<CallTimer> {
  late final Timer _timer = Timer.periodic(
    const Duration(seconds: 1),
    (_) => setState(() {}),
  );

  @override
  void initState() {
    super.initState();
    _timer; // Start the lazy field.
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    formatDuration(DateTime.now().difference(widget.since)),
    style: widget.style,
  );
}
