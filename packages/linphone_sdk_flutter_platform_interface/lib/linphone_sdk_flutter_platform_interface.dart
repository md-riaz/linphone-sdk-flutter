import 'dart:async';

import 'package:flutter/services.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'src/sip_managed_types.dart';
export 'src/sip_managed_types.dart';

/// SIP signalling transport. TLS does not by itself enable SRTP media.
enum SipTransport { udp, tcp, tls }

/// The origin of a state transition.
enum SipEventKind {
  registration,
  call,
  conference,
  recording,

  /// The list of audio devices changed. Read it with `getAudioDevices`.
  audioDevices,

  /// An audio device could not be opened or started. Needs
  /// [SipCapability.audioFaults].
  audioFault,
}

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
    this.details,
    this.result,
    this.accountId,
    this.audioFault,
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

  /// Details of the call, for call events only.
  ///
  /// A call event is also sent when only these change. Needs
  /// [SipCapability.callDetails].
  final SipCallDetails? details;

  /// Last SIP result, for registration events only.
  final SipResult? result;

  /// Account of a registration event, and of a call event when it is known.
  ///
  /// Null for other events and for adapters without
  /// [SipCapability.multipleAccounts].
  final SipAccountId? accountId;

  /// The failed device, for [SipEventKind.audioFault] events only. Needs
  /// [SipCapability.audioFaults].
  final SipAudioFault? audioFault;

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

