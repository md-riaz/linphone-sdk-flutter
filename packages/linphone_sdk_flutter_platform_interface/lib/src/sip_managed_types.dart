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

  /// SIP result, remote hold, transfer progress and audio route of a call.
  callDetails,

  /// Audio statistics of one call, read on request.
  callStatistics,

  /// Order and selection of the audio codecs.
  audioCodecs,

  /// STUN and ICE settings.
  natPolicy,

  /// Software gain of the microphone.
  microphoneGain,

  /// Sound file for incoming calls.
  ringtone,

  /// A separate output device for the ringtone.
  ringerDevice,

  /// Muting the local microphone in the conference mix.
  conferenceMicrophone,

  /// Worst values and audio faults of a whole conference.
  conferenceAudioSummary,

  /// Playing a local WAV file while there is no call.
  playback,

  /// Name and version that the SDK sends in the SIP User-Agent header.
  userAgent,

  /// Sending REGISTER again on request.
  registrationRefresh,

  /// Several accounts at once: adding, listing and removing them, and
  /// choosing one for an outgoing call.
  multipleAccounts,

  /// A foreground service that keeps the SIP Core, its accounts and calls
  /// while no Flutter engine is running. Android only.
  foregroundService,

  /// A directory in which every call gets its own armed recording path.
  recordingDirectory,

  /// Calls that have ended, kept in memory until the app takes them.
  endedCalls,

  /// Display name and registration expiry of an account.
  accountOptions,

  /// How long an incoming call rings before the SDK gives up.
  incomingCallTimeout,

  /// Muting the local microphone for one call.
  callMicrophone,

  /// Audio levels, current quality and media encryption in call statistics.
  audioLevels,

  /// Events for an audio device that cannot be opened or started. Windows
  /// only.
  audioFaults,

  /// SDK log entries, off until a level is set.
  logs,

  /// Choosing SRTP or DTLS-SRTP for the media of new calls.
  mediaEncryption,

  /// A TURN server for ICE.
  turn,

  /// Outbound proxy and extra REGISTER headers of an account.
  accountRouting,

  /// Extra headers on an outgoing call, and reading headers of the remote
  /// party.
  callHeaders,

  /// Echo cancellation, noise suppression, automatic gain and speaker gain.
  audioProcessing,

  /// Not playing one call on the local device.
  callSpeaker,

  /// Choosing how DTMF digits are sent.
  dtmfMode,

  /// Root certificates and server certificate verification for TLS.
  tlsPolicy,

  /// Choosing the audio devices of one call.
  callAudioDevices,
}

/// Which audio device of [SipCapability.audioFaults] failed.
enum SipAudioDirection { input, output }

/// An audio device that could not be opened or started. The SDK carries on with
/// silence.
///
/// Needs [SipCapability.audioFaults].
final class SipAudioFault {
  const SipAudioFault({required this.direction, this.code});

  /// [SipAudioDirection.input] for the microphone, otherwise the speaker.
  /// Needs [SipCapability.audioFaults].
  final SipAudioDirection direction;

  /// Error code of the operating system, such as 0x8889000A on Windows. Null
  /// when the SDK reports none. Needs [SipCapability.audioFaults].
  final String? code;
}

/// Verbosity of SDK log entries. Each level includes the ones before it.
///
/// Needs [SipCapability.logs].
enum SipLogLevel { error, warning, info, debug }

/// One SDK log message.
///
/// At [SipLogLevel.info] and [SipLogLevel.debug] the text holds SIP messages,
/// with phone numbers, addresses and authentication digests. The plugin stores
/// nothing; ask the user before sharing it. Needs [SipCapability.logs].
final class SipLogEntry {
  const SipLogEntry({
    required this.level,
    required this.message,
    required this.time,
    this.domain,
  });

  /// Level of the message. Needs [SipCapability.logs].
  final SipLogLevel level;

  /// Part of the SDK that logged it. Null when unnamed. Needs
  /// [SipCapability.logs].
  final String? domain;

