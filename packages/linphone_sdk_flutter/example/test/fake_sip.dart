import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the native adapter on the plugin's own channels, so the tests
/// run the real `LinphoneSdk`. It imitates the event order, not SIP or audio.
class FakeSip {
  FakeSip() {
    _messenger
      ..setMockMethodCallHandler(_methods, _handle)
      ..setMockMethodCallHandler(const MethodChannel(_events), (_) async {
        return null;
      })
      ..setMockMethodCallHandler(_settings, (call) async {
        if (call.method == 'save') saved = call.arguments as Map?;
        return call.method == 'load' ? saved : null;
      });
    addTearDown(() {
      _messenger
        ..setMockMethodCallHandler(_methods, null)
        ..setMockMethodCallHandler(const MethodChannel(_events), null)
        ..setMockMethodCallHandler(_settings, null);
    });
  }

  static const _methods = MethodChannel('linphone_sdk_flutter/methods');
  static const _events = 'linphone_sdk_flutter/events';
  static const _settings = MethodChannel(
    'linphone_sdk_flutter_example/settings',
  );

  /// What the Android app of the example keeps for the process.
  Map<Object?, Object?>? saved;

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final log = <MethodCall>[];
  final calls = <String, Map<String, Object?>>{};

  /// Method name to the error that it returns.
  final failures = <String, PlatformException>{};
  bool microphone = true;
  bool acceptPassword = true;
  bool confirmHold = true;

  /// False imitates an adapter without `conferencePresence`.
  bool presence = true;

  /// False imitates an adapter without `conferenceRecording`.
  bool conferenceRecording = true;
  bool _recordingMix = false;

  /// True imitates an adapter with `endedCalls`.
  bool keepsEndedCalls = false;

  /// What `takeEndedCalls` returns next.
  final ended = <Map<String, Object?>>[];

  /// True imitates an adapter with `accountOptions`.
  bool accountOptions = false;

  /// False imitates an adapter without `conferenceStatistics`.
  bool conferenceStatistics = true;

  /// True imitates the Android adapter's `foregroundService`.
  bool foregroundService = false;
  bool serviceRunning = false;

  /// More capability names than the ones above.
  List<String> extraCapabilities = [];

  /// The `result` of a failed registration.
  Map<String, Object?>? failure;

  /// `speakingCallIds` and `localSpeaking` of the conference, when set.
  Map<String, Object?> speakers = {};

  /// The answer of `getAccounts`.
  List<Map<String, Object?>> accounts = [];

  /// Whether the local user is in the conference.
  bool joined = false;
  bool _account = false;
  int _nextId = 0;

  List<String> get methods => [for (final call in log) call.method];
  Object? argumentsOf(String method) =>
      log.lastWhere((call) => call.method == method).arguments;