/// Platform contract for the managed SIP API.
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
    String? displayName,
    Duration? registrationExpiry,
  }) => throw UnimplementedError('register');
  Future<void> unregister() => throw UnimplementedError('unregister');
  Future<SipAccountId> addAccount({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
  }) => throw UnimplementedError('addAccount');
  Future<void> removeAccount(SipAccountId accountId) =>
      throw UnimplementedError('removeAccount');
  Future<List<SipAccount>> getAccounts() =>
      throw UnimplementedError('getAccounts');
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

  /// [dialCall] from one account.
  ///
  /// A separate method, so that implementations of [dialCall] keep compiling.
  Future<SipCallId> dialAccountCall(
    SipAccountId accountId,
    Uri uri, {
    SipRecordingPath? recordFilePath,
  }) => throw UnimplementedError('dialAccountCall');
  Future<void> answerCall(
    SipCallId callId, {
    SipRecordingPath? recordFilePath,
  }) => throw UnimplementedError('answerCall');
  Future<void> rejectCall(
    SipCallId callId, {
    SipRejectReason reason = SipRejectReason.declined,
  }) => throw UnimplementedError('rejectCall');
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
  Future<SipCallStatistics> getCallStatistics(SipCallId callId) =>
      throw UnimplementedError('getCallStatistics');
  Future<List<SipAudioCodec>> getAudioCodecs() =>
      throw UnimplementedError('getAudioCodecs');
  Future<void> setAudioCodecs(List<SipAudioCodecId> codecIds) =>
      throw UnimplementedError('setAudioCodecs');
  Future<void> setNatPolicy({String? stunServer, required bool iceEnabled}) =>
      throw UnimplementedError('setNatPolicy');
  Future<void> setMicrophoneGain(double decibels) =>
      throw UnimplementedError('setMicrophoneGain');
  Future<void> setRingtone(String? filePath) =>
      throw UnimplementedError('setRingtone');
  Future<void> setRingerDevice(SipAudioDeviceId deviceId) =>
      throw UnimplementedError('setRingerDevice');
  Future<void> setConferenceMicrophoneMuted(
    SipConferenceId conferenceId,
    bool muted,
  ) => throw UnimplementedError('setConferenceMicrophoneMuted');
  Future<SipConferenceAudioSummary?> getConferenceAudioSummary() =>
      throw UnimplementedError('getConferenceAudioSummary');
  Future<void> startPlayback(
    String filePath, {
    Duration? start,
    Duration? end,
  }) => throw UnimplementedError('startPlayback');
  Future<void> stopPlayback() => throw UnimplementedError('stopPlayback');
  Future<bool> isPlaybackActive() =>
      throw UnimplementedError('isPlaybackActive');
  Future<void> setUserAgent(String name, String version) =>
      throw UnimplementedError('setUserAgent');
  Future<void> refreshRegistration() =>
      throw UnimplementedError('refreshRegistration');

  /// [refreshRegistration] for one account.
  Future<void> refreshAccountRegistration(SipAccountId accountId) =>
      throw UnimplementedError('refreshAccountRegistration');
  Future<void> startForegroundService() =>
      throw UnimplementedError('startForegroundService');
  Future<void> stopForegroundService() =>
      throw UnimplementedError('stopForegroundService');
  Future<bool> isForegroundServiceRunning() =>
      throw UnimplementedError('isForegroundServiceRunning');
  Future<bool> requestNotificationPermission() =>
      throw UnimplementedError('requestNotificationPermission');
  Future<bool> canUseFullScreenIntent() =>
      throw UnimplementedError('canUseFullScreenIntent');
  Future<void> openFullScreenIntentSettings() =>
      throw UnimplementedError('openFullScreenIntentSettings');
  Future<void> setRecordingDirectory(String? directoryPath) =>
      throw UnimplementedError('setRecordingDirectory');
  Future<List<SipEndedCall>> takeEndedCalls() =>
      throw UnimplementedError('takeEndedCalls');
  Future<void> setIncomingCallTimeout(Duration timeout) =>
      throw UnimplementedError('setIncomingCallTimeout');
  Future<void> setCallMicrophoneMuted(SipCallId callId, bool muted) =>
      throw UnimplementedError('setCallMicrophoneMuted');

  // The methods below are new ones, also where they extend an older operation,
  // so that implementations of the older method keep compiling.

  /// SDK log entries. Needs [SipCapability.logs].
  Stream<SipLogEntry> get logs => throw UnimplementedError('logs');

  /// Chooses the log level; null turns logs off. Needs [SipCapability.logs].
  Future<void> setLogLevel(SipLogLevel? level) =>
      throw UnimplementedError('setLogLevel');

  /// Media encryption of new calls. Needs [SipCapability.mediaEncryption].
  Future<void> setMediaEncryption(
    SipMediaEncryption encryption, {
    bool mandatory = false,
  }) => throw UnimplementedError('setMediaEncryption');

  /// `setNatPolicy` with ICE and a TURN server. Needs [SipCapability.turn].
  Future<void> setTurnNatPolicy(SipTurnServer turnServer) =>
      throw UnimplementedError('setTurnNatPolicy');

  /// [register] with an outbound proxy or REGISTER headers. Needs
  /// [SipCapability.accountRouting].
  Future<void> registerWithRouting({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) => throw UnimplementedError('registerWithRouting');

  /// [addAccount] with an outbound proxy or REGISTER headers. Needs
  /// [SipCapability.accountRouting].
  Future<SipAccountId> addAccountWithRouting({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) => throw UnimplementedError('addAccountWithRouting');

  /// [dialCall] or [dialAccountCall] with extra headers. Needs
  /// [SipCapability.callHeaders].
  Future<SipCallId> dialCallWithHeaders(
    Uri uri, {
    required Map<String, String> headers,
    SipRecordingPath? recordFilePath,
    SipAccountId? accountId,
  }) => throw UnimplementedError('dialCallWithHeaders');

  /// A header from the remote party. Needs [SipCapability.callHeaders].
  Future<String?> getCallHeader(SipCallId callId, String name) =>
      throw UnimplementedError('getCallHeader');

  /// Audio processing of new calls. Needs [SipCapability.audioProcessing].
  Future<void> setAudioProcessing({
    bool? echoCancellation,
    bool? noiseSuppression,
    bool? automaticGain,
  }) => throw UnimplementedError('setAudioProcessing');

  /// Playback gain. Needs [SipCapability.audioProcessing].
  Future<void> setSpeakerGain(double decibels) =>
      throw UnimplementedError('setSpeakerGain');

  /// Local playback of one call. Needs [SipCapability.callSpeaker].
  Future<void> setCallSpeakerMuted(SipCallId callId, bool muted) =>
      throw UnimplementedError('setCallSpeakerMuted');

  /// How DTMF is sent. Needs [SipCapability.dtmfMode].
  Future<void> setDtmfMode(SipDtmfMode mode) =>
      throw UnimplementedError('setDtmfMode');

  /// TLS verification. Needs [SipCapability.tlsPolicy].
  Future<void> setTlsPolicy({
    String? rootCertificatesPath,
    bool verifyServer = true,
  }) => throw UnimplementedError('setTlsPolicy');

  /// `setAudioDevices` for one call. Needs [SipCapability.callAudioDevices].
  Future<void> setCallAudioDevices(
    SipCallId callId, {
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
  }) => throw UnimplementedError('setCallAudioDevices');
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
  // State events and log entries share one subscription to the channel.
  StreamSubscription<Object?>? _channel;
  late final StreamController<Object?> _states = StreamController.broadcast(
    sync: true,
    onListen: () {
      // Native code replays the current state only when it is listened to, so
      // listen again if [logs] got there first.
      unawaited(_channel?.cancel());
      _channel = null;
      _open();
    },
    onCancel: _close,
  );
  late final StreamController<Object?> _entries = StreamController.broadcast(
    sync: true,
    onListen: _open,
    onCancel: _close,
  );
  late final Stream<SipEvent> _events = _states.stream.map(_decode);
  late final Stream<SipLogEntry> _logs = _entries.stream.map(_decodeLog);

  void _open() {
    _channel ??= _nativeEvents.receiveBroadcastStream().listen(
      (raw) => (_isLog(raw) ? _entries : _states).add(raw),
      onError: (Object error, StackTrace stack) {
        _states.addError(error, stack);
        _entries.addError(error, stack);
      },
    );
  }

  void _close() {
    if (_states.hasListener || _entries.hasListener) return;
    unawaited(_channel?.cancel());
    _channel = null;
  }

  static bool _isLog(Object? raw) => raw is Map && raw['type'] == 'log';

  static SipLogEntry _decodeLog(Object? raw) {
    final entry = _object(raw);
    final message = entry['message'];
    if (message is! String) {
      throw const FormatException('Invalid native SDK field: message.');
    }
    return SipLogEntry(
      level: _enum(SipLogLevel.values, entry['level'], 'level'),
      domain: _optionalIdentity(entry['domain'], 'domain'),
      message: message,
      time: DateTime.fromMillisecondsSinceEpoch(
        _int(entry['timeMs'], 'timeMs'),
        isUtc: true,
      ),
    );
  }

  static T _enum<T extends Enum>(List<T> values, Object? value, String field) {
    for (final candidate in values) {
      if (candidate.name == value) return candidate;
    }
    throw FormatException('Invalid native SDK field: $field.');
  }

  static SipAudioFault _audioFault(Object? value) {
    final fault = _object(value);
    return SipAudioFault(
      direction: _enum(
        SipAudioDirection.values,
        fault['direction'],
        'direction',
      ),
      code: _optionalText(fault['code'], 'code'),
    );
  }

  static SipEvent _decode(dynamic raw) {
    if (raw is! Map || raw['state'] is! String) {
      throw const FormatException('Invalid Liblinphone state event.');
    }
    final kind = switch (raw['kind']) {
      'call' => SipEventKind.call,
      'registration' => SipEventKind.registration,
      'conference' => SipEventKind.conference,
      'recording' => SipEventKind.recording,
      'audioDevices' => SipEventKind.audioDevices,
      'audioFault' => SipEventKind.audioFault,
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
      details: _optionalDetails(raw['details']),
      result: _optionalResult(raw['result']),
      accountId: _optionalId(raw['accountId'], 'accountId', SipAccountId.new),
      audioFault: kind == SipEventKind.audioFault
          ? _audioFault(raw['audioFault'])
          : null,
    );
  }

  @override
  Stream<SipEvent> get events => _events;
  @override
  Stream<SipLogEntry> get logs => _logs;

  @override
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
  }) => _methods.invokeMethod<void>('register', {
    'identity': identity,
    'registrar': registrar,
    'username': username,
    'password': password,
    'transport': transport.name,
    ..._accountOptions(displayName, registrationExpiry),
  });
  @override
  Future<void> unregister() => _methods.invokeMethod<void>('unregister');
  @override
  Future<SipAccountId> addAccount({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
  }) async => SipAccountId(
    await _id('addAccount', {
      'identity': identity,
      'registrar': registrar,
      'username': username,
      'password': password,
      'transport': transport.name,
      ..._accountOptions(displayName, registrationExpiry),
    }),
  );
  @override
  Future<void> removeAccount(SipAccountId accountId) => _methods
      .invokeMethod<void>('removeAccount', {'accountId': accountId.value});
  @override
  Future<List<SipAccount>> getAccounts() async => List.unmodifiable(
    (await _list('getAccounts')).map((value) {
      final account = _object(value);
      return SipAccount(
        id: SipAccountId(_text(account['id'], 'id')),
        identity: _identity(account['identity']),
        state: _text(account['state'], 'state'),
        result: _optionalResult(account['result']),
      );
    }),
  );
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

  static Map<String, Object?> _accountOptions(
    String? displayName,
    Duration? registrationExpiry,
  ) => {
    if (displayName != null) 'displayName': displayName,
    if (registrationExpiry != null)
      'expirySeconds': registrationExpiry.inSeconds,
  };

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

  static Uri _identity(Object? value) {
    final uri = Uri.tryParse(_text(value, 'identity'));
    if (uri == null || !const {'sip', 'sips'}.contains(uri.scheme)) {
      throw const FormatException('Invalid native SDK field: identity.');
    }
    return uri;
  }

  static SipConference? _optionalConference(Object? value) {
    if (value == null) return null;
    final conference = _object(value);
    final joined = conference['joined'];
    final callIds = conference['callIds'];
    final speaking = conference['speakingCallIds'];
    if (speaking != null && speaking is! List<Object?>) {
      throw const FormatException('Invalid native SDK field: speakingCallIds.');
    }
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
      microphoneMuted: _optionalFlag(
        conference['microphoneMuted'],
        'microphoneMuted',
      ),
      speakingCallIds: speaking == null
          ? null
          : List.unmodifiable(
              (speaking as List<Object?>).map(
                (id) => SipCallId(_text(id, 'speakingCallIds')),
              ),
            ),
      localSpeaking: _optionalFlag(
        conference['localSpeaking'],
        'localSpeaking',
      ),
    );
  }

  static SipResult? _optionalResult(Object? value) {
    if (value == null) return null;
    final result = _object(value);
    final retryAfter = _optionalInt(
      result['retryAfterSeconds'],
      'retryAfterSeconds',
    );
    return SipResult(
      sipCode: _optionalInt(result['sipCode'], 'sipCode'),
      reason: _optionalText(result['reason'], 'reason'),
      retryAfter: retryAfter == null ? null : Duration(seconds: retryAfter),
      message: _optionalText(result['message'], 'message'),
    );
  }

  static SipCallDetails? _optionalDetails(Object? value) {
    if (value == null) return null;
    final details = _object(value);
    final outcome = _optionalText(details['outcome'], 'outcome');
    return SipCallDetails(
      remoteHeld: _optionalFlag(details['remoteHeld'], 'remoteHeld'),
      transferState: _optionalText(details['transferState'], 'transferState'),
      outcome: outcome == null ? null : SipCallOutcome.fromNative(outcome),
      result: _optionalResult(details['result']),
      inputDeviceId: _optionalId(
        details['inputDeviceId'],
        'inputDeviceId',
        SipAudioDeviceId.new,
      ),
      outputDeviceId: _optionalId(
        details['outputDeviceId'],
        'outputDeviceId',
        SipAudioDeviceId.new,
      ),
    );
  }

  static SipCallDirection _direction(Object? value) => switch (value) {
    'incoming' => SipCallDirection.incoming,
    'outgoing' => SipCallDirection.outgoing,
    _ => SipCallDirection.unknown,
  };

  static DateTime? _optionalTime(Object? value, String field) {
    final millis = _optionalInt(value, field);
    return millis == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  }

  static Duration? _optionalMillis(Object? value, String field) {
    final millis = _optionalInt(value, field);
    return millis == null ? null : Duration(milliseconds: millis);
  }

  static SipRecordingPath? _optionalPath(Object? value, String field) {
    if (value == null) return null;
    try {
      return SipRecordingPath(_text(value, field));
    } on ArgumentError {
      throw FormatException('Invalid native SDK field: $field.');
    }
  }

  static bool? _optionalFlag(Object? value, String field) =>
      value == null ? null : _flag(value, field);

  static int _int(Object? value, String field) =>
      _optionalInt(value, field) ??
      (throw FormatException('Missing native SDK field: $field.'));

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
    final encryption = leg['mediaEncryption'];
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
      receivedLevelDb: measure('receivedLevelDb'),
      sentLevelDb: measure('sentLevelDb'),
      quality: measure('quality'),
      mediaEncryption: encryption == null
          ? null
          : _enum(SipMediaEncryption.values, encryption, 'mediaEncryption'),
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
      return SipCall(
        id: SipCallId(_text(call['id'], 'id')),
        state: _text(call['state'], 'state'),
        direction: _direction(call['direction']),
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
        details: _optionalDetails(call['details']),
        accountId: _optionalId(
          call['accountId'],
          'accountId',
          SipAccountId.new,
        ),
        recordFilePath: _optionalPath(call['recordFilePath'], 'recordFilePath'),
        startedAt: _optionalTime(call['startedAtMs'], 'startedAtMs'),
        duration: _optionalMillis(call['durationMs'], 'durationMs'),
        microphoneMuted: _optionalFlag(
          call['microphoneMuted'],
          'microphoneMuted',
        ),
        speakerMuted: _optionalFlag(call['speakerMuted'], 'speakerMuted'),
      );
    }),
  );

  @override
  Future<SipCallId> dialCall(Uri uri, {SipRecordingPath? recordFilePath}) =>
      _dialCall(uri, recordFilePath, null, null);
  @override
  Future<SipCallId> dialAccountCall(
    SipAccountId accountId,
    Uri uri, {
    SipRecordingPath? recordFilePath,
  }) => _dialCall(uri, recordFilePath, accountId, null);
  Future<SipCallId> _dialCall(
    Uri uri,
    SipRecordingPath? recordFilePath,
    SipAccountId? accountId,
    Map<String, String>? headers,
  ) async => SipCallId(
    await _id('dialCall', {
      'uri': uri.toString(),
      if (recordFilePath != null) 'recordFilePath': recordFilePath.value,
      if (accountId != null) 'accountId': accountId.value,
      if (headers != null) 'headers': headers,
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
  Future<void> rejectCall(
    SipCallId callId, {
    SipRejectReason reason = SipRejectReason.declined,
  }) => _call('rejectCall', callId, {
    if (reason != SipRejectReason.declined) 'reason': reason.name,
  });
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
        type: _optionalText(device['type'], 'type'),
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

  @override
  Future<SipCallStatistics> getCallStatistics(SipCallId callId) async =>
      _callStatistics(
        await _methods.invokeMethod<Object?>('getCallStatistics', {
          'callId': callId.value,
        }),
      );

  @override
  Future<List<SipAudioCodec>> getAudioCodecs() async => List.unmodifiable(
    (await _list('getAudioCodecs')).map((value) {
      final codec = _object(value);
      return SipAudioCodec(
        id: SipAudioCodecId(_text(codec['id'], 'id')),
        name: _text(codec['name'], 'name'),
        clockRateHz: _int(codec['clockRateHz'], 'clockRateHz'),
        channels: _int(codec['channels'], 'channels'),
        enabled: _flag(codec['enabled'], 'enabled'),
      );
    }),
  );
  @override
  Future<void> setAudioCodecs(List<SipAudioCodecId> codecIds) =>
      _methods.invokeMethod<void>('setAudioCodecs', {
        'codecIds': codecIds.map((id) => id.value).toList(growable: false),
      });
  @override
  Future<void> setNatPolicy({String? stunServer, required bool iceEnabled}) =>
      _methods.invokeMethod<void>('setNatPolicy', {
        if (stunServer != null) 'stunServer': stunServer,
        'iceEnabled': iceEnabled,
      });
  @override
  Future<void> setMicrophoneGain(double decibels) =>
      _methods.invokeMethod<void>('setMicrophoneGain', {'decibels': decibels});
  @override
  Future<void> setRingtone(String? filePath) => _methods.invokeMethod<void>(
    'setRingtone',
    {if (filePath != null) 'filePath': filePath},
  );
  @override
  Future<void> setRingerDevice(SipAudioDeviceId deviceId) => _methods
      .invokeMethod<void>('setRingerDevice', {'deviceId': deviceId.value});
  @override
  Future<void> setConferenceMicrophoneMuted(
    SipConferenceId conferenceId,
    bool muted,
  ) => _methods.invokeMethod<void>('setConferenceMicrophoneMuted', {
    'conferenceId': conferenceId.value,
    'muted': muted,
  });

  @override
  Future<SipConferenceAudioSummary?> getConferenceAudioSummary() async {
    final value = await _methods.invokeMethod<Object?>(
      'getConferenceAudioSummary',
    );
    if (value == null) return null;
    final summary = _object(value);
    int? count(String field) => _optionalInt(summary[field], field);
    double? measure(String field) => _optionalDouble(summary[field], field);
    return SipConferenceAudioSummary(
      conferenceId: SipConferenceId(
        _text(summary['conferenceId'], 'conferenceId'),
      ),
      duration: Duration(
        milliseconds: _int(summary['durationMs'], 'durationMs'),
      ),
      legCount: _int(summary['legCount'], 'legCount'),
      worstLossPercent: measure('worstLossPercent'),
      worstLatePercent: measure('worstLatePercent'),
      worstRemoteLossPercent: measure('worstRemoteLossPercent'),
      worstRoundTripMs: measure('worstRoundTripMs'),
      worstJitterBufferMs: measure('worstJitterBufferMs'),
      mixerCuts: count('mixerCuts'),
      mixerCutMs: count('mixerCutMs'),
      jitterBufferResets: count('jitterBufferResets'),
      worstTickerDelayMs: count('worstTickerDelayMs'),
    );
  }

  @override
  Future<void> startPlayback(
    String filePath, {
    Duration? start,
    Duration? end,
  }) => _methods.invokeMethod<void>('startPlayback', {
    'filePath': filePath,
    if (start != null) 'startMs': start.inMilliseconds,
    if (end != null) 'endMs': end.inMilliseconds,
  });
  @override
  Future<void> stopPlayback() => _methods.invokeMethod<void>('stopPlayback');
  @override
  Future<bool> isPlaybackActive() async => _flag(
    await _methods.invokeMethod<Object?>('isPlaybackActive'),
    'isPlaybackActive',
  );
  @override
  Future<void> setUserAgent(String name, String version) => _methods
      .invokeMethod<void>('setUserAgent', {'name': name, 'version': version});
  @override
  Future<void> refreshRegistration() =>
      _methods.invokeMethod<void>('refreshRegistration');
  @override
  Future<void> refreshAccountRegistration(SipAccountId accountId) =>
      _methods.invokeMethod<void>('refreshRegistration', {
        'accountId': accountId.value,
      });
  @override
  Future<void> startForegroundService() =>
      _methods.invokeMethod<void>('startForegroundService');
  @override
  Future<void> stopForegroundService() =>
      _methods.invokeMethod<void>('stopForegroundService');
  @override
  Future<bool> isForegroundServiceRunning() async => _flag(
    await _methods.invokeMethod<Object?>('isForegroundServiceRunning'),
    'isForegroundServiceRunning',
  );
  @override
  Future<bool> requestNotificationPermission() async => _flag(
    await _methods.invokeMethod<Object?>('requestNotificationPermission'),
    'requestNotificationPermission',
  );
  @override
  Future<bool> canUseFullScreenIntent() async => _flag(
    await _methods.invokeMethod<Object?>('canUseFullScreenIntent'),
    'canUseFullScreenIntent',
  );
  @override
  Future<void> openFullScreenIntentSettings() =>
      _methods.invokeMethod<void>('openFullScreenIntentSettings');
  @override
  Future<void> setRecordingDirectory(String? directoryPath) =>
      _methods.invokeMethod<void>('setRecordingDirectory', {
        if (directoryPath != null) 'directoryPath': directoryPath,
      });
  @override
  Future<List<SipEndedCall>> takeEndedCalls() async => List.unmodifiable(
    (await _list('takeEndedCalls')).map((value) {
      final call = _object(value);
      final outcome = _optionalText(call['outcome'], 'outcome');
      return SipEndedCall(
        id: SipCallId(_text(call['id'], 'id')),
        direction: _direction(call['direction']),
        remoteUri: _remoteUri(call['remoteUri']),
        remoteDisplayName: _optionalIdentity(
          call['remoteDisplayName'],
          'remoteDisplayName',
        ),
        accountId: _optionalId(
          call['accountId'],
          'accountId',
          SipAccountId.new,
        ),
        startedAt: DateTime.fromMillisecondsSinceEpoch(
          _int(call['startedAtMs'], 'startedAtMs'),
          isUtc: true,
        ),
        duration: Duration(
          milliseconds: _int(call['durationMs'], 'durationMs'),
        ),
        outcome: outcome == null ? null : SipCallOutcome.fromNative(outcome),
        result: _optionalResult(call['result']),
        recordFilePath: _optionalPath(call['recordFilePath'], 'recordFilePath'),
      );
    }),
  );
  @override
  Future<void> setIncomingCallTimeout(Duration timeout) =>
      _methods.invokeMethod<void>('setIncomingCallTimeout', {
        'seconds': timeout.inSeconds,
      });
  @override
  Future<void> setCallMicrophoneMuted(SipCallId callId, bool muted) =>
      _call('setCallMicrophoneMuted', callId, {'muted': muted});

  static Map<String, Object?> _routing(
    String? outboundProxy,
    Map<String, String>? headers,
  ) => {
    if (outboundProxy != null) 'outboundProxy': outboundProxy,
    if (headers != null) 'headers': headers,
  };

  @override
  Future<void> setLogLevel(SipLogLevel? level) => _methods.invokeMethod<void>(
    'setLogLevel',
    {if (level != null) 'level': level.name},
  );
  @override
  Future<void> setMediaEncryption(
    SipMediaEncryption encryption, {
    bool mandatory = false,
  }) => _methods.invokeMethod<void>('setMediaEncryption', {
    'encryption': encryption.name,
    'mandatory': mandatory,
  });
  @override
  Future<void> setTurnNatPolicy(SipTurnServer turnServer) =>
      _methods.invokeMethod<void>('setNatPolicy', {
        'iceEnabled': true,
        'turnHost': turnServer.host,
        'turnPort': turnServer.port,
        'turnUsername': turnServer.username,
        'turnPassword': turnServer.password,
        'turnTransport': turnServer.transport.name,
      });
  @override
  Future<void> registerWithRouting({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) => _methods.invokeMethod<void>('register', {
    'identity': identity,
    'registrar': registrar,
    'username': username,
    'password': password,
    'transport': transport.name,
    ..._accountOptions(displayName, registrationExpiry),
    ..._routing(outboundProxy, headers),
  });
  @override
  Future<SipAccountId> addAccountWithRouting({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    required SipTransport transport,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) async => SipAccountId(
    await _id('addAccount', {
      'identity': identity,
      'registrar': registrar,
      'username': username,
      'password': password,
      'transport': transport.name,
      ..._accountOptions(displayName, registrationExpiry),
      ..._routing(outboundProxy, headers),
    }),
  );
  @override
  Future<SipCallId> dialCallWithHeaders(
    Uri uri, {
    required Map<String, String> headers,
    SipRecordingPath? recordFilePath,
    SipAccountId? accountId,
  }) => _dialCall(uri, recordFilePath, accountId, headers);
  @override
  Future<String?> getCallHeader(SipCallId callId, String name) async {
    final value = await _methods.invokeMethod<Object?>('getCallHeader', {
      'callId': callId.value,
      'name': name,
    });
    if (value != null && value is! String) {
      throw const FormatException('Invalid native SDK field: header.');
    }
    return value as String?;
  }

  @override
  Future<void> setAudioProcessing({
    bool? echoCancellation,
    bool? noiseSuppression,
    bool? automaticGain,
  }) => _methods.invokeMethod<void>('setAudioProcessing', {
    if (echoCancellation != null) 'echoCancellation': echoCancellation,
    if (noiseSuppression != null) 'noiseSuppression': noiseSuppression,
    if (automaticGain != null) 'automaticGain': automaticGain,
  });
  @override
  Future<void> setSpeakerGain(double decibels) =>
      _methods.invokeMethod<void>('setSpeakerGain', {'decibels': decibels});
  @override
  Future<void> setCallSpeakerMuted(SipCallId callId, bool muted) =>
      _call('setCallSpeakerMuted', callId, {'muted': muted});
  @override
  Future<void> setDtmfMode(SipDtmfMode mode) =>
      _methods.invokeMethod<void>('setDtmfMode', {'mode': mode.name});
  @override
  Future<void> setTlsPolicy({
    String? rootCertificatesPath,
    bool verifyServer = true,
  }) => _methods.invokeMethod<void>('setTlsPolicy', {
    if (rootCertificatesPath != null)
      'rootCertificatesPath': rootCertificatesPath,
    'verifyServer': verifyServer,
  });
  @override
  Future<void> setCallAudioDevices(
    SipCallId callId, {
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
  }) => _call('setAudioDevices', callId, {
    if (inputId != null) 'inputId': inputId.value,
    if (outputId != null) 'outputId': outputId.value,
  });
}
