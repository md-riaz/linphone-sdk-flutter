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