  /// Text of the message. Needs [SipCapability.logs].
  final String message;

  /// When the message was logged, in UTC. Needs [SipCapability.logs].
  final DateTime time;
}

/// Encryption of call media. [SipCapability.mediaEncryption] sets it, and
/// [SipCapability.audioLevels] reports the one a call uses.
enum SipMediaEncryption {
  /// Plain RTP.
  none,

  /// SRTP with keys in the SIP signalling (SDES). The keys are only as private
  /// as the signalling, so use TLS.
  srtp,

  /// SRTP with keys agreed over the media path by DTLS.
  dtlsSrtp,

  /// ZRTP. It can only be read: without comparing its short authentication
  /// string, which this API does not offer, it does not prove who the other
  /// side is.
  zrtp,
}

/// How the client reaches a TURN server. Needs [SipCapability.turn].
enum SipTurnTransport { udp, tcp, tls }

/// A TURN server and its login.
///
/// The password is held only in memory. Needs [SipCapability.turn].
final class SipTurnServer {
  const SipTurnServer({
    required this.host,
    required this.username,
    required this.password,
    this.port = 3478,
    this.transport = SipTurnTransport.udp,
  });

  /// Host name or IPv4 address. Needs [SipCapability.turn].
  final String host;

  /// Port of the server. Needs [SipCapability.turn].
  final int port;

  /// TURN login name. Needs [SipCapability.turn].
  final String username;

  /// TURN password. Needs [SipCapability.turn].
  final String password;

  /// Transport to the server. Needs [SipCapability.turn].
  final SipTurnTransport transport;

  /// Leaves the password out. Needs [SipCapability.turn].
  @override
  String toString() =>
      'SipTurnServer($host:$port, ${transport.name}, username: $username)';
}

/// How DTMF digits are sent. Needs [SipCapability.dtmfMode].
enum SipDtmfMode {
  /// As RTP events (RFC 4733), the SDK's default.
  rfc4733,

  /// As SIP INFO requests.
  sipInfo,
}

/// Call direction relative to the local SIP account.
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

/// Reason sent to the caller when an incoming call is rejected.
enum SipRejectReason { declined, busy }

/// How a finished call ended, as the native SDK recorded it.
enum SipCallOutcome {
  completed,
  aborted,
  missed,
  declined,
  earlyAborted,
  acceptedElsewhere,
  declinedElsewhere,
  unknown;

  static SipCallOutcome fromNative(String status) => switch (status) {
    'Success' => completed,
    'Aborted' => aborted,
    'Missed' => missed,
    'Declined' => declined,
    'EarlyAborted' => earlyAborted,
    'AcceptedElsewhere' => acceptedElsewhere,
    'DeclinedElsewhere' => declinedElsewhere,
    _ => unknown,
  };
}

/// Last SIP result the native SDK holds for a call or a registration.
///
/// It can hold a success such as 200, so check the call or registration phase
/// before treating it as a failure.
final class SipResult {
  const SipResult({this.sipCode, this.reason, this.retryAfter, this.message});

  /// SIP status code, or null when no SIP response was received.
  final int? sipCode;

  /// Native reason name, such as Busy, Forbidden or IOError.
  final String? reason;

  /// Wait time that the server asked for.
  final Duration? retryAfter;

  /// Reason phrase of the last SIP answer. It is text from the server:
  /// untrusted display data. Null when there is none, and in `5.5.49-rc.6` and
  /// earlier. Needs [SipCapability.callDetails].
  final String? message;
}

/// What the native SDK knows about a call besides its state.
///
/// Needs [SipCapability.callDetails].
final class SipCallDetails {
  const SipCallDetails({
    this.remoteHeld,
    this.transferState,
    this.outcome,
    this.result,
    this.inputDeviceId,
    this.outputDeviceId,
  });

  /// Whether the remote side holds this call. Null before media is negotiated.
  final bool? remoteHeld;

