import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

import 'src/generated/sdk_build_info.dart';
import 'src/session_mode.dart';

export 'src/generated/sdk_build_info.dart' show LinphoneSdkBuildInfo;

export 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show
        SipAccount,
        SipAccountId,
        SipAudioDirection,
        SipAudioFault,
        SipAudioCodec,
        SipAudioCodecId,
        SipAudioDevice,
        SipAudioDeviceId,
        SipCallId,
        SipCallStatistics,
        SipCallDetails,
        SipCallOutcome,
        SipConference,
        SipConferenceAudioSummary,
        SipConferenceId,
        SipConferencePhase,
        SipConferenceStatistics,
        SipRecordingPhase,
        SipRejectReason,
        SipResult,
        SipRegistrationPhase,
        SipDtmfMode,
        SipDtmfTone,
        SipLogEntry,
        SipLogLevel,
        SipMediaEncryption,
        SipTurnServer,
        SipTurnTransport,
        SipEndedCall,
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

  /// Adds the one account of this method, the register account.
  ///
  /// `username` is the Digest login, which may differ from the identity URI user.
  /// The same identity cannot also be added by [addAccount].
  ///
  /// [displayName] is sent as the display name of the From address; it is
  /// trimmed, and empty means none. [identity] is a plain SIP URI without one.
  /// [registrationExpiry] is the lifetime to ask the registrar for, in whole
  /// seconds; the registrar may answer with another. Without it the SDK default
  /// applies. Both need [SipCapability.accountOptions].
  ///
  /// [outboundProxy], a `sip:` or `sips:` URI, is the route of the account: it
  /// takes the place of [registrar], which is then not sent anywhere.
  /// [headers] are added to its REGISTER; see [dialCall] for the allowed
  /// headers. Both need [SipCapability.accountRouting].
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    SipTransport transport = SipTransport.tls,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) async {
    final name = _displayName(displayName);
    _requireExpiry(registrationExpiry);
    _requireProxy(outboundProxy);
    final extra = _headers(headers);
    final platform = _managedPlatform();
    linphoneSdkMode.claimManaged();
    if (outboundProxy != null || extra != null) {
      return platform.registerWithRouting(
        identity: identity,
        registrar: registrar,
        username: username,
        password: password,
        transport: transport,
        displayName: name,
        registrationExpiry: registrationExpiry,
        outboundProxy: outboundProxy,
        headers: extra,
      );
    }
    await platform.register(
      identity: identity,
      registrar: registrar,
      username: username,
      password: password,
      transport: transport,
      displayName: name,
      registrationExpiry: registrationExpiry,
    );
  }

  /// Removes only the account that [register] added.
  Future<void> unregister() =>
      _usingManaged((platform) => platform.unregister());

  /// Adds one more account and starts its registration.
  ///
  /// The arguments and their validation are those of [register]. It returns
  /// once the SDK has accepted the account; [events] give the outcome. The same
  /// user and domain twice fails with `ACCOUNT_EXISTS`. Requires
  /// [SipCapability.multipleAccounts].
  Future<SipAccountId> addAccount({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    SipTransport transport = SipTransport.tls,
    String? displayName,
    Duration? registrationExpiry,
    String? outboundProxy,
    Map<String, String>? headers,
  }) async {
    final name = _displayName(displayName);
    _requireExpiry(registrationExpiry);
    _requireProxy(outboundProxy);
    final extra = _headers(headers);
    final platform = _managedPlatform();
    linphoneSdkMode.claimManaged();
    if (outboundProxy != null || extra != null) {
      return platform.addAccountWithRouting(
        identity: identity,
        registrar: registrar,
        username: username,
        password: password,
        transport: transport,
        displayName: name,
        registrationExpiry: registrationExpiry,
        outboundProxy: outboundProxy,
        headers: extra,
      );
    }
    return platform.addAccount(
      identity: identity,
      registrar: registrar,
      username: username,
      password: password,
      transport: transport,
      displayName: name,
      registrationExpiry: registrationExpiry,
    );
  }

  /// Unregisters and removes an account.
  ///
  /// Fails with `NOT_FOUND` for an unknown ID and with `ACCOUNT_IN_USE` while a
  /// call of the account exists. Requires [SipCapability.multipleAccounts].
  Future<void> removeAccount(SipAccountId accountId) =>
      _usingManaged((platform) {
        _requireValue(accountId.value, 'accountId');
        return platform.removeAccount(accountId);
      });

  /// Returns the accounts in the order they were added, including the one from
  /// [register].
  ///
  /// Requires [SipCapability.multipleAccounts].
  Future<List<SipAccount>> getAccounts() =>
      _usingManaged((platform) => platform.getAccounts());

  /// Call before dialing or answering. The operating system may show a prompt.
  Future<bool> requestMicrophonePermission() =>
      _usingManaged((platform) => platform.requestMicrophonePermission());

  /// Calls [sipUri] from the only account.
  ///
  /// With several accounts this fails with `ACCOUNT_REQUIRED`; use [dialCall].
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
  ///
  /// [accountId] chooses the account and needs
  /// [SipCapability.multipleAccounts]. Without it the only account is used;
  /// with several the call fails with `ACCOUNT_REQUIRED`.
  ///
  /// [headers] are added to the INVITE and need [SipCapability.callHeaders].
  /// Names are RFC 3261 tokens, and values cannot hold CR, LF or NUL. Headers
  /// that the SIP stack owns are refused, in their short forms too: From, To,
  /// Via, Contact, Call-ID, CSeq, Route, Record-Route, Max-Forwards,
  /// Authorization, Proxy-Authorization, Content-Length, Content-Type,
  /// Expires, Allow, Supported and Require.
  Future<SipCallId> dialCall(
    Uri uri, {
    SipRecordingPath? recordFilePath,
    SipAccountId? accountId,
    Map<String, String>? headers,
  }) => _usingManaged((platform) {
    _requireSipUri(uri);
    if (accountId != null) _requireValue(accountId.value, 'accountId');
    final extra = _headers(headers);
    if (extra != null) {
      return platform.dialCallWithHeaders(
        uri,
        headers: extra,
        recordFilePath: recordFilePath,
        accountId: accountId,
      );
    }
    if (accountId == null) {
      return platform.dialCall(uri, recordFilePath: recordFilePath);
    }
    return platform.dialAccountCall(
      accountId,
      uri,
      recordFilePath: recordFilePath,
    );
  });

  /// Answers the specific incoming call; pre-arming is optional.
  Future<void> answerCall(
    SipCallId callId, {
    SipRecordingPath? recordFilePath,
  }) => _withCall(callId, (platform) {
    return platform.answerCall(callId, recordFilePath: recordFilePath);
  });

  /// Rejects a ringing call. A PBX can treat busy and declined differently.
  ///
  /// Reasons other than declined need [SipCapability.callDetails].
  Future<void> rejectCall(
    SipCallId callId, {
    SipRejectReason reason = SipRejectReason.declined,
  }) => _withCall(
    callId,
    (platform) => platform.rejectCall(callId, reason: reason),
  );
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
  ///
  /// With [callId] only that call changes, and later calls keep the devices
  /// chosen before. It is refused for a call in the conference and needs
  /// [SipCapability.callAudioDevices].
  Future<void> setAudioDevices({
    SipAudioDeviceId? inputId,
    SipAudioDeviceId? outputId,
    SipCallId? callId,
  }) => _usingManaged((platform) {
    if (inputId == null && outputId == null) {
      throw ArgumentError('Specify an input or output device ID.');
    }
    if (inputId != null) _requireValue(inputId.value, 'inputId');
    if (outputId != null) _requireValue(outputId.value, 'outputId');
    if (callId == null) {
      return platform.setAudioDevices(inputId: inputId, outputId: outputId);
    }
    _requireValue(callId.value, 'callId');
    return platform.setCallAudioDevices(
      callId,
      inputId: inputId,
      outputId: outputId,
    );
  });

  /// Reads the audio statistics of one call once.
  ///
  /// Ask again for newer values, every few seconds at most. Requires
  /// [SipCapability.callStatistics].
  Future<SipCallStatistics> getCallStatistics(SipCallId callId) =>
      _usingManaged((platform) {
        _requireValue(callId.value, 'callId');
        return platform.getCallStatistics(callId);
      });

  /// Lists the SDK's audio codecs in priority order, disabled ones included.
  ///
  /// Requires [SipCapability.audioCodecs].
  Future<List<SipAudioCodec>> getAudioCodecs() =>
      _configuring((platform) => platform.getAudioCodecs());

  /// Enables exactly these codecs, in this priority, for new calls.
  ///
  /// Every other codec is disabled. Set it again after [shutdown]. Requires
  /// [SipCapability.audioCodecs].
  Future<void> setAudioCodecs(List<SipAudioCodecId> codecIds) =>
      _configuring((platform) {
        final ids = List<SipAudioCodecId>.unmodifiable(codecIds);
        if (ids.isEmpty || ids.toSet().length != ids.length) {
          throw ArgumentError('Choose at least one codec, each only once.');
        }
        for (final id in ids) {
          _requireValue(id.value, 'codecIds');
        }
        return platform.setAudioCodecs(ids);
      });

  /// Sets how new calls find a media path through NAT.
  ///
  /// [stunServer] is `host` or `host:port`; null turns STUN off. The STUN
  /// server sees the device's public address. Set it again after [shutdown].
  /// Requires [SipCapability.natPolicy].
  ///
  /// [turnServer] can relay the media and needs [iceEnabled] and
  /// [SipCapability.turn]. The SDK uses one server for both STUN and TURN, so
  /// it cannot be combined with [stunServer]. Its password is held in memory
  /// until the policy is replaced or [shutdown].
  Future<void> setNatPolicy({
    String? stunServer,
    bool iceEnabled = false,
    SipTurnServer? turnServer,
  }) => _configuring((platform) {
    if (stunServer != null &&
        !RegExp(r'^[A-Za-z0-9.\-]+(:\d{1,5})?$').hasMatch(stunServer)) {
      throw ArgumentError('Use a STUN server as host or host:port.');
    }
    if (turnServer == null) {
      return platform.setNatPolicy(
        stunServer: stunServer,
        iceEnabled: iceEnabled,
      );
    }
    if (!iceEnabled) throw ArgumentError('A TURN server needs iceEnabled.');
    if (stunServer != null) {
      throw ArgumentError('Give a STUN server or a TURN server, not both.');
    }
    if (!RegExp(r'^[A-Za-z0-9.\-]+$').hasMatch(turnServer.host) ||
        turnServer.port < 1 ||
        turnServer.port > 65535) {
      throw ArgumentError('Use a TURN host and a port from 1 to 65535.');
    }
    _requireValue(turnServer.username, 'username');
    _requireValue(turnServer.password, 'password');
    _requireOneLine(turnServer.username, 'username');
    _requireOneLine(turnServer.password, 'password');
    return platform.setTurnNatPolicy(turnServer);
  });

  /// Sets the software gain of the microphone; 0 leaves the level unchanged.
  ///
  /// Too much gain distorts speech. Set it again after [shutdown]. Requires
  /// [SipCapability.microphoneGain].
  Future<void> setMicrophoneGain(double decibels) => _configuring((platform) {
    if (!decibels.isFinite) {
      throw ArgumentError('The microphone gain must be finite.');
    }
    return platform.setMicrophoneGain(decibels);
  });

  /// Plays this WAV file for incoming calls; null restores the SDK default.
  ///
  /// Use an absolute path. Set it again after [shutdown]. Requires
  /// [SipCapability.ringtone].
  Future<void> setRingtone(String? filePath) => _configuring((platform) {
    if (filePath != null) _requireWav(filePath);
    return platform.setRingtone(filePath);
  });

  /// Rings on this device while calls use the one from [setAudioDevices].
  ///
  /// Requires [SipCapability.ringerDevice], which phones do not have.
  Future<void> setRingerDevice(SipAudioDeviceId deviceId) =>
      _configuring((platform) {
        _requireValue(deviceId.value, 'deviceId');
        return platform.setRingerDevice(deviceId);
      });

  /// Mutes only the local user's microphone in the conference mix.
  ///
  /// Remote participants keep hearing each other. Requires
  /// [SipCapability.conferenceMicrophone].
  Future<void> setConferenceMicrophoneMuted(
    SipConferenceId conferenceId,
    bool muted,
  ) => _usingManaged((platform) {
    _requireValue(conferenceId.value, 'conferenceId');
    return platform.setConferenceMicrophoneMuted(conferenceId, muted);
  });

  /// Audio quality of the current conference, or of the last one when there is
  /// none.
  ///
  /// Null before the first conference and after [shutdown]. Requires
  /// [SipCapability.conferenceAudioSummary].
  Future<SipConferenceAudioSummary?> getConferenceAudioSummary() =>
      _usingManaged((platform) => platform.getConferenceAudioSummary());

  /// Plays a local WAV file on the output device, or the part between [start]
  /// and [end].
  ///
  /// Fails during a call. A new call stops it. Requires
  /// [SipCapability.playback].
  Future<void> startPlayback(
    String filePath, {
    Duration? start,
    Duration? end,
  }) => _configuring((platform) {
    _requireWav(filePath);
    if ((start?.isNegative ?? false) ||
        (end != null && end <= (start ?? Duration.zero))) {
      throw ArgumentError('The end of the playback must be after its start.');
    }
    return platform.startPlayback(filePath, start: start, end: end);
  });

  /// Stops [startPlayback]. Does nothing when no file is playing.
  Future<void> stopPlayback() =>
      _usingManaged((platform) => platform.stopPlayback());

  /// Whether a file from [startPlayback] is still playing.
  Future<bool> isPlaybackActive() =>
      _usingManaged((platform) => platform.isPlaybackActive());

  /// Sets the SIP User-Agent header. Call it before [register].
  ///
  /// Requires [SipCapability.userAgent].
  Future<void> setUserAgent(String name, String version) =>
      _configuring((platform) {
        final token = RegExp(r'^[A-Za-z0-9.!%*_+`~\-]+$');
        if (!token.hasMatch(name) || !token.hasMatch(version)) {
          throw ArgumentError('Use a name and version without spaces.');
        }
        return platform.setUserAgent(name, version);
      });

  /// Sends REGISTER again, for example after a network change.
  ///
  /// Without [accountId] every account is refreshed. Requires
  /// [SipCapability.registrationRefresh], and
  /// [SipCapability.multipleAccounts] for [accountId].
  Future<void> refreshRegistration({SipAccountId? accountId}) =>
      _usingManaged((platform) {
        if (accountId == null) return platform.refreshRegistration();
        _requireValue(accountId.value, 'accountId');
        return platform.refreshAccountRegistration(accountId);
      });

  /// Starts the Android foreground service, which keeps the SIP Core, its
  /// accounts and calls while no Flutter engine is running.
  ///
  /// The app declares the service and owns its permissions; without exactly one
  /// declaration this fails with `SERVICE_NOT_DECLARED`. Nothing is stored:
  /// after the process is killed, register again. Requires
  /// [SipCapability.foregroundService]; other platforms answer `UNSUPPORTED`.
  Future<void> startForegroundService() =>
      _configuring((platform) => platform.startForegroundService());

  /// Stops the service. [shutdown] stops it too. Requires
  /// [SipCapability.foregroundService].
  Future<void> stopForegroundService() =>
      _usingManaged((platform) => platform.stopForegroundService());

  /// Whether the foreground service is running. Requires
  /// [SipCapability.foregroundService].
  Future<bool> isForegroundServiceRunning() =>
      _usingManaged((platform) => platform.isForegroundServiceRunning());

  /// Asks to show notifications. True without asking below Android 13 (API 33).
  ///
  /// The operating system may show a prompt. Requires
  /// [SipCapability.foregroundService].
  Future<bool> requestNotificationPermission() =>
      _usingManaged((platform) => platform.requestNotificationPermission());

  /// Whether an incoming call may open full screen. True below Android 14
  /// (API 34). Requires [SipCapability.foregroundService].
  Future<bool> canUseFullScreenIntent() =>
      _usingManaged((platform) => platform.canUseFullScreenIntent());

  /// Opens the system setting that allows full-screen incoming calls.
  ///
  /// Returns before the user decides; check [canUseFullScreenIntent] after the
  /// app resumes. Requires [SipCapability.foregroundService].
  Future<void> openFullScreenIntentSettings() =>
      _usingManaged((platform) => platform.openFullScreenIntentSettings());

  /// Arms every later call that has no path of its own with a new WAV file
  /// name in [directoryPath]; null turns this off.
  ///
  /// The directory must be absolute, exist and be writable, and its path must
  /// not contain `.wav`. It only arms: nothing is recorded, and no file is
  /// created, before [startRecording] with the call's
  /// [SipCall.recordFilePath]. A call is never failed because of the directory:
  /// if it is unusable then, the call is not armed. Lasts until [shutdown].
  /// Requires [SipCapability.recordingDirectory].
  Future<void> setRecordingDirectory(String? directoryPath) =>
      _configuring((platform) {
        if (directoryPath != null &&
            (directoryPath.contains('.wav') || !_isAbsolute(directoryPath))) {
          throw ArgumentError('Use an absolute directory without ".wav".');
        }
        return platform.setRecordingDirectory(directoryPath);
      });

  /// Returns the calls that ended since the last take, oldest first, and
  /// forgets them.
  ///
  /// The adapter holds the last 100 in memory until they are taken or
  /// [shutdown]; nothing is written to disk. A call is there before its
  /// [SipCallPhase.ended] or [SipCallPhase.failed] event is sent. Calls that
  /// this API never showed, such as those declined by do not disturb, are not
  /// included. It does not start the Core. Requires [SipCapability.endedCalls].
  Future<List<SipEndedCall>> takeEndedCalls() =>
      _usingManaged((platform) => platform.takeEndedCalls());

  /// How long an incoming call may ring before the SDK declines it, in whole
  /// seconds. Lasts until [shutdown]. Requires
  /// [SipCapability.incomingCallTimeout].
  ///
  /// The caller gets 486 Busy Here and the call ends as
  /// [SipCallOutcome.missed]. The SDK checks about once a second and only past
  /// the timeout, so allow a second or so more. Its default is 30 seconds, and
  /// 45 on Android and iOS.
  Future<void> setIncomingCallTimeout(Duration timeout) =>
      _configuring((platform) {
        _requireSeconds(timeout, 'timeout');
        return platform.setIncomingCallTimeout(timeout);
      });

  /// Mutes or unmutes the local microphone for one live call, also while it is
  /// held. Requires [SipCapability.callMicrophone].
  ///
  /// [setMicrophoneMuted] is separate: the other side hears you only when
  /// neither mutes. On Linux, though, [setMicrophoneMuted] sets this same flag
  /// on the current call. A call in the local conference is refused; use
  /// [setConferenceMicrophoneMuted]. Merging a muted call into the conference
  /// clears its flag.
  Future<void> setCallMicrophoneMuted(SipCallId callId, bool muted) =>
      _withCall(
        callId,
        (platform) => platform.setCallMicrophoneMuted(callId, muted),
      );

  /// SDK log entries, after [setLogLevel] has turned them on.
  ///
  /// They never appear in [events]. With [SipLogLevel.info] or
  /// [SipLogLevel.debug] the text holds SIP messages: phone numbers, addresses
  /// and authentication digests. The plugin stores nothing; ask the user before
  /// sharing it. Requires [SipCapability.logs].
  Stream<SipLogEntry> get logs {
    linphoneSdkMode.requireManagedAvailable();
    return _platform.logs;
  }

  /// Chooses which SDK messages [logs] delivers; null, the default, turns them
  /// off. Lasts until [shutdown]. Requires [SipCapability.logs].
  Future<void> setLogLevel(SipLogLevel? level) =>
      _configuring((platform) => platform.setLogLevel(level));

  /// Encrypts the media of new calls. With [mandatory], a call that cannot use
  /// [encryption] fails instead of running unencrypted.
  ///
  /// SDES keys ([SipMediaEncryption.srtp]) are only as private as the
  /// signalling, so use TLS. [SipMediaEncryption.zrtp] cannot be chosen, and
  /// [mandatory] needs an encryption. An encryption the SDK was built without
  /// fails with `UNSUPPORTED`. Lasts until [shutdown]. Requires
  /// [SipCapability.mediaEncryption].
  Future<void> setMediaEncryption(
    SipMediaEncryption encryption, {
    bool mandatory = false,
  }) => _configuring((platform) {
    if (encryption == SipMediaEncryption.zrtp) {
      throw ArgumentError('ZRTP cannot be chosen.');
    }
    if (mandatory && encryption == SipMediaEncryption.none) {
      throw ArgumentError('Mandatory encryption needs an encryption.');
    }
    return platform.setMediaEncryption(encryption, mandatory: mandatory);
  });

  /// Reads a header of the latest SIP message of the remote party that the SDK
  /// keeps, or null when it has none of that name. A re-INVITE or a session
  /// refresh replaces the headers of the INVITE or answer, so read those when
  /// the call arrives or connects. Not every header is exposed.
  ///
  /// The value comes from the other side: treat it as untrusted. Requires
  /// [SipCapability.callHeaders].
  Future<String?> getCallHeader(SipCallId callId, String name) =>
      _usingManaged((platform) {
        _requireValue(callId.value, 'callId');
        _requireToken(name);
        return platform.getCallHeader(callId, name);
      });

  /// Turns echo cancellation, noise suppression and automatic gain control on
  /// or off for new calls; null leaves a setting unchanged.
  ///
  /// Enabling a filter that the platform's SDK lacks fails with `UNSUPPORTED`.
  /// Lasts until [shutdown]. Requires [SipCapability.audioProcessing].
  Future<void> setAudioProcessing({
    bool? echoCancellation,
    bool? noiseSuppression,
    bool? automaticGain,
  }) => _configuring((platform) {
    if (echoCancellation == null &&
        noiseSuppression == null &&
        automaticGain == null) {
      throw ArgumentError('Choose at least one audio processing setting.');
    }
    return platform.setAudioProcessing(
      echoCancellation: echoCancellation,
      noiseSuppression: noiseSuppression,
      automaticGain: automaticGain,
    );
  });

  /// Sets the software gain of received audio; 0 leaves the level unchanged.
  /// Lasts until [shutdown]. Requires [SipCapability.audioProcessing].
  Future<void> setSpeakerGain(double decibels) => _configuring((platform) {
    if (!decibels.isFinite) {
      throw ArgumentError('The speaker gain must be finite.');
    }
    return platform.setSpeakerGain(decibels);
  });

  /// Stops or resumes playing one call on this device. The other side still
  /// hears you. Requires [SipCapability.callSpeaker].
  ///
  /// A recording of the call loses the other side's voice while it is muted.
  /// The state survives hold and resume, and [SipCall.speakerMuted] reports it.
  /// A call in the local conference is refused, and merging a muted call clears
  /// its flag.
  Future<void> setCallSpeakerMuted(SipCallId callId, bool muted) => _withCall(
    callId,
    (platform) => platform.setCallSpeakerMuted(callId, muted),
  );

  /// Chooses how [sendDtmf] sends digits; the default is
  /// [SipDtmfMode.rfc4733]. Lasts until [shutdown]. Requires
  /// [SipCapability.dtmfMode].
  Future<void> setDtmfMode(SipDtmfMode mode) =>
      _configuring((platform) => platform.setDtmfMode(mode));

  /// Chooses how TLS servers are checked, for connections made afterwards.
  ///
  /// [rootCertificatesPath] is an existing PEM file that replaces the built-in
  /// root certificates; null restores the platform's default roots.
  /// [verifyServer] false turns off certificate and name checks. **That lets
  /// anyone in the network read the login**: use it only for tests, and prefer
  /// the server's own CA file. A registration that is already connected keeps
  /// its connection, so set this before [register]. Lasts until [shutdown].
  /// Requires [SipCapability.tlsPolicy].
  Future<void> setTlsPolicy({
    String? rootCertificatesPath,
    bool verifyServer = true,
  }) => _configuring((platform) {
    if (rootCertificatesPath != null) {
      if (!_isAbsolute(rootCertificatesPath)) {
        throw ArgumentError('Use an absolute path to a PEM file.');
      }
      _requireOneLine(rootCertificatesPath, 'rootCertificatesPath');
    }
    return platform.setTlsPolicy(
      rootCertificatesPath: rootCertificatesPath,
      verifyServer: verifyServer,
    );
  });

  static void _requireOneLine(String value, String parameter) {
    if (value.contains(RegExp(r'[\r\n\x00]'))) {
      throw ArgumentError('$parameter cannot hold CR, LF or NUL.');
    }
  }

  static void _requireProxy(String? value) {
    if (value != null &&
        !RegExp(
          r'^sips?:[^\s\x00<>]+$',
          caseSensitive: false,
        ).hasMatch(value)) {
      throw ArgumentError('Use a sip: or sips: URI as the outbound proxy.');
    }
  }

  static void _requireToken(String name) {
    if (!RegExp(r"^[A-Za-z0-9\-.!%*_+`'~]+$").hasMatch(name)) {
      throw ArgumentError('A header name must be a SIP token.');
    }
  }

  /// Headers that the SIP stack writes itself, with their compact forms.
  static const _stackHeaders = {
    'from', 'f', 'to', 't', 'via', 'v', 'contact', 'm', 'call-id', 'i', //
    'cseq', 'route', 'record-route', 'max-forwards', 'authorization',
    'proxy-authorization', 'content-length', 'l', 'content-type', 'c',
    'expires', 'allow', 'supported', 'k', 'require',
  };

  /// A checked copy, or null when there is nothing to send.
  static Map<String, String>? _headers(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return null;
    for (final MapEntry(key: name, :value) in headers.entries) {
      _requireToken(name);
      if (_stackHeaders.contains(name.toLowerCase())) {
        throw ArgumentError('The $name header belongs to the SIP stack.');
      }
      _requireOneLine(value, name);
    }
    return Map.unmodifiable(headers);
  }

  static void _requireWav(String filePath) {
    if (!filePath.toLowerCase().endsWith('.wav') || !_isAbsolute(filePath)) {
      throw ArgumentError('Use an absolute .wav path.');
    }
  }

  static bool _isAbsolute(String path) =>
      !path.contains('\u0000') &&
      (path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path));

  static String? _displayName(String? value) {
    if (value == null) return null;
    if (value.contains(RegExp(r'[\x00-\x1F\x7F-\x9F]'))) {
      throw ArgumentError('The display name cannot hold control characters.');
    }
    final name = value.trim();
    return name.isEmpty ? null : name;
  }

  static void _requireExpiry(Duration? value) {
    if (value != null) _requireSeconds(value, 'registrationExpiry');
  }

  /// The native SDK takes a positive 32-bit number of seconds.
  static void _requireSeconds(Duration value, String parameter) {
    if (value < const Duration(seconds: 1) ||
        value.inSeconds > 0x7FFFFFFF ||
        value != Duration(seconds: value.inSeconds)) {
      throw ArgumentError('$parameter must be whole seconds, at least 1.');
    }
  }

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

  /// Like [_usingManaged] for operations that can start the native Core.
  Future<T> _configuring<T>(Future<T> Function(LinphonePlatform) command) =>
      _usingManaged((platform) {
        linphoneSdkMode.claimManaged();
        return command(platform);
      });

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
