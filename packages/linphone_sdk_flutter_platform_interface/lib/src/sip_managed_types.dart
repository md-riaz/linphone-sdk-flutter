/// Operation groups implemented by a platform's managed adapter.
///
/// A capability means the method group is present, not that a device grants
/// permissions or that a SIP provider will accept an operation.
enum SipCapability {
  multiCall,
  recording,
  doNotDisturb,
  conference,
  audioDevices,
  transfer,

  /// Leaving and rejoining the local mixer, and conference snapshots.
  conferencePresence,

  /// Recording the local conference mix to one WAV file.
  conferenceRecording,

  /// Audio statistics of the local conference, read on request.
  conferenceStatistics,
}

/// Call ownership relative to the local SIP account.
enum SipCallDirection { incoming, outgoing, unknown }

/// Stable UI-level projection of known SDK call states.
enum SipCallPhase {
  incoming,
  outgoing,
  connected,
  mediaRunning,
  holding,
  held,
  resuming,
  ended,
  failed,
  unknown;

  static SipCallPhase fromNative(String state) => switch (state) {
    'IncomingReceived' ||
    'IncomingEarlyMedia' ||
    'PushIncomingReceived' => incoming,
    'OutgoingInit' ||
    'OutgoingProgress' ||
    'OutgoingRinging' ||
    'OutgoingEarlyMedia' => outgoing,
    'Connected' => connected,
    'StreamsRunning' => mediaRunning,
    'Pausing' => holding,
    'Paused' || 'PausedByRemote' => held,
    'Resuming' => resuming,
    'End' || 'Released' => ended,
    'Error' => failed,
    _ => unknown,
  };
}

/// One live or transitional call in the managed SDK.
final class SipCall {
  const SipCall({
    required this.id,
    required this.state,
    required this.direction,
    this.remoteUri,
    this.remoteDisplayName,
    this.conferenceId,
  });

  /// Session-local opaque ID; never persist it or use a remote number as an ID.
  final SipCallId id;
  final String state;
  final SipCallDirection direction;
  final Uri? remoteUri;
  final SipConferenceId? conferenceId;
  final String? remoteDisplayName;
  SipCallPhase get phase => SipCallPhase.fromNative(state);
}

/// The local conference as the native SDK reports it at one moment.
///
/// The conference exists until its [phase] is [SipConferencePhase.ended], also
/// when only one remote call is left or the local user is not [joined].
final class SipConference {
  const SipConference({
    required this.id,
    required this.state,
    required this.joined,
    required this.callIds,
  });

  final SipConferenceId id;

  /// Native conference state name, such as Created or TerminationPending.
  final String state;

  /// Whether the local microphone and speaker are part of the mix.
  ///
  /// The native SDK also clears this when another call takes the audio.
  final bool joined;

  /// Calls attached to the native conference, in Core call order.
  final List<SipCallId> callIds;

  SipConferencePhase get phase => SipConferencePhase.fromNative(state);
}

/// Audio statistics of the local conference at one moment.
///
/// A null value means not measured or not reported; it is never a zero.
final class SipConferenceStatistics {
  const SipConferenceStatistics({
    required this.conferenceId,
    required this.joined,
    required this.echoCancellationEnabled,
    this.echoCancellerFilter,
    this.inputRoute,
    this.outputRoute,
    required this.legs,
  });

  final SipConferenceId conferenceId;

  /// Whether the local microphone and speaker are part of the mix.
  final bool joined;

  /// The Core's setting, which the SDK applies when the local user joins.
  final bool echoCancellationEnabled;

  /// Software echo canceller selected for the local user in the mixer. Unused
  /// when the audio device cancels echo itself.
  final String? echoCancellerFilter;

  /// Type of the conference's input device, such as Bluetooth or Unknown.
  final String? inputRoute;

  /// Type of the conference's output device, such as Speaker.
  final String? outputRoute;

  /// One entry per call attached to the conference.
  final List<SipCallStatistics> legs;
}

/// Audio statistics of one call in the conference.
///
/// A null value means not measured; it is never a zero.
final class SipCallStatistics {
  const SipCallStatistics({
    required this.callId,
    this.codec,
    this.clockRateHz,
    this.packetsSent,
    this.packetsReceived,
    this.packetsLost,
    this.packetsLate,
    this.lossPercent,
    this.latePercent,
    this.remoteLossPercent,
    this.roundTripMs,
    this.jitterBufferMs,
    this.receiveKbps,
    this.sendKbps,
  });

