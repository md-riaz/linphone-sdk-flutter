import 'dart:async';

import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../widgets/call_sheets.dart';
import '../widgets/call_timer.dart';

/// Everything about the live calls: ringing, the selected call and the others.
class CallPage extends StatelessWidget {
  const CallPage({
    required this.controller,
    required this.onAddCall,
    super.key,
  });

  final SipController controller;
  final VoidCallback onAddCall;

  @override
  Widget build(BuildContext context) {
    final ringing = controller.incomingCall;
    final selected = controller.selectedCall;
    final others = [
      for (final call in controller.ongoingCalls)
        if (call.id != selected?.id) call,
    ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            spacing: 24,
            children: [
              if (ringing != null)
                _IncomingCall(controller: controller, call: ringing),
              if (selected != null)
                _OngoingCall(
                  controller: controller,
                  call: selected,
                  onAddCall: onAddCall,
                ),
              for (final call in others)
                _OtherCall(controller: controller, call: call),
            ],
          ),
        ),
      ),
    );
  }
}

class _CallHeader extends StatelessWidget {
  const _CallHeader({
    required this.controller,
    required this.call,
    required this.status,
  });

  final SipController controller;
  final SipCall call;
  final Widget status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = controller.nameOf(call);
    return Column(
      spacing: 8,
      children: [
        CircleAvatar(
          radius: 44,
          backgroundColor: theme.colorScheme.secondaryContainer,
          foregroundColor: theme.colorScheme.onSecondaryContainer,
          child: const Icon(Icons.person, size: 48),
        ),
        // The caller chooses this text. Show it, but never trust it.
        Text(
          name,
          key: const Key('remote name'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium,
        ),
        if (call.remoteUri case final uri?)
          Text(
            '$uri',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        status,
      ],
    );
  }
}

class _IncomingCall extends StatelessWidget {
  const _IncomingCall({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  Widget build(BuildContext context) => Column(
    spacing: 32,
    children: [
      _CallHeader(
        controller: controller,
        call: call,
        status: const Text('Incoming call'),
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _RoundButton(
            label: 'Decline',
            icon: Icons.call_end,
            background: Theme.of(context).colorScheme.error,
            foreground: Theme.of(context).colorScheme.onError,
            onPressed: () => controller.reject(call),
          ),
          _RoundButton(
            label: 'Answer',
            icon: Icons.call,
            background: Theme.of(context).colorScheme.primary,
            foreground: Theme.of(context).colorScheme.onPrimary,
            onPressed: controller.busy ? null : () => controller.answer(call),
          ),
        ],
      ),
    ],
  );
}

class _OngoingCall extends StatelessWidget {
  const _OngoingCall({
    required this.controller,
    required this.call,
    required this.onAddCall,
  });

  final SipController controller;
  final SipCall call;
  final VoidCallback onAddCall;

