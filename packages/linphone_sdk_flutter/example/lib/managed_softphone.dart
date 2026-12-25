import 'dart:async';

import 'package:flutter/services.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:material_ui/material_ui.dart';

void main() => runApp(const MaterialApp(home: ManagedSoftphone()));

/// Disposable-account sample; no advanced API, pointers, timer or live defaults.
class ManagedSoftphone extends StatefulWidget {
  const ManagedSoftphone({super.key});

  @override
  State<ManagedSoftphone> createState() => _ManagedSoftphoneState();
}

class _ManagedSoftphoneState extends State<ManagedSoftphone> {
  static const sdk = LinphoneSdk();
  final identity = TextEditingController();
  final registrar = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  final destination = TextEditingController();
  final path = TextEditingController();
  final selected = <SipCallId>{};
  final armed = <SipCallId, SipRecordingPath>{};
  late final StreamSubscription<SipEvent> subscription;
  Set<SipCapability> capabilities = {};
  List<SipCall> calls = [];
  SipConferenceId? conference;
  SipRegistrationPhase registration = SipRegistrationPhase.idle;
  String message = '';
  bool busy = false;
  bool dnd = false;
  bool muted = false;
  int refreshGeneration = 0;

  bool has(SipCapability capability) => capabilities.contains(capability);
  Uri get target => Uri.parse(destination.text.trim());
  SipRecordingPath? get recordingPath =>
      path.text.trim().isEmpty ? null : SipRecordingPath(path.text.trim());

  @override
  void initState() {
    super.initState();
    subscription = sdk.events.listen(
      onEvent,
      onError: (Object error) {
        if (mounted) setState(() => message = 'Could not read SDK events.');
      },
    );
    unawaited(
      run(() async {
        final reported = await sdk.getManagedCapabilities();
        if (mounted) setState(() => capabilities = reported);
      }),
    );
  }

  void onEvent(SipEvent event) {
    if (!mounted) return;
    setState(() {
      if (event.registrationPhase case final phase?) registration = phase;
      if (event.kind == SipEventKind.recording ||
          event.kind == SipEventKind.conference) {
        message = '${event.kind.name}: ${event.state}';
      }
      if (event.conferencePhase == SipConferencePhase.ended ||
          event.state == 'CreationFailed') {
        if (conference == event.conferenceId) conference = null;
      } else if (event.kind == SipEventKind.conference) {
        // A conference can exist although the request for it failed.
        conference = event.conferenceId ?? conference;
      }
      if (event.callPhase == SipCallPhase.ended ||
          event.callPhase == SipCallPhase.failed) {
        selected.remove(event.callId);
        armed.remove(event.callId);
      }
    });
    if (event.kind == SipEventKind.call ||
        event.kind == SipEventKind.conference) {
      unawaited(refresh().catchError((Object _) {}));
    }
  }

