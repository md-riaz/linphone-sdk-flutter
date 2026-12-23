import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../widgets/call_timer.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({
    required this.controller,
    required this.onCall,
    super.key,
  });

  final SipController controller;
  final ValueChanged<String> onCall;

  @override
  Widget build(BuildContext context) {
    final history = controller.history;
    if (history.isEmpty) {
      return const Center(
        child: Text('Calls you make or receive appear here.'),
      );
    }
    return ListView.builder(
      itemCount: history.length,
      itemBuilder: (context, index) => _tile(context, history[index]),
    );
  }

  Widget _tile(BuildContext context, CallRecord call) {
    final missed = call.result == CallResult.missed;
    final color = missed ? Theme.of(context).colorScheme.error : null;
    final time = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(call.startedAt));
    final result = switch (call.result) {
      CallResult.completed => formatDuration(call.duration),
      CallResult.missed => 'Missed',
      CallResult.declined => 'Declined',
      CallResult.notCompleted => 'Not completed',
    };
    return ListTile(
      leading: Icon(
        missed
            ? Icons.call_missed
            : call.incoming
            ? Icons.call_received
            : Icons.call_made,
        color: color,
      ),
      title: Text(call.name, style: TextStyle(color: color)),
      subtitle: Text('$time · $result'),
      trailing: IconButton(
        tooltip: 'Call ${call.name}',
        onPressed: call.address == null || !controller.online || controller.busy
            ? null
            : () => onCall('${call.address}'),
        icon: const Icon(Icons.call_outlined),
      ),
    );
  }
}
