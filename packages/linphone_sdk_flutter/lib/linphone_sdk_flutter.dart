import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

import 'src/generated/sdk_build_info.dart';
import 'src/session_mode.dart';

export 'src/generated/sdk_build_info.dart' show LinphoneSdkBuildInfo;

export 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show
        SipAudioDevice,
        SipAudioDeviceId,
        SipCallId,
        SipCallStatistics,
        SipConference,
        SipConferenceId,
        SipConferencePhase,
        SipConferenceStatistics,
        SipRecordingPhase,
        SipRegistrationPhase,
        SipDtmfTone,
        SipRecordingPath,
        SipCall,
        SipCallDirection,
        SipCallPhase,
        SipCapability,
        SipEvent,
        SipEventKind,
        SipTransport;

/// Controls the host's foreground Liblinphone core.
///
/// Subscribe to [events] before issuing commands. Command completion means
/// the native SDK accepted the request; events describe the SIP outcome.
/// The adapter drives Core iteration. Facade instances in an engine share
/// its managed Core; creating a facade does not create another SIP session.
final class LinphoneSdk {
  const LinphoneSdk();

  /// The package version and SDK pin, without starting or loading a Core.
  static LinphoneSdkBuildInfo get buildInfo => linphoneSdkBuildInfo;

  static Future<void>? _shutdownInFlight;

  LinphonePlatform get _platform => LinphonePlatform.instance;

  Stream<SipEvent> get events {
    linphoneSdkMode.requireManagedAvailable();
    return _platform.events;
  }