  final SipCallId callId;

  /// Audio codec in use, as its MIME subtype.
  final String? codec;
  final int? clockRateHz;

  /// RTP packets sent since the stream started.
  final int? packetsSent;

  /// RTP packets received since the stream started.
  final int? packetsReceived;

  /// Cumulative lost packets. Duplicates can make it negative.
  final int? packetsLost;

  /// Cumulative packets that arrived too late to be played.
  final int? packetsLate;

  /// Percent of incoming packets lost, measured about once a second.
  final double? lossPercent;

  /// Percent of incoming packets that came late, measured about once a second.
  final double? latePercent;

  /// Loss rate that the remote end reports for what it receives, 0 to 100.
  final double? remoteLossPercent;

  /// Round-trip time in milliseconds.
  final double? roundTripMs;

  /// Jitter buffer size in milliseconds.
  final double? jitterBufferMs;

  /// Download bandwidth in kbit/s.
  final double? receiveKbps;

  /// Upload bandwidth in kbit/s.
  final double? sendKbps;
}

/// A currently exposed native audio device or route.
final class SipAudioDevice {
  const SipAudioDevice({
    required this.id,
    required this.name,
    required this.canRecord,
    required this.canPlay,
  });

  final SipAudioDeviceId id;
  final String name;
  final bool canRecord;
  final bool canPlay;
}

/// Opaque call identifier. Do not infer or persist the underlying SDK value.
extension type const SipCallId(String value) {}

/// Opaque, local conference identifier, distinct from any call ID.
extension type const SipConferenceId(String value) {}

/// Opaque input/output route identifier from the current device snapshot.
extension type const SipAudioDeviceId(String value) {}

/// A local destination for an explicitly requested WAV recording.
///
/// Storage permission and file ownership are verified by the native adapter.
extension type const SipRecordingPath._(String value) {
  factory SipRecordingPath(String value) {
    if (value.contains('\u0000') ||
        !value.endsWith('.wav') ||
        !(value.startsWith('/') ||
            RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value))) {
      throw ArgumentError('Recording requires a fresh absolute .wav path.');
    }
    return SipRecordingPath._(value);
  }
}

/// A single DTMF digit supported by SIP.
enum SipDtmfTone {
  digit0('0'),
  digit1('1'),
  digit2('2'),
  digit3('3'),
  digit4('4'),
  digit5('5'),
  digit6('6'),
  digit7('7'),
  digit8('8'),
  digit9('9'),
  star('*'),
  pound('#'),
  a('A'),
  b('B'),
  c('C'),
  d('D');

  const SipDtmfTone(this.value);
  final String value;
}

/// Stable UI-level status for managed registration events.
enum SipRegistrationPhase {
  idle,
  registering,
  registered,
  refreshing,
  cleared,
  failed,
  unknown;

  static SipRegistrationPhase fromNative(String state) =>
      switch (state.toLowerCase()) {
        'none' => idle,
        'progress' => registering,
        'ok' => registered,
        'refreshing' => refreshing,
        'cleared' => cleared,
        'failed' => failed,
        _ => unknown,
      };
}

/// Stable UI-level status for local conference events.
enum SipConferencePhase {
  creating,
  active,
  ending,
  ended,
  failed,
  unknown;

  static SipConferencePhase fromNative(String state) =>
      switch (state.toLowerCase()) {
        'instantiated' || 'creationpending' => creating,
        'created' => active,
        'terminationpending' => ending,
        'terminated' || 'deleted' => ended,
        'creationfailed' ||
        'terminationfailed' ||
        'operationfailed' ||
        'rollbackfailed' ||
        'partial' => failed,
        _ => unknown,
      };
}

/// Recognized state of an explicitly requested call or conference recording.
enum SipRecordingPhase {
  started,
  stopped,
  failed,
  unknown;

  static SipRecordingPhase fromNative(String state) =>
      switch (state.toLowerCase()) {
        'started' => started,
        'stopped' => stopped,
        'failed' => failed,
        _ => unknown,
      };
}
