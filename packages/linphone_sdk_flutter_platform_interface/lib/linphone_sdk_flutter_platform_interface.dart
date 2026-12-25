import 'package:flutter/services.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'src/sip_managed_types.dart';
export 'src/sip_managed_types.dart';

/// SIP signalling transport. TLS does not by itself enable SRTP media.
enum SipTransport { udp, tcp, tls }

/// The origin of a state transition.
enum SipEventKind { registration, call, conference, recording }

/// A state transition from the native engine.
final class SipEvent {
  const SipEvent(
    this.kind,
    this.state, {
    this.callId,
    this.conferenceId,
    this.remoteUri,
    this.remoteDisplayName,
    this.conference,
  });
  final SipEventKind kind;

  /// Native enum name such as Ok, IncomingReceived, StreamsRunning or End.
  /// The exact set can grow without dropping unknown SDK states.
  final String state;
  final SipCallId? callId;
  final SipConferenceId? conferenceId;
  final Uri? remoteUri;
  final String? remoteDisplayName;

  /// Conference snapshot taken with a conference event.
  ///
  /// Null for other events and for adapters without
  /// [SipCapability.conferencePresence].
  final SipConference? conference;

  SipCallPhase? get callPhase =>
      kind == SipEventKind.call ? SipCallPhase.fromNative(state) : null;

  SipRegistrationPhase? get registrationPhase =>
      kind == SipEventKind.registration
      ? SipRegistrationPhase.fromNative(state)
      : null;
  SipConferencePhase? get conferencePhase => kind == SipEventKind.conference
      ? SipConferencePhase.fromNative(state)
      : null;
  SipRecordingPhase? get recordingPhase => kind == SipEventKind.recording
      ? SipRecordingPhase.fromNative(state)
      : null;
}

/// Platform contract for the managed single-account SIP API.
abstract class LinphonePlatform extends PlatformInterface {
  LinphonePlatform() : super(token: _token);
  static final Object _token = Object();

  static LinphonePlatform _instance = MethodChannelLinphone();
  static LinphonePlatform get instance => _instance;
  static set instance(LinphonePlatform value) {
    PlatformInterface.verifyToken(value, _token);
    _instance = value;
  }

  Stream<SipEvent> get events => throw UnimplementedError('events');
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
  }) => throw UnimplementedError('register');
  Future<void> unregister() => throw UnimplementedError('unregister');
  Future<void> dial(String uri) => throw UnimplementedError('dial');
  Future<void> answer() => throw UnimplementedError('answer');
  Future<void> hangUp() => throw UnimplementedError('hangUp');
  Future<void> setMicrophoneMuted(bool muted) =>
      throw UnimplementedError('mute');
  Future<bool> requestMicrophonePermission() =>
      throw UnimplementedError('requestMicrophonePermission');
  Future<void> shutdown() => throw UnimplementedError('shutdown');
  Future<Set<SipCapability>> getManagedCapabilities() async => const {};
  Future<List<SipCall>> getCalls() => throw UnimplementedError('getCalls');
  Future<SipCallId> dialCall(Uri uri, {SipRecordingPath? recordFilePath}) =>
      throw UnimplementedError('dialCall');
  Future<void> answerCall(
    SipCallId callId, {
    SipRecordingPath? recordFilePath,
  }) => throw UnimplementedError('answerCall');
  Future<void> rejectCall(SipCallId callId) =>
      throw UnimplementedError('rejectCall');
  Future<void> hangUpCall(SipCallId callId) =>
      throw UnimplementedError('hangUpCall');
  Future<void> holdCall(SipCallId callId) =>
      throw UnimplementedError('holdCall');
  Future<void> resumeCall(SipCallId callId) =>
      throw UnimplementedError('resumeCall');
  Future<void> sendDtmf(SipCallId callId, SipDtmfTone tone) =>
      throw UnimplementedError('sendDtmf');
  Future<void> transferCall(SipCallId callId, Uri uri) =>
      throw UnimplementedError('transferCall');
  Future<void> transferCallToCall(SipCallId callId, SipCallId targetCallId) =>
      throw UnimplementedError('transferCallToCall');
  Future<void> setDoNotDisturb(bool enabled) =>
      throw UnimplementedError('setDoNotDisturb');
  Future<void> startRecording(SipCallId callId, SipRecordingPath filePath) =>
      throw UnimplementedError('startRecording');
  Future<void> stopRecording(SipCallId callId) =>
      throw UnimplementedError('stopRecording');
  Future<SipConferenceId> createConference(List<SipCallId> callIds) =>
      throw UnimplementedError('createConference');
  Future<void> addConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => throw UnimplementedError('addConferenceCall');
  Future<void> removeConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => throw UnimplementedError('removeConferenceCall');
  Future<void> endConference(SipConferenceId conferenceId) =>
      throw UnimplementedError('endConference');
  Future<void> leaveConference(SipConferenceId conferenceId) =>
      throw UnimplementedError('leaveConference');
  Future<void> rejoinConference(SipConferenceId conferenceId) =>
      throw UnimplementedError('rejoinConference');
  Future<SipConference?> getConference() =>
      throw UnimplementedError('getConference');
  Future<void> startConferenceRecording(
    SipConferenceId conferenceId,
    SipRecordingPath filePath,
  ) => throw UnimplementedError('startConferenceRecording');
  Future<void> stopConferenceRecording(SipConferenceId conferenceId) =>
      throw UnimplementedError('stopConferenceRecording');
  Future<SipConferenceStatistics> getConferenceStatistics(
    SipConferenceId conferenceId,
  ) => throw UnimplementedError('getConferenceStatistics');
  Future<List<SipAudioDevice>> getAudioDevices() =>
      throw UnimplementedError('getAudioDevices');
  Future<void> setAudioDevices({
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
  }) => throw UnimplementedError('setAudioDevices');
}