  /// `username` is the Digest login, which may differ from the identity URI user.
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    SipTransport transport = SipTransport.tls,
  }) async {
    final platform = _managedPlatform();
    linphoneSdkMode.claimManaged();
    await platform.register(
      identity: identity,
      registrar: registrar,
      username: username,
      password: password,
      transport: transport,
    );
  }

  Future<void> unregister() =>
      _usingManaged((platform) => platform.unregister());

  /// Call before dialing or answering. The operating system may show a prompt.
  Future<bool> requestMicrophonePermission() =>
      _usingManaged((platform) => platform.requestMicrophonePermission());

  Future<void> dial(String sipUri) =>
      _usingManaged((platform) => platform.dial(sipUri));
  Future<void> answer() => _usingManaged((platform) => platform.answer());
  Future<void> hangUp() => _usingManaged((platform) => platform.hangUp());
  Future<void> setMicrophoneMuted(bool muted) =>
      _usingManaged((platform) => platform.setMicrophoneMuted(muted));

  /// Discover which typed operation groups this native adapter implements.
  Future<Set<SipCapability>> getManagedCapabilities() =>
      _usingManaged((platform) => platform.getManagedCapabilities());

  /// Returns a snapshot; listen to [events] and refresh after state changes.
  Future<List<SipCall>> getCalls() =>
      _usingManaged((platform) => platform.getCalls());

  /// Starts an outgoing call and returns its session-local ID.
  ///
  /// If given, [recordFilePath] pre-arms a new WAV file before the media starts.
  /// This does not start recording. Await [SipCallPhase.mediaRunning] and then
  /// call [startRecording] explicitly using the same path.
  Future<SipCallId> dialCall(Uri uri, {SipRecordingPath? recordFilePath}) =>
      _usingManaged((platform) {
        _requireSipUri(uri);
        return platform.dialCall(uri, recordFilePath: recordFilePath);
      });

  /// Answers the specific incoming call; pre-arming is optional.
  Future<void> answerCall(
    SipCallId callId, {
    SipRecordingPath? recordFilePath,
  }) => _withCall(callId, (platform) {
    return platform.answerCall(callId, recordFilePath: recordFilePath);
  });

  Future<void> rejectCall(SipCallId callId) =>
      _withCall(callId, (platform) => platform.rejectCall(callId));
  Future<void> hangUpCall(SipCallId callId) =>
      _withCall(callId, (platform) => platform.hangUpCall(callId));
  Future<void> holdCall(SipCallId callId) =>
      _withCall(callId, (platform) => platform.holdCall(callId));
  Future<void> resumeCall(SipCallId callId) =>
      _withCall(callId, (platform) => platform.resumeCall(callId));

  /// Sends one DTMF digit to the selected call.
  Future<void> sendDtmf(SipCallId callId, SipDtmfTone tone) =>
      _withCall(callId, (platform) => platform.sendDtmf(callId, tone));

  /// Requests a blind transfer to a SIP address.
  Future<void> transferCall(SipCallId callId, Uri uri) =>
      _withCall(callId, (platform) {
        _requireSipUri(uri);
        return platform.transferCall(callId, uri);
      });

  /// Requests an attended transfer to another existing call.
  Future<void> transferCallToCall(SipCallId callId, SipCallId targetCallId) =>
      _withCall(callId, (platform) {
        _requireValue(targetCallId.value, 'targetCallId');
        if (callId == targetCallId) {
          throw ArgumentError('Select two distinct calls.');
        }
        return platform.transferCallToCall(callId, targetCallId);
      });

  /// Rejects new incoming calls for this local SDK session when enabled.
  ///
  /// Does not terminate an active call or change OS or PBX settings. The host
  /// app may store its own preference and restore it after opening a new Core.
  Future<void> setDoNotDisturb(bool enabled) =>
      _usingManaged((platform) => platform.setDoNotDisturb(enabled));

  /// Records one active, non-conference call to its pre-armed WAV path.
  Future<void> startRecording(SipCallId callId, SipRecordingPath filePath) =>
      _withCall(callId, (platform) {
        return platform.startRecording(callId, filePath);
      });

  /// Stops an explicit recording and lets the native SDK finalize its file.
  Future<void> stopRecording(SipCallId callId) =>
      _withCall(callId, (platform) => platform.stopRecording(callId));

  /// Creates a local audio conference from two or more existing call IDs.
  ///
  /// These calls must be eligible on the host SDK. A returned ID identifies the
  /// local mixer; it is not a server-side room, SIP URI or persisted identity.
  Future<SipConferenceId> createConference(List<SipCallId> callIds) =>
      _usingManaged((platform) {
        final ids = List<SipCallId>.unmodifiable(callIds);
        if (ids.length < 2 || ids.toSet().length != ids.length) {
          throw ArgumentError(
            'A conference requires at least two distinct call IDs.',
          );
        }
        for (final id in ids) {
          _requireValue(id.value, 'callIds');
        }
        return platform.createConference(ids);
      });

  /// Adds an established standalone call to the conference.
  ///
  /// This also rejoins the local user after [leaveConference], so a finished
  /// consultation call can be merged directly.
  Future<void> addConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => _withCall(callId, (platform) {
    _requireValue(conferenceId.value, 'conferenceId');
    return platform.addConferenceCall(conferenceId, callId);
  });

  /// Takes one call out of the conference without hanging it up.
  ///
  /// The native SDK holds that call. Removing the last call ends the
  /// conference.
  Future<void> removeConferenceCall(
    SipConferenceId conferenceId,
    SipCallId callId,
  ) => _withCall(callId, (platform) {
    _requireValue(conferenceId.value, 'conferenceId');
    return platform.removeConferenceCall(conferenceId, callId);
  });

  /// Ends the conference and hangs up every call in it.
  Future<void> endConference(SipConferenceId conferenceId) =>
      _usingManaged((platform) {
        _requireValue(conferenceId.value, 'conferenceId');
        return platform.endConference(conferenceId);
      });

  /// Takes the local microphone and speaker out of the mix.
  ///
  /// Remote participants stay connected and keep hearing each other; no call is
  /// held. The native SDK does the same when another call takes the audio.
  /// Requires [SipCapability.conferencePresence].
  Future<void> leaveConference(SipConferenceId conferenceId) =>
      _usingManaged((platform) {
        _requireValue(conferenceId.value, 'conferenceId');
        return platform.leaveConference(conferenceId);
      });

  /// Puts the local microphone and speaker back into the mix.
  ///
  /// A running standalone call is held first. The request fails while another
  /// call is still being set up. Requires [SipCapability.conferencePresence].
  Future<void> rejoinConference(SipConferenceId conferenceId) =>
      _usingManaged((platform) {
        _requireValue(conferenceId.value, 'conferenceId');
        return platform.rejoinConference(conferenceId);
      });

  /// Returns the current local conference, or null when there is none.
  ///
  /// Requires [SipCapability.conferencePresence].
  Future<SipConference?> getConference() =>
      _usingManaged((platform) => platform.getConference());

  /// Records the local conference mix to a new WAV file.
  ///
  /// The file holds the local microphone while the user is joined, plus all
  /// remote participants. It continues through leave, rejoin, add and remove.
  /// The conference must be active. No pre-arming is needed. Events of kind
  /// [SipEventKind.recording] carry [SipEvent.conferenceId] and no call ID.
  /// Requires [SipCapability.conferenceRecording].
  Future<void> startConferenceRecording(
    SipConferenceId conferenceId,
    SipRecordingPath filePath,
  ) => _usingManaged((platform) {
    _requireValue(conferenceId.value, 'conferenceId');
    return platform.startConferenceRecording(conferenceId, filePath);
  });

  /// Stops the conference recording and finalizes its file.
  ///
  /// The file is complete only after the [SipRecordingPhase.stopped] event.
  /// Ending the conference or [shutdown] also finalizes it. Requires
  /// [SipCapability.conferenceRecording].
  Future<void> stopConferenceRecording(SipConferenceId conferenceId) =>
      _usingManaged((platform) {
        _requireValue(conferenceId.value, 'conferenceId');
        return platform.stopConferenceRecording(conferenceId);
      });

  /// Reads the conference's audio statistics once.
  ///
  /// Nothing is pushed; ask again for newer values, every few seconds at most.
  /// A null value was not measured. Requires
  /// [SipCapability.conferenceStatistics].
  Future<SipConferenceStatistics> getConferenceStatistics(
    SipConferenceId conferenceId,
  ) => _usingManaged((platform) {
    _requireValue(conferenceId.value, 'conferenceId');
    return platform.getConferenceStatistics(conferenceId);
  });

  Future<List<SipAudioDevice>> getAudioDevices() =>
      _usingManaged((platform) => platform.getAudioDevices());

  /// Selects currently available routes; omitted routes are left unchanged.
  Future<void> setAudioDevices({
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
  }) => _usingManaged((platform) {
    if (inputId == null && outputId == null) {
      throw ArgumentError('Specify an input or output device ID.');
    }
    if (inputId != null) _requireValue(inputId.value, 'inputId');
    if (outputId != null) _requireValue(outputId.value, 'outputId');
    return platform.setAudioDevices(inputId: inputId, outputId: outputId);
  });

  static void _requireValue(String value, String parameter) {
    if (value.trim().isEmpty) {
      throw ArgumentError('$parameter cannot be empty.');
    }
  }

  static void _requireSipUri(Uri uri) {
    if (!const {'sip', 'sips'}.contains(uri.scheme) || uri.path.isEmpty) {
      throw ArgumentError('Use a SIP or SIPS URI with a destination.');
    }
  }

  Future<void> _withCall(
    SipCallId callId,
    Future<void> Function(LinphonePlatform) next,
  ) => _usingManaged((platform) {
    _requireValue(callId.value, 'callId');
    return next(platform);
  });

  LinphonePlatform _managedPlatform() {
    linphoneSdkMode.requireManagedAvailable();
    if (_shutdownInFlight != null) {
      throw StateError(
        'The SIP core is stopping. Await LinphoneSdk.shutdown().',
      );
    }
    return _platform;
  }

  Future<T> _usingManaged<T>(
    Future<T> Function(LinphonePlatform) command,
  ) async => command(_managedPlatform());

  /// Disposes of the native core and its in-memory SIP configuration.
  ///
  /// Concurrent callers share one shutdown. Await success before registering
  /// again or opening the expert SDK. Retry shutdown if the native stop fails.
  Future<void> shutdown() {
    final active = _shutdownInFlight;
    if (active != null) return active;
    try {
      final platform = _platform;
      linphoneSdkMode.claimManaged();
      final generation = linphoneSdkMode.beginManagedShutdown();
      final closing = Future<void>.microtask(() async {
        try {
          await platform.shutdown();
          linphoneSdkMode.managedShutdownCompleted(generation);
        } finally {
          _shutdownInFlight = null;
        }
      });
      _shutdownInFlight = closing;
      return closing;
    } on Object catch (error, stack) {
      return Future<void>.error(error, stack);
    }
  }
}