  Future<void> emit(Map<String, Object?> event) =>
      _messenger.handlePlatformMessage(
        _events,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) {},
      );

  Future<void> registration(String state) => emit({
    'kind': 'registration',
    'state': state,
    if (state == 'Failed') 'result': ?failure,
  });

  Future<void> setState(String id, String state) async {
    final call = calls[id]!..['state'] = state;
    final event = {...call, 'kind': 'call', 'callId': id};
    final over = const {'End', 'Error'}.contains(state);
    if (over) {
      calls.remove(id);
      // The adapters keep the entry before they send the event.
      if (keepsEndedCalls) ended.add(endedCall(id, call));
    }
    await emit(event);
    // A conference stays with one member and ends with the last one.
    if (over && call['conferenceId'] != null) await _conferenceChanged();
  }

  /// An entry of `takeEndedCalls` for [call].
  Map<String, Object?> endedCall(
    String id,
    Map<String, Object?> call, {
    int durationMs = 0,
    String? outcome,
  }) => {
    'id': id,
    'direction': call['direction'],
    'remoteUri': ?call['remoteUri'],
    'remoteDisplayName': ?call['remoteDisplayName'],
    'startedAtMs': DateTime.utc(2026, 1, 2, 3, 4).millisecondsSinceEpoch,
    'durationMs': durationMs,
    'outcome': ?outcome,
  };

  List<String> get _members => [
    for (final entry in calls.entries)
      if (entry.value['conferenceId'] != null) entry.key,
  ];

  Map<String, Object?> _conference(String state) => {
    'id': 'room',
    'state': state,
    'joined': joined,
    'callIds': _members,
    ...speakers,
  };

  /// Reports who speaks now.
  Future<void> speak(List<String> callIds, {bool local = false}) {
    speakers = {'speakingCallIds': callIds, 'localSpeaking': local};
    return _conferenceChanged();
  }

  Future<void> _conferenceChanged() async {
    final state = _members.isEmpty ? 'Deleted' : 'Created';
    if (_members.isEmpty) {
      joined = false;
      // The adapters finalize the file before the conference is gone.
      if (_recordingMix) await _mixRecording('Stopped');
    }
    await emit({
      'kind': 'conference',
      'state': state,
      'conferenceId': 'room',
      if (presence) 'conference': _conference(state),
    });
  }

  Future<void> _mixRecording(String state) {
    _recordingMix = state == 'Started';
    return emit({'kind': 'recording', 'state': state, 'conferenceId': 'room'});
  }

  /// Another call takes the audio, so the SDK leaves the conference itself.
  Future<void> _takeAudio() async {
    if (!joined) return;
    joined = false;
    await _conferenceChanged();
  }

  Future<String> receive(String uri, {String? name}) async {
    final id = _add('incoming', uri, name);
    await setState(id, 'IncomingReceived');
    return id;
  }

  Future<void> connect(String id) async {
    await setState(id, 'Connected');
    await setState(id, 'StreamsRunning');
  }

  String _add(String direction, String uri, [String? name]) {
    final id = 'call-${++_nextId}';
    calls[id] = {
      'id': id,
      'direction': direction,
      'state': 'Idle',
      'remoteUri': uri,
      'remoteDisplayName': ?name,
    };
    return id;
  }

  Future<Object?> _handle(MethodCall call) async {
    log.add(call);
    if (failures[call.method] case final failure?) throw failure;
    final arguments = (call.arguments as Map?) ?? const {};
    final id = arguments['callId'] as String?;
    switch (call.method) {
      case 'getManagedCapabilities':
        return [
          'multiCall',
          'recording',
          'doNotDisturb',
          'conference',
          'audioDevices',
          'transfer',
          if (presence) 'conferencePresence',
          if (conferenceRecording) 'conferenceRecording',
          if (conferenceStatistics) 'conferenceStatistics',
          if (foregroundService) 'foregroundService',
          if (keepsEndedCalls) 'endedCalls',
          if (accountOptions) 'accountOptions',
          ...extraCapabilities,
        ];
      case 'startForegroundService':
        serviceRunning = true;
      case 'stopForegroundService':
        serviceRunning = false;
      case 'isForegroundServiceRunning':
        return serviceRunning;
      case 'requestNotificationPermission':
        return true;
      case 'takeEndedCalls':
        final taken = [...ended];
        ended.clear();
        return taken;
      case 'getAccounts':
        return accounts;
      case 'register':
        // The Apple adapters refuse a second account in one session.
        if (_account) throw PlatformException(code: 'ACCOUNT_EXISTS');
        _account = true;
        await registration('Progress');
        await registration(acceptPassword ? 'Ok' : 'Failed');
      case 'unregister':
        await registration('Cleared');
      case 'shutdown':
        serviceRunning = false;
        _account = false;
        joined = false;
        if (_recordingMix) await _mixRecording('Stopped');
        calls.clear();
      case 'requestMicrophonePermission':
        return microphone;
      case 'getCalls':
        return [
          for (final call in calls.values) {...call},
        ];
      case 'dialCall':
        await _takeAudio();
        final id = _add('outgoing', arguments['uri'] as String);
        await setState(id, 'OutgoingProgress');
        return id;
      case 'answerCall':
        await _takeAudio();
        await connect(id!);
      case 'rejectCall' || 'hangUpCall':
        await setState(id!, 'End');
      case 'holdCall':
        if (confirmHold) await setState(id!, 'Paused');
      case 'resumeCall':
        await _takeAudio();
        await setState(id!, 'StreamsRunning');
      case 'startRecording':
        await emit({'kind': 'recording', 'state': 'Started', 'callId': id});
      case 'stopRecording':
        await emit({'kind': 'recording', 'state': 'Stopped', 'callId': id});
      case 'startConferenceRecording':
        await _mixRecording('Started');
      case 'stopConferenceRecording':
        await _mixRecording('Stopped');
      case 'getConferenceStatistics':
        return {
          'conferenceId': 'room',
          'joined': joined,
          'echoCancellationEnabled': true,
          'outputRoute': 'Speaker',
          'legs': [
            for (final member in _members)
              {
                'callId': member,
                'codec': 'opus',
                'packetsSent': 0,
                'quality': 4.5,
                'receivedLevelDb': -18.0,
              },
          ],
        };
      case 'endConference':
        for (final member in _members) {
          await setState(member, 'End');
        }
      case 'leaveConference':
        joined = false;
        await _conferenceChanged();
      case 'rejoinConference':
        for (final entry in [...calls.entries]) {
          if (entry.value['conferenceId'] == null &&
              entry.value['state'] == 'StreamsRunning') {
            await setState(entry.key, 'Paused');
          }
        }
        joined = true;
        await _conferenceChanged();
      case 'getConference':
        return _members.isEmpty ? null : _conference('Created');
      case 'removeConferenceCall':
        calls[id]!.remove('conferenceId');
        await setState(id!, 'Paused');
        await _conferenceChanged();
      case 'createConference':
        joined = true;
        for (final id in arguments['callIds'] as List) {
          calls[id]!['conferenceId'] = 'room';
          await setState(id as String, 'StreamsRunning');
        }
        await _conferenceChanged();
        return 'room';
      case 'getAudioDevices':
        return [
          {
            'id': 'ear',
            'name': 'Earpiece',
            'canRecord': false,
            'canPlay': true,
          },
          {'id': 'spk', 'name': 'Speaker', 'canRecord': false, 'canPlay': true},
          {
            'id': 'mic',
            'name': 'Phone microphone',
            'canRecord': true,
            'canPlay': false,
          },
        ];
    }
    return null;
  }
}