/// Method/event channel shared by all officially endorsed native adapters.
final class MethodChannelLinphone extends LinphonePlatform {
  MethodChannelLinphone({
    MethodChannel methods = const MethodChannel('linphone_sdk_flutter/methods'),
    EventChannel nativeEvents = const EventChannel(
      'linphone_sdk_flutter/events',
    ),
  }) : _methods = methods,
       _nativeEvents = nativeEvents;

  final MethodChannel _methods;
  final EventChannel _nativeEvents;
  late final Stream<SipEvent> _events = _nativeEvents
      .receiveBroadcastStream()
      .map(_decode);

  static SipEvent _decode(dynamic raw) {
    if (raw is! Map || raw['state'] is! String) {
      throw const FormatException('Invalid Liblinphone state event.');
    }
    final kind = switch (raw['kind']) {
      'call' => SipEventKind.call,
      'registration' => SipEventKind.registration,
      'conference' => SipEventKind.conference,
      'recording' => SipEventKind.recording,
      _ => throw const FormatException('Unknown Liblinphone event kind.'),
    };
    return SipEvent(
      kind,
      raw['state'] as String,
      callId: _optionalId(raw['callId'], 'callId', SipCallId.new),
      conferenceId: _optionalId(
        raw['conferenceId'],
        'conferenceId',
        SipConferenceId.new,
      ),
      remoteUri: _remoteUri(raw['remoteUri']),
      remoteDisplayName: _optionalIdentity(
        raw['remoteDisplayName'],
        'remoteDisplayName',
      ),
      conference: _optionalConference(raw['conference']),
    );
  }

  @override
  Stream<SipEvent> get events => _events;