  Future<void> refresh() async {
    if (!has(SipCapability.multiCall)) return;
    final generation = ++refreshGeneration;
    final result = await sdk.getCalls();
    if (!mounted || generation != refreshGeneration) return;
    final visible = result
        .where(
          (call) =>
              call.phase != SipCallPhase.ended &&
              call.phase != SipCallPhase.failed,
        )
        .toList();
    setState(() {
      calls = visible;
      selected.retainAll(visible.map((call) => call.id));
    });
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      await operation();
      await refresh();
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => message = 'SDK could not complete the action: ${error.code}',
        );
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => message = 'Action unavailable: ${error.runtimeType}');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> withMic(Future<void> Function() operation) async {
    if (!await sdk.requestMicrophonePermission()) {
      throw PlatformException(code: 'MIC_PERMISSION_DENIED');
    }
    await operation();
  }

  @override
  void dispose() {
    ++refreshGeneration;
    unawaited(subscription.cancel());
    unawaited(sdk.shutdown().catchError((Object _) {}));
    for (final controller in [
      identity,
      registrar,
      username,
      password,
      destination,
      path,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget field(
    TextEditingController controller,
    String label, {
    bool secret = false,
  }) => TextField(
    controller: controller,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: label),
  );

  Widget action(String label, Future<void> Function()? operation) =>
      OutlinedButton(
        onPressed: busy || operation == null ? null : () => run(operation),
        child: Text(label),
      );

  Widget buttons(List<Widget> children) =>
      Wrap(spacing: 8, runSpacing: 8, children: children);

  Widget callCard(SipCall call) {
    final id = call.id;
    final activeConference = conference;
    final ready = call.phase == SipCallPhase.mediaRunning;
    final file = armed[id];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CheckboxListTile(
              title: Text(
                call.remoteDisplayName ??
                    call.remoteUri?.toString() ??
                    call.direction.name,
              ),
              subtitle: Text(call.state),
              value: selected.contains(id),
              onChanged:
                  busy ||
                      !has(SipCapability.conference) ||
                      !const {
                        SipCallPhase.mediaRunning,
                        SipCallPhase.held,
                      }.contains(call.phase)
                  ? null
                  : (checked) => setState(() {
                      if (checked == true) {
                        selected.add(id);
                      } else {
                        selected.remove(id);
                      }
                    }),
            ),
            buttons([
              if (call.phase == SipCallPhase.incoming) ...[
                action(
                  'Answer',
                  () => withMic(() async {
                    final file = recordingPath;
                    await sdk.answerCall(id, recordFilePath: file);
                    if (file != null) armed[id] = file;
                  }),
                ),
                action('Reject', () => sdk.rejectCall(id)),
              ],
              action('Hang up', () => sdk.hangUpCall(id)),
              if (ready && call.conferenceId == null)
                action('Hold', () => sdk.holdCall(id)),
              if (call.phase == SipCallPhase.held)
                action('Resume', () => sdk.resumeCall(id)),
              if (ready)
                action(
                  'Send DTMF 5',
                  () => sdk.sendDtmf(id, SipDtmfTone.digit5),
                ),
              if (has(SipCapability.recording) &&
                  file != null &&
                  call.conferenceId == null) ...[
                action(
                  'Record WAV',
                  ready ? () => sdk.startRecording(id, file) : null,
                ),
                action('Stop recording', () => sdk.stopRecording(id)),
              ],
              if (activeConference != null) ...[
                action(
                  'Add to conference',
                  () => sdk.addConferenceCall(activeConference, id),
                ),
                action(
                  'Remove from conference',
                  () => sdk.removeConferenceCall(activeConference, id),
                ),
              ],
              if (has(SipCapability.transfer) && ready) ...[
                action(
                  'Transfer to destination',
                  () => sdk.transferCall(id, target),
                ),
                if (selected.length == 1 && !selected.contains(id))
                  action(
                    'Transfer to selected call',
                    () => sdk.transferCallToCall(id, selected.single),
                  ),
              ],
            ]),
          ],
        ),
      ),
    );
  }

  Future<void> selectAudioOutput() async {
    final devices = (await sdk.getAudioDevices()).where(
      (device) => device.canPlay,
    );
    if (!mounted) return;
    final id = await showDialog<SipAudioDeviceId>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Playback device'),
        children: [
          for (final device in devices)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(device.id),
              child: Text(device.name),
            ),
        ],
      ),
    );
    if (id != null) await sdk.setAudioDevices(outputId: id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Managed SIP lab client')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Capabilities: ${capabilities.map((capability) => capability.name).join(', ')}',
        ),
        field(identity, 'Disposable SIP identity'),
        field(registrar, 'Disposable registrar URI'),
        field(username, 'Authentication username'),
        field(password, 'Password', secret: true),
        buttons([
          action('Register', () async {
            await sdk.register(
              identity: identity.text,
              registrar: registrar.text,
              username: username.text,
              password: password.text,
            );
            if (mounted) password.clear();
          }),
          action('Unregister', sdk.unregister),
        ]),
        Text('Registration: ${registration.name}'),
        field(destination, 'Destination SIP URI'),
        if (has(SipCapability.recording) ||
            has(SipCapability.conferenceRecording))
          field(path, 'Optional fresh absolute WAV path'),
        buttons([
          if (has(SipCapability.multiCall))
            action(
              'Dial',
              registration == SipRegistrationPhase.registered
                  ? () => withMic(() async {
                      final file = recordingPath;
                      final id = await sdk.dialCall(
                        target,
                        recordFilePath: file,
                      );
                      if (file != null) armed[id] = file;
                    })
                  : null,
            ),
          if (has(SipCapability.doNotDisturb))
            action(dnd ? 'Disable DND' : 'Enable DND', () async {
              await sdk.setDoNotDisturb(!dnd);
              if (mounted) setState(() => dnd = !dnd);
            }),
          action(
            muted ? 'Unmute' : 'Mute',
            calls.isEmpty
                ? null
                : () async {
                    await sdk.setMicrophoneMuted(!muted);
                    if (mounted) setState(() => muted = !muted);
                  },
          ),
          if (has(SipCapability.audioDevices))
            action('Playback device', selectAudioOutput),
          if (has(SipCapability.conference))
            action(
              'Merge selected calls',
              selected.length < 2 || conference != null
                  ? null
                  : () async {
                      final value = await sdk.createConference(
                        selected.toList(),
                      );
                      if (mounted) setState(() => conference = value);
                    },
            ),
          if (conference case final id?) ...[
            if (has(SipCapability.conferencePresence)) ...[
              action('Leave conference', () => sdk.leaveConference(id)),
              action('Rejoin conference', () => sdk.rejoinConference(id)),
            ],
            if (has(SipCapability.conferenceRecording)) ...[
              action('Record conference', () async {
                final file = recordingPath;
                if (file == null) {
                  throw const FormatException('Enter a WAV path.');
                }
                await sdk.startConferenceRecording(id, file);
              }),
              action(
                'Stop conference recording',
                () => sdk.stopConferenceRecording(id),
              ),
            ],
            if (has(SipCapability.conferenceStatistics))
              action('Conference statistics', () async {
                final statistics = await sdk.getConferenceStatistics(id);
                if (!mounted) return;
                setState(
                  () => message = [
                    for (final leg in statistics.legs)
                      '${leg.callId.value}: ${leg.codec ?? 'not measured'}, '
                          'received ${leg.packetsReceived ?? 'not measured'}, '
                          'lost ${leg.packetsLost ?? 'not measured'}',
                  ].join('\n'),
                );
              }),
            action('End conference', () async {
              await sdk.endConference(id);
              if (mounted) setState(() => conference = null);
            }),
          ],
        ]),
        if (message.isNotEmpty) Text(message),
        ...calls.map(callCard),
      ],
    ),
  );
}
