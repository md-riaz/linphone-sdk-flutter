import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../widgets/avatar.dart';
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
    final theme = Theme.of(context);
    if (history.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            spacing: 8,
            children: [
              Icon(
                Icons.history,
                size: 48,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              Text('No calls yet', style: theme.textTheme.titleMedium),
              Text(
                'Calls you make or receive appear here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: history.length,
          separatorBuilder: (_, _) => const Divider(indent: 76),
          itemBuilder: (context, index) => _tile(context, history[index]),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, CallRecord call) {
    final colors = Theme.of(context).colorScheme;
    final missed = call.result == CallResult.missed;
    final time = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(call.startedAt));
    final result = switch (call.result) {
      CallResult.completed =>
        '${call.incoming ? 'Incoming' : 'Outgoing'} · '
            '${formatDuration(call.duration)}',
      CallResult.missed => 'Missed',
      CallResult.declined => 'Declined',
      CallResult.notCompleted => 'Not completed',
    };
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Avatar(name: call.name),
      title: Text(
        call.name,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w500,
          color: missed ? colors.error : null,
        ),
      ),
      subtitle: Row(
        spacing: 4,
        children: [
          Icon(
            missed
                ? Icons.call_missed
                : call.incoming
                ? Icons.call_received
                : Icons.call_made,
            size: 16,
            color: missed ? colors.error : colors.onSurfaceVariant,
          ),
          Flexible(child: Text('$result · $time')),
        ],
      ),
      trailing: IconButton(
        tooltip: 'Call ${call.name}',
        color: colors.primary,
        onPressed: call.address == null || !controller.online || controller.busy
            ? null
            : () => onCall('${call.address}'),
        icon: const Icon(Icons.call_outlined),
      ),
    );
  }
}