  @override
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
  }) => _methods.invokeMethod<void>('register', {
    'identity': identity,
    'registrar': registrar,
    'username': username,
    'password': password,
    'transport': transport.name,
  });
  @override
  Future<void> unregister() => _methods.invokeMethod<void>('unregister');
  @override
  Future<void> dial(String uri) =>
      _methods.invokeMethod<void>('dial', {'uri': uri});
  @override
  Future<void> answer() => _methods.invokeMethod<void>('answer');
  @override
  Future<void> hangUp() => _methods.invokeMethod<void>('hangUp');
  @override
  Future<void> setMicrophoneMuted(bool muted) =>
      _methods.invokeMethod<void>('mute', {'muted': muted});
  @override
  Future<bool> requestMicrophonePermission() async =>
      await _methods.invokeMethod<bool>('requestMicrophonePermission') ?? false;
  @override
  Future<void> shutdown() => _methods.invokeMethod<void>('shutdown');

  static String _text(Object? value, String field) {
    if (value is! String || value.isEmpty) {
      throw FormatException('Invalid native SDK field: $field.');
    }
    return value;
  }

  static String? _optionalText(Object? value, String field) =>
      value == null ? null : _text(value, field);

  static String? _optionalIdentity(Object? value, String field) =>
      value == '' ? null : _optionalText(value, field);

  static T? _optionalId<T>(
    Object? value,
    String field,
    T Function(String) wrap,
  ) => value == null ? null : wrap(_text(value, field));

  static Uri? _remoteUri(Object? value) {
    final text = _optionalIdentity(value, 'remoteUri');
    return text == null ? null : Uri.tryParse(text);
  }

  static SipConference? _optionalConference(Object? value) {
    if (value == null) return null;
    final conference = _object(value);
    final joined = conference['joined'];
    final callIds = conference['callIds'];
    if (joined is! bool || callIds is! List<Object?>) {
      throw const FormatException('Invalid native conference snapshot.');
    }
    return SipConference(
      id: SipConferenceId(_text(conference['id'], 'id')),
      state: _text(conference['state'], 'state'),
      joined: joined,
      callIds: List.unmodifiable(
        callIds.map((id) => SipCallId(_text(id, 'callIds'))),
      ),
    );
  }

  static bool _flag(Object? value, String field) {
    if (value is! bool) {
      throw FormatException('Invalid native SDK field: $field.');
    }
    return value;
  }

  static int? _optionalInt(Object? value, String field) {
    if (value == null || value is int) return value as int?;
    throw FormatException('Invalid native SDK field: $field.');
  }

  static double? _optionalDouble(Object? value, String field) {
    if (value == null) return null;
    if (value is! num) {
      throw FormatException('Invalid native SDK field: $field.');
    }
    return value.toDouble();
  }

  static SipCallStatistics _callStatistics(Object? value) {
    final leg = _object(value);
    int? count(String field) => _optionalInt(leg[field], field);
    double? measure(String field) => _optionalDouble(leg[field], field);
    return SipCallStatistics(
      callId: SipCallId(_text(leg['callId'], 'callId')),
      codec: _optionalText(leg['codec'], 'codec'),
      clockRateHz: count('clockRateHz'),
      packetsSent: count('packetsSent'),
      packetsReceived: count('packetsReceived'),
      packetsLost: count('packetsLost'),
      packetsLate: count('packetsLate'),
      lossPercent: measure('lossPercent'),
      latePercent: measure('latePercent'),
      remoteLossPercent: measure('remoteLossPercent'),
      roundTripMs: measure('roundTripMs'),
      jitterBufferMs: measure('jitterBufferMs'),
      receiveKbps: measure('receiveKbps'),
      sendKbps: measure('sendKbps'),
    );
  }

  static Map<Object?, Object?> _object(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const FormatException('Expected a native SDK object.');
    }
    return value;
  }

  Future<List<Object?>> _list(String method) async {
    final value = await _methods.invokeListMethod<Object?>(method);
    if (value == null) throw FormatException('Missing result for $method.');
    return value;
  }

  Future<String> _id(String method, Map<String, Object?> args) async =>
      _text(await _methods.invokeMethod<Object?>(method, args), 'id');

  Future<void> _call(
    String method,
    SipCallId callId, [
    Map<String, Object?> extra = const {},
  ]) => _methods.invokeMethod<void>(method, {'callId': callId.value, ...extra});

  @override
  Future<Set<SipCapability>> getManagedCapabilities() async {
    final List<Object?> names;
    try {
      names = await _list('getManagedCapabilities');
    } on MissingPluginException {
      return const {};
    }
    // A newer native adapter can add capabilities without breaking older Dart.
    return Set.unmodifiable(
      SipCapability.values.where((c) => names.contains(c.name)),
    );
  }

  @override
  Future<List<SipCall>> getCalls() async => List.unmodifiable(
    (await _list('getCalls')).map((value) {
      final call = _object(value);
      final direction = switch (call['direction']) {
        'incoming' => SipCallDirection.incoming,
        'outgoing' => SipCallDirection.outgoing,
        _ => SipCallDirection.unknown,
      };
      return SipCall(
        id: SipCallId(_text(call['id'], 'id')),
        state: _text(call['state'], 'state'),
        direction: direction,
        remoteUri: _remoteUri(call['remoteUri']),
        remoteDisplayName: _optionalIdentity(
          call['remoteDisplayName'],
          'remoteDisplayName',
        ),
        conferenceId: _optionalId(
          call['conferenceId'],
          'conferenceId',
          SipConferenceId.new,
        ),
      );
    }),
  );

  @override
  Future<SipCallId> dialCall(
    Uri uri, {
    SipRecordingPath? recordFilePath,
  }) async => SipCallId(
    await _id('dialCall', {
      'uri': uri.toString(),
      if (recordFilePath != null) 'recordFilePath': recordFilePath.value,
    }),
  );
  @override
  Future<void> answerCall(
    SipCallId callId, {
    SipRecordingPath? recordFilePath,
  }) => _call('answerCall', callId, {
    if (recordFilePath != null) 'recordFilePath': recordFilePath.value,
  });
  @override
  Future<void> rejectCall(SipCallId callId) => _call('rejectCall', callId);
  @override
  Future<void> hangUpCall(SipCallId callId) => _call('hangUpCall', callId);
  @override
  Future<void> holdCall(SipCallId callId) => _call('holdCall', callId);
  @override
  Future<void> resumeCall(SipCallId callId) => _call('resumeCall', callId);
  @override
  Future<void> sendDtmf(SipCallId callId, SipDtmfTone tone) =>
      _call('sendDtmf', callId, {'tone': tone.value});
  @override
  Future<void> transferCall(SipCallId callId, Uri uri) =>
      _call('transferCall', callId, {'uri': uri.toString()});
  @override
  Future<void> transferCallToCall(SipCallId callId, SipCallId targetCallId) =>
      _call('transferCallToCall', callId, {'targetCallId': targetCallId.value});
  @override
  Future<void> setDoNotDisturb(bool enabled) =>
      _methods.invokeMethod<void>('setDoNotDisturb', {'enabled': enabled});
  @override
  Future<void> startRecording(SipCallId callId, SipRecordingPath filePath) =>
      _call('startRecording', callId, {'filePath': filePath.value});
  @override
  Future<void> stopRecording(SipCallId callId) =>
      _call('stopRecording', callId);
  @override
  Future<SipConferenceId> createConference(List<SipCallId> callIds) async =>
      SipConferenceId(
        await _id('createConference', {
          'callIds': callIds.map((id) => id.value).toList(growable: false),
        }),
      );
  @override
  Future<void> addConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => _call('addConferenceCall', callId, {'conferenceId': conferenceId.value});
  @override
  Future<void> removeConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => _call('removeConferenceCall', callId, {
    'conferenceId': conferenceId.value,
  });
  @override
  Future<void> endConference(SipConferenceId conferenceId) =>
      _methods.invokeMethod<void>('endConference', {
        'conferenceId': conferenceId.value,
      });
  @override
  Future<void> leaveConference(SipConferenceId conferenceId) =>
      _methods.invokeMethod<void>('leaveConference', {
        'conferenceId': conferenceId.value,
      });
  @override
  Future<void> rejoinConference(SipConferenceId conferenceId) =>
      _methods.invokeMethod<void>('rejoinConference', {
        'conferenceId': conferenceId.value,
      });
  @override
  Future<SipConference?> getConference() async => _optionalConference(
    await _methods.invokeMethod<Object?>('getConference'),
  );
  @override
  Future<void> startConferenceRecording(
    SipConferenceId conferenceId,
    SipRecordingPath filePath,
  ) => _methods.invokeMethod<void>('startConferenceRecording', {
    'conferenceId': conferenceId.value,
    'filePath': filePath.value,
  });
  @override
  Future<void> stopConferenceRecording(SipConferenceId conferenceId) =>
      _methods.invokeMethod<void>('stopConferenceRecording', {
        'conferenceId': conferenceId.value,
      });
  @override
  Future<SipConferenceStatistics> getConferenceStatistics(
    SipConferenceId conferenceId,
  ) async {
    final statistics = _object(
      await _methods.invokeMethod<Object?>('getConferenceStatistics', {
        'conferenceId': conferenceId.value,
      }),
    );
    final legs = statistics['legs'];
    if (legs is! List<Object?>) {
      throw const FormatException('Invalid native SDK field: legs.');
    }
    return SipConferenceStatistics(
      conferenceId: SipConferenceId(
        _text(statistics['conferenceId'], 'conferenceId'),
      ),
      joined: _flag(statistics['joined'], 'joined'),
      echoCancellationEnabled: _flag(
        statistics['echoCancellationEnabled'],
        'echoCancellationEnabled',
      ),
      echoCancellerFilter: _optionalText(
        statistics['echoCancellerFilter'],
        'echoCancellerFilter',
      ),
      inputRoute: _optionalText(statistics['inputRoute'], 'inputRoute'),
      outputRoute: _optionalText(statistics['outputRoute'], 'outputRoute'),
      legs: List.unmodifiable(legs.map(_callStatistics)),
    );
  }

  @override
  Future<List<SipAudioDevice>> getAudioDevices() async => List.unmodifiable(
    (await _list('getAudioDevices')).map((value) {
      final device = _object(value);
      if (device['canRecord'] is! bool || device['canPlay'] is! bool) {
        throw const FormatException(
          'Invalid native audio device capabilities.',
        );
      }
      return SipAudioDevice(
        id: SipAudioDeviceId(_text(device['id'], 'id')),
        name: _text(device['name'], 'name'),
        canRecord: device['canRecord']! as bool,
        canPlay: device['canPlay']! as bool,
      );
    }),
  );

  @override
  Future<void> setAudioDevices({
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
  }) => _methods.invokeMethod<void>('setAudioDevices', {
    if (inputId != null) 'inputId': inputId.value,
    if (outputId != null) 'outputId': outputId.value,
  });
}