  /// Native state of a transfer requested on this call, such as
  /// OutgoingProgress, Connected or Error. Null when none was requested.
  final String? transferState;

  /// Set only when the call has ended.
  final SipCallOutcome? outcome;
  final SipResult? result;

  /// Devices in use by this call. Null when the SDK reports none.
  final SipAudioDeviceId? inputDeviceId;
  final SipAudioDeviceId? outputDeviceId;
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
    this.details,
    this.accountId,
    this.recordFilePath,
    this.startedAt,
    this.duration,
    this.microphoneMuted,
    this.speakerMuted,
  });

  /// Session-local opaque ID; never persist it or use a remote number as an ID.
  final SipCallId id;
  final String state;
  final SipCallDirection direction;
  final Uri? remoteUri;
  final SipConferenceId? conferenceId;
  final String? remoteDisplayName;

  /// Null for adapters without [SipCapability.callDetails].
  final SipCallDetails? details;

  /// Account that the call belongs to. Null when the adapter or the SDK does
  /// not know it.
  final SipAccountId? accountId;

  /// The path that this call is armed to record to. Pass it to
  /// `startRecording`; by itself it does not mean that anything is recorded.
  ///
  /// Null when the call is not armed or the adapter does not report it.
  final SipRecordingPath? recordFilePath;

  /// When the SDK created the call, in UTC. Null for adapters without
  /// [SipCapability.endedCalls].
  final DateTime? startedAt;

  /// Connected time when this snapshot was taken, zero before the answer. Null
  /// for adapters without [SipCapability.endedCalls].
  final Duration? duration;

  /// Whether the local microphone is muted for this call alone. Null for
  /// adapters without [SipCapability.callMicrophone].
  final bool? microphoneMuted;

  /// Whether this call is not played locally. Null for adapters without
  /// [SipCapability.callSpeaker].
  final bool? speakerMuted;
  SipCallPhase get phase => SipCallPhase.fromNative(state);
}

/// A call that has ended, as `takeEndedCalls` returns it.
final class SipEndedCall {
  const SipEndedCall({
    required this.id,
    required this.direction,
    required this.startedAt,
    required this.duration,
    this.remoteUri,
    this.remoteDisplayName,
    this.accountId,
    this.outcome,
    this.result,
    this.recordFilePath,
  });

  /// The ID that the call had while it was live.
  final SipCallId id;
  final SipCallDirection direction;
  final Uri? remoteUri;
  final String? remoteDisplayName;
  final SipAccountId? accountId;

  /// When the SDK created the call, in UTC and to the second.
  final DateTime startedAt;

  /// Connected time, to the second. Zero when the call never connected.
  final Duration duration;
  final SipCallOutcome? outcome;
  final SipResult? result;

  /// Set only when a recording was started for this call.
  final SipRecordingPath? recordFilePath;
}

/// One SIP account of the managed SDK. It holds no username or password.
final class SipAccount {
  const SipAccount({
    required this.id,
    required this.identity,
    required this.state,
    this.result,
  });

  /// Session-local opaque ID; never persist it or derive it from [identity].
  final SipAccountId id;

  /// SIP address of the account.
  final Uri identity;

  /// Native registration state name, such as Progress, Ok or Failed.
  final String state;

  /// Last SIP result of the registration.
  final SipResult? result;

  SipRegistrationPhase get phase => SipRegistrationPhase.fromNative(state);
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
    this.microphoneMuted,
    this.speakingCallIds,
    this.localSpeaking,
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

  /// Whether the local microphone is muted in the mix. Null for adapters
  /// without [SipCapability.conferenceMicrophone].
  final bool? microphoneMuted;

  /// Remote calls that are speaking now, judged from their audio level. Null
  /// when the adapter cannot tell, and in `5.5.49-rc.6` and earlier. Needs
  /// [SipCapability.conferencePresence].
  final List<SipCallId>? speakingCallIds;

