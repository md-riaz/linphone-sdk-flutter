import 'dart:async';

import 'package:flutter/services.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

import '../sip_controller.dart';
import '../theme.dart';
import '../widgets/avatar.dart';
import '../widgets/call_sheets.dart';
import '../widgets/call_timer.dart';
import '../widgets/fill_or_scroll.dart';

/// Everything about the live calls: ringing, the selected call and the others.
/// It is dark in both themes, so that a call always looks different.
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
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(
        data: appTheme(Brightness.dark),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: CallColors.backdrop,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              child: FillOrScroll(
                children: [
                  if (selected == null && ringing != null) ...[
                    _Header(
                      controller: controller,
                      call: ringing,
                      status: const Text('Incoming call'),
                    ),
                    _AnswerButtons(controller: controller, call: ringing),
                  ],
                  if (selected != null) ...[
                    Column(
                      spacing: 12,
                      children: [
                        if (ringing != null)
                          _WaitingCall(controller: controller, call: ringing),
                        _Header(
                          controller: controller,
                          call: selected,
                          status: _CallStatus(
                            controller: controller,
                            call: selected,
                          ),
                        ),
                        if (selected.conferenceId != null &&
                            selected.conferenceId == controller.conference?.id)
                          _Speakers(controller: controller),
                        for (final call in controller.ongoingCalls)
                          if (call.id != selected.id)
                            _OtherCall(controller: controller, call: call),
                      ],
                    ),
                    _Controls(
                      controller: controller,
                      call: selected,
                      onAddCall: onAddCall,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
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
    final muted = theme.colorScheme.onSurfaceVariant;
    // The caller chooses this text. Show it, but never trust it.
    final name = controller.nameOf(call);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        spacing: 6,
        children: [
          Avatar(name: name, size: 96),
          const SizedBox(height: 6),
          Text(
            name,
            key: const Key('remote name'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          if (call.remoteUri case final uri?)
            Text(
              uri.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: muted),
            ),
          DefaultTextStyle.merge(
            style: theme.textTheme.titleMedium?.copyWith(color: muted),
            child: status,
          ),
        ],
      ),
    );
  }
}

class _CallStatus extends StatelessWidget {
  const _CallStatus({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  Widget build(BuildContext context) {
    final since = controller.connectedAt(call.id);
    final text = switch (call.phase) {
      SipCallPhase.outgoing => 'Calling',
      SipCallPhase.connected => 'Connecting audio',
      SipCallPhase.holding => 'Holding',
      SipCallPhase.held when controller.isHeldByOther(call) =>
        'On hold by the other party',
      SipCallPhase.held => 'On hold',
      SipCallPhase.resuming => 'Resuming',
      SipCallPhase.mediaRunning when controller.hasLeft(call) =>
        'Conference · you left',
      SipCallPhase.mediaRunning when call.conferenceId != null => 'Conference',
      SipCallPhase.mediaRunning => null,
      _ => call.state,
    };
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        if (controller.isRecording(call.id) ||
            controller.isConferenceRecording(call.conferenceId))
          const Icon(
            Icons.fiber_manual_record,
            size: 16,
            color: Colors.redAccent,
            semanticLabel: 'Recording',
          ),
        if (text != null) Flexible(child: Text(text)),
        if (since != null)
          CallTimer(
            since: since,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

/// Who speaks in the conference, on adapters that can tell.
class _Speakers extends StatelessWidget {
  const _Speakers({required this.controller});

  final SipController controller;

  @override
  Widget build(BuildContext context) {
    final conference = controller.conference!;
    final remote = conference.speakingCallIds;
    final local = conference.localSpeaking;
    if (remote == null && local == null) return const SizedBox.shrink();
    final names = [
      if (local ?? false) 'You',
      for (final call in controller.calls)
        if (remote?.contains(call.id) ?? false) controller.nameOf(call),
    ];
    // Always one line, so that the buttons below do not move.
    return Text(
      names.isEmpty ? 'Nobody is speaking' : 'Speaking: ${names.join(', ')}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
  }
}

class _AnswerButtons extends StatelessWidget {
  const _AnswerButtons({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _CallButton(
          label: 'Decline',
          icon: Icons.call_end,
          color: CallColors.end,
          onPressed: () => controller.reject(call),
        ),
        _CallButton(
          label: 'Answer',
          icon: Icons.call,
          color: CallColors.answer,
          onPressed: controller.busy ? null : () => controller.answer(call),
        ),
      ],
    ),
  );
}

/// A second call that rings during the current one.
class _WaitingCall extends StatelessWidget {
  const _WaitingCall({required this.controller, required this.call});

  final SipController controller;
  final SipCall call;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Avatar(name: controller.nameOf(call)),
            title: Text(
              controller.nameOf(call),
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: const Text('Incoming call'),
          ),
          Row(
            spacing: 12,
            children: [
              for (final (label, color, action) in [
                ('Decline', CallColors.end, () => controller.reject(call)),
                (
                  'Answer',
                  CallColors.answer,
                  controller.busy ? null : () => controller.answer(call),
                ),
              ])
                Expanded(
                  child: FilledButton(
                    key: Key(label),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      backgroundColor: color,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: action,
                    child: Text(label),
                  ),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.controller,
    required this.call,
    required this.onAddCall,
  });

  final SipController controller;
  final SipCall call;
  final VoidCallback onAddCall;

  @override
  Widget build(BuildContext context) {
    final idle = !controller.busy;
    final talking = call.phase == SipCallPhase.mediaRunning;
    final resumable = controller.canResume(call);
    final recording = controller.isRecording(call.id);
    final inConference = call.conferenceId != null;
    final mixRecording = controller.isConferenceRecording(call.conferenceId);
    final left = controller.hasLeft(call);
    return Column(
      spacing: 28,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 20,
          children: [
            _CallButton(
              label: controller.muted ? 'Unmute' : 'Mute',
              icon: controller.muted ? Icons.mic_off : Icons.mic,
              active: controller.muted,
              onPressed: idle && talking ? controller.toggleMute : null,
            ),
            _CallButton(
              label: 'Keypad',
              icon: Icons.dialpad,
              onPressed: talking
                  ? () => showDtmfSheet(context, controller, call)
                  : null,
            ),
            if (controller.supports(SipCapability.audioDevices))
              _CallButton(
                label: 'Audio',
                icon: Icons.volume_up,
                onPressed: () => showAudioSheet(context, controller),
              ),
            _CallButton(
              label: resumable ? 'Resume' : 'Hold',
              icon: resumable ? Icons.play_arrow : Icons.pause,
              active: resumable,
              onPressed: idle && (resumable || controller.canHold(call))
                  ? () => controller.toggleHold(call)
                  : null,
            ),
            _CallButton(
              label: 'Add call',
              icon: Icons.add_call,
              onPressed: idle ? onAddCall : null,
            ),
            if (inConference)
              _CallButton(
                label: 'Split',
                icon: Icons.call_split,
                onPressed: idle
                    ? () => controller.removeFromConference(call)
                    : null,
              )
            else if (controller.supports(SipCapability.transfer))
              _CallButton(
                label: 'Transfer',
                icon: Icons.phone_forwarded,
                onPressed: idle && controller.canTransfer(call)
                    ? () => showTransferSheet(context, controller, call)
                    : null,
              ),
            if (inConference &&
                call.conferenceId == controller.conferenceId &&
                controller.supports(SipCapability.conferenceStatistics))
              _CallButton(
                label: 'Stats',
                icon: Icons.query_stats,
                onPressed: () => showStatisticsSheet(context, controller),
              ),
            if (controller.supports(SipCapability.conference))
              _CallButton(
                label: 'Merge',
                icon: Icons.call_merge,
                onPressed: idle && controller.canMerge
                    ? controller.merge
                    : null,
              ),
            if (inConference &&
                call.conferenceId == controller.conference?.id &&
                controller.supports(SipCapability.conferencePresence))
              _CallButton(
                label: left ? 'Rejoin' : 'Leave',
                icon: left ? Icons.headset : Icons.headset_off,
                active: left,
                onPressed: idle
                    ? (left
                          ? controller.rejoinConference
                          : controller.leaveConference)
                    : null,
              ),
            // A conference records its mix, not the single call.
            if (inConference &&
                call.conferenceId == controller.conferenceId &&
                controller.supports(SipCapability.conferenceRecording))
              _CallButton(
                label: mixRecording ? 'Stop' : 'Record',
                icon: mixRecording ? Icons.stop : Icons.fiber_manual_record,
                active: mixRecording,
                onPressed: idle ? controller.toggleConferenceRecording : null,
              )
            else if (controller.supports(SipCapability.recording))
              _CallButton(
                label: recording ? 'Stop' : 'Record',
                icon: recording ? Icons.stop : Icons.fiber_manual_record,
                active: recording,
                // The controller explains why a call cannot be recorded.
                onPressed: idle && talking && !inConference
                    ? () => controller.toggleRecording(call)
                    : null,
              ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 32,
          children: [
            _CallButton(
              label: 'Hang up',
              icon: Icons.call_end,
              color: CallColors.end,
              onPressed: () => controller.hangUp(call),
            ),
            if (inConference)
              _CallButton(
                label: 'End all',
                icon: Icons.groups,
                color: CallColors.end,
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
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: Avatar(name: controller.nameOf(call), size: 40),
      title: Text(controller.nameOf(call), overflow: TextOverflow.ellipsis),
      subtitle: Text(switch (call.phase) {
        SipCallPhase.held when controller.canResume(call) =>
          'On hold · Tap to switch',
        SipCallPhase.held => 'On hold',
        _ when controller.isConferenceRecording(call.conferenceId) =>
          'In conference · recording',
        _ when controller.hasLeft(call) => 'In conference · you left',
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

class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.color,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool active;

  /// Set for the main actions, which are also larger.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return SizedBox(
      width: 72,
      child: Column(
        spacing: 6,
        children: [
          SizedBox.square(
            dimension: color == null ? 60 : 72,
            child: IconButton(
              key: Key(label),
              tooltip: label,
              iconSize: color == null ? 26 : 32,
              style: IconButton.styleFrom(
                backgroundColor:
                    color ?? (active ? Colors.white : Colors.white12),
                foregroundColor: active ? Colors.black : Colors.white,
                disabledBackgroundColor: Colors.white10,
                disabledForegroundColor: Colors.white30,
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
              style: TextStyle(
                fontSize: 12,
                color: enabled ? Colors.white : Colors.white38,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