  Widget _status() {
    final since = controller.connectedAt(call.id);
    final text = switch (call.phase) {
      SipCallPhase.outgoing => 'Calling',
      SipCallPhase.connected => 'Connecting audio',
      SipCallPhase.holding => 'Holding',
      SipCallPhase.held when controller.isHeldByOther(call) =>
        'On hold by the other party',
      SipCallPhase.held => 'On hold',
      SipCallPhase.resuming => 'Resuming',
      SipCallPhase.mediaRunning when call.conferenceId != null => 'Conference',
      SipCallPhase.mediaRunning => null,
      _ => call.state,
    };
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        if (controller.isRecording(call.id))
          const Icon(
            Icons.fiber_manual_record,
            size: 16,
            color: Colors.red,
            semanticLabel: 'Recording',
          ),
        if (text != null) Flexible(child: Text(text)),
        if (since != null) CallTimer(since: since),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final idle = !controller.busy;
    final talking = call.phase == SipCallPhase.mediaRunning;
    final resumable = controller.canResume(call);
    final recording = controller.isRecording(call.id);
    final colors = Theme.of(context).colorScheme;
    return Column(
      spacing: 24,
      children: [
        _CallHeader(controller: controller, call: call, status: _status()),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 16,
          children: [
            _RoundButton(
              label: controller.muted ? 'Unmute' : 'Mute',
              icon: controller.muted ? Icons.mic_off : Icons.mic,
              active: controller.muted,
              onPressed: idle && talking ? controller.toggleMute : null,
            ),
            _RoundButton(
              label: 'Keypad',
              icon: Icons.dialpad,
              onPressed: talking
                  ? () => showDtmfSheet(context, controller, call)
                  : null,
            ),
            if (controller.supports(SipCapability.audioDevices))
              _RoundButton(
                label: 'Audio',
                icon: Icons.volume_up,
                onPressed: () => showAudioSheet(context, controller),
              ),
            _RoundButton(
              label: resumable ? 'Resume' : 'Hold',
              icon: resumable ? Icons.play_arrow : Icons.pause,
              active: resumable,
              onPressed: idle && (resumable || controller.canHold(call))
                  ? () => controller.toggleHold(call)
                  : null,
            ),
            _RoundButton(
              label: 'Add call',
              icon: Icons.add_call,
              onPressed: idle ? onAddCall : null,
            ),
            if (controller.supports(SipCapability.transfer))
              _RoundButton(
                label: 'Transfer',
                icon: Icons.phone_forwarded,
                onPressed: idle && controller.canTransfer(call)
                    ? () => showTransferSheet(context, controller, call)
                    : null,
              ),
            if (controller.canMerge)
              _RoundButton(
                label: 'Merge',
                icon: Icons.call_merge,
                onPressed: idle ? controller.merge : null,
              ),
            if (recording || controller.canRecord(call))
              _RoundButton(
                label: recording ? 'Stop' : 'Record',
                icon: recording ? Icons.stop : Icons.fiber_manual_record,
                active: recording,
                onPressed: idle ? () => controller.toggleRecording(call) : null,
              ),
            if (call.conferenceId != null)
              _RoundButton(
                label: 'Split',
                icon: Icons.call_split,
                onPressed: idle
                    ? () => controller.removeFromConference(call)
                    : null,
              ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 32,
          children: [
            _RoundButton(
              label: 'Hang up',
              icon: Icons.call_end,
              background: colors.error,
              foreground: colors.onError,
              onPressed: () => controller.hangUp(call),
            ),
            if (call.conferenceId != null)
              _RoundButton(
                label: 'End all',
                icon: Icons.groups,
                background: colors.error,
                foreground: colors.onError,
                onPressed: controller.endConference,
              ),
          ],
        ),
      ],
    );
  }
}

class _OtherCall extends StatelessWidget {
  const _OtherCall({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  Widget build(BuildContext context) => Card.outlined(
    margin: EdgeInsets.zero,
    child: ListTile(
      leading: Icon(
        call.conferenceId != null ? Icons.groups : Icons.phone_paused,
      ),
      title: Text(controller.nameOf(call), overflow: TextOverflow.ellipsis),
      subtitle: Text(switch (call.phase) {
        SipCallPhase.held => 'On hold',
        _ when call.conferenceId != null => 'In conference',
        SipCallPhase.outgoing => 'Calling',
        _ => 'Tap to select',
      }),
      onTap: controller.busy
          ? null
          : () => unawaited(controller.switchTo(call)),
      trailing: IconButton(
        tooltip: 'Hang up ${controller.nameOf(call)}',
        color: Theme.of(context).colorScheme.error,
        onPressed: () => controller.hangUp(call),
        icon: const Icon(Icons.call_end),
      ),
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.background,
    this.foreground,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool active;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 72,
    child: Column(
      spacing: 4,
      children: [
        SizedBox.square(
          dimension: 64,
          child: IconButton.filledTonal(
            key: Key(label),
            tooltip: label,
            iconSize: 28,
            isSelected: active,
            style: background == null
                ? null
                : IconButton.styleFrom(
                    backgroundColor: background,
                    foregroundColor: foreground,
                  ),
            onPressed: onPressed,
            icon: Icon(icon),
          ),
        ),
        // The tooltip already gives screen readers this text.
        ExcludeSemantics(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
      ],
    ),
  );
}