  /// Whether the local user is speaking; false after leaving or while muted.
  /// Null when the adapter cannot tell, and in `5.5.49-rc.6` and earlier.
  /// Needs [SipCapability.conferencePresence].
  final bool? localSpeaking;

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

/// Audio statistics of one call.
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
    this.receivedLevelDb,
    this.sentLevelDb,
    this.quality,
    this.mediaEncryption,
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

  /// Level of the audio received from the other side, in dBm0. Needs
  /// [SipCapability.audioLevels].
  final double? receivedLevelDb;

  /// Level of the audio sent to the other side, in dBm0. Needs
  /// [SipCapability.audioLevels].
  final double? sentLevelDb;

  /// The SDK's rating of the call at this moment, from 0 (worst) to 5. Needs
  /// [SipCapability.audioLevels].
  final double? quality;

  /// Encryption that the running call really uses. Needs
  /// [SipCapability.audioLevels].
  final SipMediaEncryption? mediaEncryption;
}

/// Audio quality of one conference from its start until now or its end.
///
/// The adapter samples the calls about once a second. Each `worst` value is the
/// highest that any call reached, and is null when it was never measured.
final class SipConferenceAudioSummary {
  const SipConferenceAudioSummary({
    required this.conferenceId,
    required this.duration,
    required this.legCount,
    this.worstLossPercent,
    this.worstLatePercent,
    this.worstRemoteLossPercent,
    this.worstRoundTripMs,
    this.worstJitterBufferMs,
    this.mixerCuts,
    this.mixerCutMs,
    this.jitterBufferResets,
    this.worstTickerDelayMs,
  });

  final SipConferenceId conferenceId;
  final Duration duration;

  /// Calls that took part, including those that left.
  final int legCount;
  final double? worstLossPercent;
  final double? worstLatePercent;
  final double? worstRemoteLossPercent;
  final double? worstRoundTripMs;
  final double? worstJitterBufferMs;

  /// How often the mixer discarded queued speech of a participant.
  ///
  /// This and the values below come from SDK log messages. They are null when
  /// the adapter cannot read the SDK log, and count for the whole Core, so a
  /// call outside the conference can add to them.
  final int? mixerCuts;

  /// Total speech discarded by [mixerCuts], in milliseconds.
  final int? mixerCutMs;

  /// How often a jitter buffer restarted because it did not settle.
  final int? jitterBufferResets;

  /// Longest reported delay of the audio thread, in milliseconds.
  final int? worstTickerDelayMs;
}

/// An audio codec of the native SDK.
final class SipAudioCodec {
  const SipAudioCodec({
    required this.id,
    required this.name,
    required this.clockRateHz,
    required this.channels,
    required this.enabled,
  });

  final SipAudioCodecId id;

  /// MIME subtype, such as opus or PCMU.
  final String name;
  final int clockRateHz;
  final int channels;
  final bool enabled;
}

/// A currently exposed native audio device or route.
final class SipAudioDevice {
  const SipAudioDevice({
    required this.id,
    required this.name,
    required this.canRecord,
    required this.canPlay,
    this.type,
  });

  final SipAudioDeviceId id;
  final String name;
  final bool canRecord;
  final bool canPlay;

  /// Native type name, such as Speaker, Earpiece, Bluetooth or Unknown. Null
  /// for adapters without [SipCapability.callDetails].
  final String? type;
}

/// Opaque account identifier, valid until the account is removed or the SDK
/// shuts down. Do not persist it.
extension type const SipAccountId(String value) {}

/// Opaque call identifier. Do not infer or persist the underlying SDK value.
extension type const SipCallId(String value) {}

/// Opaque, local conference identifier, distinct from any call ID.
extension type const SipConferenceId(String value) {}

/// Opaque input/output route identifier from the current device snapshot.
extension type const SipAudioDeviceId(String value) {}

/// Audio codec identifier in the form `name/clockRate/channels`.
///
/// It stays the same across sessions, so an app can store the user's order.
extension type const SipAudioCodecId(String value) {}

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
