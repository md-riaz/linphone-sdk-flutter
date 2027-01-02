import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
// The example keeps its own SipAccount for the sign-in form.
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart' hide SipAccount;

import 'sip_address.dart';

enum CallResult { completed, missed, declined, notCompleted }

/// One finished call. The SDK stores no history, so the app keeps it.
final class CallRecord {
  const CallRecord({
    required this.name,
    required this.address,
    required this.incoming,
    required this.result,
    required this.startedAt,
    required this.duration,
  });

  final String name;
  final Uri? address;
  final bool incoming;
  final CallResult result;
  final DateTime startedAt;
  final Duration duration;
}

/// What the app remembers about a live call beyond the SDK's snapshot.
final class _CallTrack {
  _CallTrack({required this.incoming});

  final bool incoming;
  final DateTime startedAt = DateTime.now();
  DateTime? connectedAt;
  Uri? address;
  String? displayName;
  bool declined = false;

  /// Whether [SipController.history] already has this call from the SDK.
  bool recorded = false;
}

/// All use of the Linphone plugin in this app. The pages only read this class
/// and call its methods, so you can copy it into your own project.
///
/// Two rules shape the code:
///  * A completed SDK future means the request was accepted. The result, such
///    as "registered" or "call ended", arrives through [LinphoneSdk.events].
///  * Every call event triggers a fresh [LinphoneSdk.getCalls] snapshot, which
///    is the only source for the [calls] shown on screen.
class SipController extends ChangeNotifier {
  static const _sdk = LinphoneSdk();
  static const _settings = MethodChannel(
    'linphone_sdk_flutter_example/settings',
  );

  StreamSubscription<SipEvent>? _subscription;
  final _messages = StreamController<String>.broadcast();
  StreamSubscription<SipLogEntry>? _logSubscription;
  final _tracks = <SipCallId, _CallTrack>{};
  final _endedCalls = <SipCallId>{};
  final _recordingPaths = <SipCallId, SipRecordingPath>{};
  final _usedPaths = <SipCallId>{};
  final _recording = <SipCallId>{};
  final _conferencePaths = <SipConferenceId, SipRecordingPath>{};
  final _recordingConferences = <SipConferenceId>{};
  final _holdWaiters = <SipCallId, Completer<bool>>{};
  Completer<void>? _unregistered;
  Uri? _dialing;
  bool _sessionOpen = false;
  bool _disposed = false;

  /// Whether this class writes the history itself, because the SDK does not
  /// keep the calls that ended.
  bool _localHistory = false;

  /// True while a session is shut down, which discards what the SDK kept.
  bool _closing = false;
  int _snapshot = 0;
  SipConferenceId? _conferenceId;
  SipConference? _conference;

  SipAccount? account;
  SipRegistrationPhase registration = SipRegistrationPhase.idle;

  /// True from the first successful registration until [signOut].
  bool signedIn = false;
  bool busy = false;
  bool muted = false;
  bool doNotDisturb = false;

  /// Whether the Android foreground service keeps the session while the app is
  /// closed.
  bool keepRunning = false;

  /// Prepare new calls so that they can be recorded, and allow recording a
  /// conference. Off by default.
  bool allowRecording = false;
  Set<SipCapability> capabilities = const {};

  /// Whether [muted] is what the SDK has, so that it can be applied again. It
  /// is not yet known on a screen that took over a session.
  bool _muteKnown = false;
  List<SipCall> calls = const [];
  SipCallId? _selectedId;
  SipAudioDeviceId? inputDevice;
  SipAudioDeviceId? outputDevice;
  final List<CallRecord> history = [];
  final List<String> recordings = [];

  /// Short texts for a snack bar.
  Stream<String> get messages => _messages.stream;

  /// The newest SDK log lines, kept in memory only.
  final logLines = ListQueue<String>();

  /// Changes with [logLines], so that a busy log does not rebuild the app.
  final logRevision = ValueNotifier<int>(0);
  static const _maxLogLines = 500;

  /// Whether the SDK is asked for log entries. Off by default.
  bool collectingLogs = false;

  // ---------------------------------------------------------------- State ---

  bool supports(SipCapability capability) => capabilities.contains(capability);

  bool get online =>
      registration == SipRegistrationPhase.registered ||
      registration == SipRegistrationPhase.refreshing;

  bool get signingIn =>
      _sessionOpen && !signedIn && registration != SipRegistrationPhase.failed;

  SipCall? get incomingCall =>
      calls.where((call) => call.phase == SipCallPhase.incoming).firstOrNull;

  /// Every call except those still waiting for an answer from this user.
  List<SipCall> get ongoingCalls => [
    for (final call in calls)
      if (call.phase != SipCallPhase.incoming) call,
  ];

  /// The call that the main controls act on.
  SipCall? get selectedCall {
    final ongoing = ongoingCalls;
    return ongoing.where((call) => call.id == _selectedId).firstOrNull ??
        ongoing
            .where((call) => call.phase == SipCallPhase.mediaRunning)
            .firstOrNull ??
        ongoing.firstOrNull;
  }

  SipConferenceId? get conferenceId => _conferenceId;

  /// The last conference snapshot. Null without one, also on adapters that do
  /// not support [SipCapability.conferencePresence].
  SipConference? get conference => _conference;

  bool get inConference => _conferenceId != null;

  /// Whether the local microphone and speaker are in the conference. Without a
  /// snapshot this is assumed for every conference.
  bool get conferenceJoined => inConference && (_conference?.joined ?? true);

  /// Whether [call] is in a conference that the local user has left.
  bool hasLeft(SipCall call) =>
      call.conferenceId != null &&
      call.conferenceId == _conference?.id &&
      !_conference!.joined;

  String nameOf(SipCall call) =>
      call.remoteDisplayName ?? shortAddress(call.remoteUri);

  DateTime? connectedAt(SipCallId id) => _tracks[id]?.connectedAt;

  bool isRecording(SipCallId id) => _recording.contains(id);

  bool isConferenceRecording(SipConferenceId? id) =>
      _recordingConferences.contains(id);

  bool canHold(SipCall call) =>
      call.phase == SipCallPhase.mediaRunning && call.conferenceId == null;

  /// `held` also covers a hold by the other party, which only they can end.
  bool canResume(SipCall call) =>
      call.state == 'Paused' && call.conferenceId == null;

  bool isHeldByOther(SipCall call) => call.state == 'PausedByRemote';

  /// Whether [toggleRecording] can start a recording of this call.
  bool canRecord(SipCall call) =>
      supports(SipCapability.recording) &&
      call.phase == SipCallPhase.mediaRunning &&
      call.conferenceId == null &&
      _recordingPaths.containsKey(call.id) &&
      !_usedPaths.contains(call.id);

  bool canTransfer(SipCall call) =>
      supports(SipCapability.transfer) && _isEstablished(call);

  /// Other calls that [call] can be connected to by an attended transfer.
  List<SipCall> transferTargets(SipCall call) => [
    for (final other in calls)
      if (other.id != call.id && _isEstablished(other)) other,
  ];

  List<SipCall> get _mergeable => [
    for (final call in calls)
      if (_isEstablished(call)) call,
  ];

  bool get canMerge =>
      supports(SipCapability.conference) &&
      _mergeable.length >= (_conferenceId == null ? 2 : 1);

  /// Transfer and conference accept active or locally held standalone calls.
  bool _isEstablished(SipCall call) => canHold(call) || canResume(call);

  // -------------------------------------------------------------- Account ---

  /// Call once. Subscribing first means no registration event is missed.
  Future<void> start() async {
    _subscription = _sdk.events.listen(
      _onEvent,
      onError: (Object _) => _say('Could not read events from the SIP SDK.'),
    );
    await _attempt(() async {
      capabilities = await _sdk.getManagedCapabilities();
    });
    _localHistory = !supports(SipCapability.endedCalls);
    // Calls that ended while no screen was open, such as missed ones.
    await _takeHistory();
    if (supports(SipCapability.foregroundService)) {
      await _attempt(_resume);
    }
    if (!_disposed) notifyListeners();
  }

  /// Takes over the session that the foreground service kept while the app was
  /// closed. The password is not needed again.
  Future<void> _resume() async {
    if (!await _sdk.isForegroundServiceRunning()) return;
    keepRunning = true;
    final kept = (await _sdk.getAccounts()).firstOrNull;
    if (kept == null) return;
    final [user, server] = kept.identity.path.split('@');
    account = SipAccount(user: Uri.decodeComponent(user), server: server);
    _sessionOpen = true;
    registration = kept.phase;
    signedIn = online;
    // The SDK does not report these two, so the Android app keeps them.
    final saved = await _settings.invokeMapMethod<String, bool>('load');
    if (saved != null) {
      doNotDisturb = saved['doNotDisturb']!;
      muted = saved['muted']!;
      _muteKnown = true;
    }
    await _refreshCalls();
    if (calls.isEmpty) muted = false;
  }

  /// Keeps what [_resume] needs for as long as the process, and so the session,
  /// lives. See `MainActivity.kt`.
  Future<void> _saveSettings() async {
    if (!supports(SipCapability.foregroundService)) return;
    await _settings.invokeMethod<void>('save', {
      'doNotDisturb': doNotDisturb,
      'muted': muted,
    });
  }

  /// The password goes to the SDK and is not kept here. [displayName] is used
  /// only with [SipCapability.accountOptions], [outboundProxy] only with
  /// [SipCapability.accountRouting], and the two encryption settings only with
  /// [SipCapability.mediaEncryption].
  Future<void> signIn({
    required String server,
    required String user,
    required String password,
    String authUser = '',
    String displayName = '',
    SipTransport transport = SipTransport.tls,
    String outboundProxy = '',
    SipMediaEncryption encryption = SipMediaEncryption.none,
    bool requireEncryption = false,
  }) => _run(() async {
    final next = SipAccount(user: user, server: server);
    final proxy = supports(SipCapability.accountRouting)
        ? _proxyUri(outboundProxy, transport)
        : null;
    // The SDK holds one account. Close what a failed sign-in or a hot restart
    // left behind; this does nothing when there is no session.
    await _closeSession();
    account = next;
    _sessionOpen = true;
    registration = SipRegistrationPhase.registering;
    notifyListeners();
    try {
      // The shutdown above turned the encryption off again.
      if (encryption != SipMediaEncryption.none &&
          supports(SipCapability.mediaEncryption)) {
        await _sdk.setMediaEncryption(encryption, mandatory: requireEncryption);
      }
      // The user canceled meanwhile.
      if (!_sessionOpen) return;
      await _sdk.register(
        identity: next.identity,
        registrar: next.registrar,
        username: authUser.trim().isEmpty ? next.user : authUser.trim(),
        password: password,
        transport: transport,
        displayName:
            supports(SipCapability.accountOptions) &&
                displayName.trim().isNotEmpty
            ? displayName
            : null,
        outboundProxy: proxy,
      );
    } on Object {
      if (_sessionOpen) registration = SipRegistrationPhase.failed;
      rethrow;
    }
    // This setting belongs to the native session, so apply it to a new one.
    // Skip it if the user canceled meanwhile: that session is gone.
    if (doNotDisturb && _sessionOpen) await _sdk.setDoNotDisturb(true);
    _muteKnown = true;
    await _saveSettings();
  });

  /// A bare host, such as `proxy.example.com:5061`, uses the chosen transport.
  static String? _proxyUri(String input, SipTransport transport) {
    final text = input.trim();
    if (text.isEmpty) return null;
    if (text.contains(RegExp(r'[\s<>]'))) {
      throw const FormatException(
        'Enter a proxy such as proxy.example.com:5061.',
      );
    }
    return text.startsWith(RegExp('sips?:', caseSensitive: false))
        ? text
        : 'sip:$text;transport=${transport.name}';
  }

  /// Also cancels a sign-in that is still in progress.
  Future<void> signOut() => _run(() async {
    for (final call in [...calls]) {
      await _attempt(() => _sdk.hangUpCall(call.id));
    }
    if (online && calls.isEmpty) {
      final done = _unregistered = Completer<void>();
      await _attempt(() async {
        await _sdk.unregister();
        // Let the server confirm, but do not trap the user when it is offline.
        await done.future.timeout(const Duration(seconds: 3), onTimeout: () {});
      });
      _unregistered = null;
    }
    await _closeSession();
  }, force: true);

  Future<void> _closeSession() async {
    // Take what ended first. The calls that end from here on, and those still
    // live, are written by [_finishCall].
    await _takeHistory();
    _closing = true;
    try {
      await _sdk.shutdown();
      // It turned the logs off too; the switch stays as the user left it.
      if (collectingLogs) await _sdk.setLogLevel(SipLogLevel.info);
      // Call, conference and device IDs are invalid after a shutdown.
      for (final id in [..._tracks.keys]) {
        _finishCall(id);
      }
    } finally {
      _closing = false;
    }
    ++_snapshot;
    _sessionOpen = false;
    signedIn = false;
    keepRunning = false;
    registration = SipRegistrationPhase.idle;
    account = null;
    calls = const [];
    _selectedId = null;
    _conferenceId = null;
    _conference = null;
    inputDevice = null;
    outputDevice = null;
    muted = false;
    _endedCalls.clear();
    _recordingPaths.clear();
    _usedPaths.clear();
    _recording.clear();
    _conferencePaths.clear();
    _recordingConferences.clear();
  }

  Future<void> setDoNotDisturb(bool enabled) => _run(() async {
    await _sdk.setDoNotDisturb(enabled);
    doNotDisturb = enabled;
    await _saveSettings();
  });

  /// Runs the Android foreground service. A denied permission does not stop it:
  /// without notifications or the microphone, calls are answered in the app.
  Future<void> setKeepRunning(bool enabled) => _run(() async {
    if (!enabled) {
      await _sdk.stopForegroundService();
      keepRunning = false;
      return;
    }
    if (!await _sdk.requestNotificationPermission()) {
      _say('Allow notifications to see incoming calls outside the app.');
    }
    await _sdk.requestMicrophonePermission();
    await _sdk.startForegroundService();
    keepRunning = true;
  });

  void setAllowRecording(bool enabled) {
    allowRecording = enabled;
    notifyListeners();
  }

  // ---------------------------------------------------------------- Calls ---

  Future<bool> dial(String input) => _run(() async {
    final target = account;
    if (target == null || !online) {
      throw const FormatException('Wait until the account is online.');
    }
    final uri = target.resolve(input);
    await _requireMicrophone();
    await _holdActiveCall();
    final path = await _newRecordingPath();
    _dialing = uri;
    try {
      final id = await _sdk.dialCall(uri, recordFilePath: path);
      // A very fast failure can end the call before this line runs.
      if (!_endedCalls.contains(id)) {
        _tracks.putIfAbsent(id, () => _CallTrack(incoming: false)).address ??=
            uri;
        if (path != null) _recordingPaths[id] = path;
        _selectedId = id;
      }
    } finally {
      _dialing = null;
    }
    await _refreshCalls();
  });

  Future<void> answer(SipCall call) => _run(() async {
    await _requireMicrophone();
    await _holdActiveCall();
    final path = await _newRecordingPath();
    await _sdk.answerCall(call.id, recordFilePath: path);
    if (path != null) _recordingPaths[call.id] = path;
    _selectedId = call.id;
  });

  Future<void> reject(SipCall call) => _run(() async {
    // Set first, because the end event can arrive before the reply.
    _tracks[call.id]?.declined = true;
    await _sdk.rejectCall(call.id);
  }, force: true);

  /// Never blocked by another request that is still running.
  Future<void> hangUp(SipCall call) =>
      _run(() => _sdk.hangUpCall(call.id), force: true);

  Future<void> toggleHold(SipCall call) => _run(() async {
    if (canResume(call)) {
      await _holdActiveCall();
      await _sdk.resumeCall(call.id);
    } else {
      await _stopRecording(call.id);
      await _sdk.holdCall(call.id);
    }
  });

  /// Makes [call] the active one and puts the previous call on hold.
  Future<void> switchTo(SipCall call) => _run(() async {
    if (canResume(call)) {
      await _holdActiveCall();
      await _sdk.resumeCall(call.id);
    }
    _selectedId = call.id;
  });

  Future<void> toggleMute() => _run(() async {
    await _sdk.setMicrophoneMuted(!muted);
    muted = !muted;
    _muteKnown = true;
    await _saveSettings();
  });

  /// Not limited by [busy], so that quick key presses are not lost.
  Future<void> sendDtmf(SipCall call, String key) => _run(
    () => _sdk.sendDtmf(
      call.id,
      SipDtmfTone.values.firstWhere((tone) => tone.value == key),
    ),
    force: true,
  );

  Future<bool> transfer(SipCall call, String input) => _run(() async {
    final uri = account!.resolve(input);
    await _stopRecording(call.id);
    await _sdk.transferCall(call.id, uri);
    _say('Transfer requested.');
  });

  Future<bool> transferTo(SipCall call, SipCall target) => _run(() async {
    await _stopRecording(call.id);
    await _stopRecording(target.id);
    await _sdk.transferCallToCall(call.id, target.id);
    _say('Transfer requested.');
  });

  /// Starts a conference with all calls, or adds new calls to the current one.
  Future<void> merge() => _run(() async {
    final ids = [for (final call in _mergeable) call.id];
    for (final id in ids) {
      await _stopRecording(id);
    }
    if (_conferenceId case final conference?) {
      for (final id in ids) {
        await _sdk.addConferenceCall(conference, id);
      }
    } else {
      _conferenceId = await _sdk.createConference(ids);
    }
    await _refreshCalls();
  });

  Future<void> removeFromConference(SipCall call) => _run(() async {
    await _sdk.removeConferenceCall(call.conferenceId!, call.id);
    await _refreshCalls();
  });

  Future<void> endConference() => _run(() async {
    if (_conferenceId case final conference?) {
      await _sdk.endConference(conference);
    }
  }, force: true);

  /// Stops using the microphone and speaker in the conference. The other
  /// participants stay connected and can still hear each other.
  Future<void> leaveConference() => _run(() async {
    if (_conferenceId case final conference?) {
      await _sdk.leaveConference(conference);
      await _refreshCalls();
    }
  });

  /// The SDK first holds a running call that is not in the conference.
  Future<void> rejoinConference() => _run(() async {
    if (_conferenceId case final conference?) {
      for (final call in calls.where(canHold).toList()) {
        await _stopRecording(call.id);
      }
      await _sdk.rejoinConference(conference);
      await _refreshCalls();
    }
  });

  Future<void> toggleRecording(SipCall call) => _run(() async {
    if (_recording.contains(call.id)) {
      await _sdk.stopRecording(call.id);
      return;
    }
    if (!canRecord(call)) {
      throw FormatException(
        _usedPaths.contains(call.id)
            ? 'This call was already recorded once.'
            : 'Turn on call recording in Settings before the call starts.',
      );
    }
    // Each file is used once. The SDK never overwrites a recording.
    _usedPaths.add(call.id);
    await _sdk.startRecording(call.id, _recordingPaths[call.id]!);
  });

  /// Records the conference mix. Unlike a call, a conference needs no path
  /// before it starts.
  Future<void> toggleConferenceRecording() => _run(() async {
    final conference = _conferenceId;
    if (conference == null) return;
    if (_recordingConferences.contains(conference)) {
      await _sdk.stopConferenceRecording(conference);
      return;
    }
    if (!allowRecording) {
      throw const FormatException('Turn on call recording in Settings first.');
    }
    final path = await _freshRecordingPath();
    // Set first, because the events can arrive before the reply.
    _conferencePaths[conference] = path;
    await _sdk.startConferenceRecording(conference, path);
  });

  /// One snapshot, or null when there is none. Errors are not shown, because
  /// the statistics view asks again.
  Future<SipConferenceStatistics?> loadConferenceStatistics() async {
    final conference = _conferenceId;
    if (conference == null) return null;
    try {
      return await _sdk.getConferenceStatistics(conference);
    } on Object {
      return null;
    }
  }

  Future<List<SipAudioDevice>> loadAudioDevices() async {
    var devices = const <SipAudioDevice>[];
    await _attempt(() async => devices = await _sdk.getAudioDevices());
    return devices;
  }

  Future<void> selectInput(SipAudioDevice device) => _run(() async {
    await _sdk.setAudioDevices(inputId: device.id);
    inputDevice = device.id;
  });

  Future<void> selectOutput(SipAudioDevice device) => _run(() async {
    await _sdk.setAudioDevices(outputId: device.id);
    outputDevice = device.id;
  });

  // ---------------------------------------------------------- Diagnostics ---

  /// Needs [SipCapability.logs]. At this level the SDK logs SIP messages.
  Future<void> setCollectLogs(bool enabled) => _run(() async {
    if (enabled) {
      _logSubscription ??= _sdk.logs.listen(_addLog, onError: (Object _) {});
    }
    await _sdk.setLogLevel(enabled ? SipLogLevel.info : null);
    collectingLogs = enabled;
    if (!enabled) {
      unawaited(_logSubscription?.cancel());
      _logSubscription = null;
    }
  });

  void _addLog(SipLogEntry entry) {
    if (_disposed) return;
    logLines.add(
      '${entry.time.toIso8601String()} ${entry.level.name} '
      '${entry.domain ?? ''}: ${entry.message}',
    );
    if (logLines.length > _maxLogLines) logLines.removeFirst();
    logRevision.value++;
  }

  void clearLogs() {
    logLines.clear();
    logRevision.value++;
  }

  // --------------------------------------------------------------- Events ---

  void _onEvent(SipEvent event) {
    if (_disposed) return;
    switch (event.kind) {
      case SipEventKind.registration:
        _onRegistration(event.registrationPhase!, event.result?.message);
      case SipEventKind.call:
        _onCall(event);
        // The SDK has the entry before it reports the end of a call.
        if (!_closing &&
            (event.callPhase == SipCallPhase.ended ||
                event.callPhase == SipCallPhase.failed)) {
          unawaited(_takeHistory());
        }
        unawaited(_refreshCalls());
      case SipEventKind.conference:
        if (event.conferencePhase == SipConferencePhase.ended) {
          if (_conferenceId == event.conferenceId) {
            _conferenceId = null;
            _conference = null;
          }
        } else {
          _conferenceId = event.conferenceId ?? _conferenceId;
          if (supports(SipCapability.conferencePresence)) {
            _conference = event.conference ?? _conference;
          }
          // Never keep the snapshot of an earlier conference.
          if (_conference?.id != _conferenceId) _conference = null;
          if (event.conferencePhase == SipConferencePhase.failed) {
            _say('The conference could not be changed.');
          }
        }
        unawaited(_refreshCalls());
      case SipEventKind.recording:
        _onRecording(event);
      case SipEventKind.audioDevices:
        break; // The device sheets read the list each time they open.
      case SipEventKind.audioFault:
        break; // This app does not report device faults.
    }
    notifyListeners();
  }

  void _onRegistration(SipRegistrationPhase phase, String? serverText) {
    switch (phase) {
      case SipRegistrationPhase.idle || SipRegistrationPhase.cleared:
        if (_unregistered case final done? when !done.isCompleted) {
          done.complete();
        }
      // A late event from a closed session must not change the sign-in page.
      case _ when !_sessionOpen:
        return;
      case SipRegistrationPhase.registered:
        signedIn = true;
      case SipRegistrationPhase.failed
          when registration != SipRegistrationPhase.failed:
        _say(
          _withServerText(
            signedIn
                ? 'The connection to the SIP server was lost.'
                : 'Sign-in failed. Check the server, transport and password.',
            serverText,
          ),
        );
      case _:
        break;
    }
    registration = phase;
  }

  void _onCall(SipEvent event) {
    final id = event.callId;
    if (id == null || _endedCalls.contains(id)) return;
    final phase = event.callPhase!;
    if (phase == SipCallPhase.incoming || phase == SipCallPhase.outgoing) {
      _tracks.putIfAbsent(
        id,
        () => _CallTrack(incoming: phase == SipCallPhase.incoming),
      );
    } else if (phase == SipCallPhase.failed && _dialing != null) {
      _tracks.putIfAbsent(
        id,
        () => _CallTrack(incoming: false)..address = _dialing,
      );
    }
    final track = _tracks[id];
    if (track != null) {
      track.address = event.remoteUri ?? track.address;
      track.displayName = event.remoteDisplayName ?? track.displayName;
    }
    switch (phase) {
      case SipCallPhase.connected:
        track?.connectedAt ??= DateTime.now();
      case SipCallPhase.mediaRunning:
        track?.connectedAt ??= DateTime.now();
        // Mute is per call on Linux and per session elsewhere. Applying it
        // again keeps the button and the microphone in agreement.
        if (_muteKnown) {
          unawaited(_sdk.setMicrophoneMuted(muted).catchError((Object _) {}));
        }
      case SipCallPhase.held:
        _holdWaiters.remove(id)?.complete(true);
      case SipCallPhase.ended:
        _finishCall(id);
      case SipCallPhase.failed:
        _finishCall(
          id,
          failed: true,
          serverText: event.result?.message ?? event.details?.result?.message,
        );
      case _:
        break;
    }
  }

  void _onRecording(SipEvent event) {
    final id = event.callId;
    if (id == null) {
      _onConferenceRecording(event);
      return;
    }
    switch (event.recordingPhase!) {
      case SipRecordingPhase.started:
        _recording.add(id);
      case SipRecordingPhase.stopped:
        _recording.remove(id);
        // This event can arrive after the call itself has ended.
        _saveRecording(_recordingPaths[id]);
      case SipRecordingPhase.failed:
        _recording.remove(id);
        _say('The recording failed.');
      case SipRecordingPhase.unknown:
        break;
    }
  }

  void _onConferenceRecording(SipEvent event) {
    final id = event.conferenceId;
    if (id == null) return;
    switch (event.recordingPhase!) {
      case SipRecordingPhase.started:
        _recordingConferences.add(id);
      case SipRecordingPhase.stopped:
        _recordingConferences.remove(id);
        // This event can arrive after the conference itself has ended.
        _saveRecording(_conferencePaths.remove(id));
      case SipRecordingPhase.failed:
        _recordingConferences.remove(id);
        _conferencePaths.remove(id);
        _say('The recording failed.');
      case SipRecordingPhase.unknown:
        break;
    }
  }

  void _saveRecording(SipRecordingPath? path) {
    if (path == null) return;
    recordings.add(path.value);
    _say('Recording saved.');
  }

  /// Forgets a live call and, without [SipCapability.endedCalls], writes its
  /// history entry. Safe to call twice: `End` is followed by `Released` for the
  /// same call.
  void _finishCall(SipCallId id, {bool failed = false, String? serverText}) {
    _endedCalls.add(id);
    _holdWaiters.remove(id)?.complete(false);
    final track = _tracks.remove(id);
    if (track == null) return;
    final connectedAt = track.connectedAt;
    final name = track.displayName ?? shortAddress(track.address);
    if ((_localHistory || _closing) && !track.recorded) {
      history.insert(
        0,
        CallRecord(
          name: name,
          address: track.address,
          incoming: track.incoming,
          result: switch (track) {
            _ when connectedAt != null => CallResult.completed,
            _CallTrack(incoming: false) => CallResult.notCompleted,
            _CallTrack(declined: true) => CallResult.declined,
            _ => CallResult.missed,
          },
          startedAt: track.startedAt,
          duration: connectedAt == null
              ? Duration.zero
              : DateTime.now().difference(connectedAt),
        ),
      );
    }
    if (failed) {
      _say(
        _withServerText(
          'The call with $name could not be completed.',
          serverText,
        ),
      );
    }
    if (_tracks.isEmpty) muted = false;
  }

  /// Moves the calls that the SDK kept since the last time into [history].
  Future<void> _takeHistory() async {
    if (!supports(SipCapability.endedCalls)) return;
    final List<SipEndedCall> ended;
    try {
      ended = await _sdk.takeEndedCalls();
    } on Object {
      return; // The next ended call asks again.
    }
    for (final call in ended) {
      _tracks[call.id]?.recorded = true;
      final incoming = call.direction == SipCallDirection.incoming;
      history.insert(
        0,
        CallRecord(
          name: call.remoteDisplayName ?? shortAddress(call.remoteUri),
          address: call.remoteUri,
          incoming: incoming,
          result: switch (call.outcome) {
            // The duration has whole seconds, so a short call can show zero.
            SipCallOutcome.completed => CallResult.completed,
            _ when call.duration > Duration.zero => CallResult.completed,
            _ when !incoming => CallResult.notCompleted,
            SipCallOutcome.declined ||
            SipCallOutcome.declinedElsewhere => CallResult.declined,
            _ => CallResult.missed,
          },
          startedAt: call.startedAt.toLocal(),
          duration: call.duration,
        ),
      );
    }
    if (!_disposed && ended.isNotEmpty) notifyListeners();
  }

  /// Replaces [calls] and [conference]. An older reply that arrives late is dropped.
  Future<void> _refreshCalls() async {
    final snapshot = ++_snapshot;
    final List<SipCall> latest;
    try {
      latest = await _sdk.getCalls();
    } on Object {
      return; // The next event asks again.
    }
    if (_disposed || snapshot != _snapshot) return;
    calls = [
      for (final call in latest)
        if (!_endedCalls.contains(call.id) &&
            call.phase != SipCallPhase.ended &&
            call.phase != SipCallPhase.failed)
          call,
    ];
    for (final call in calls) {
      final track = _tracks.putIfAbsent(
        call.id,
        () => _CallTrack(incoming: call.direction == SipCallDirection.incoming),
      );
      track.address = call.remoteUri ?? track.address;
      track.displayName = call.remoteDisplayName ?? track.displayName;
      // A call that was running before this screen opened keeps its timer.
      final duration = call.duration ?? Duration.zero;
      if (duration > Duration.zero) {
        track.connectedAt ??= DateTime.now().subtract(duration);
      } else if (call.phase == SipCallPhase.mediaRunning) {
        track.connectedAt ??= DateTime.now();
      }
    }
    final live = {for (final call in calls) call.id};
    for (final id in [..._tracks.keys]) {
      if (!live.contains(id)) _finishCall(id);
    }
    if (calls.isEmpty) {
      _conferenceId = null;
      _conference = null;
    }
    notifyListeners();
    if (supports(SipCapability.conferencePresence)) {
      await _refreshConference(snapshot);
    }
  }

  Future<void> _refreshConference(int snapshot) async {
    final SipConference? latest;
    try {
      latest = await _sdk.getConference();
    } on Object {
      return;
    }
    // A newer event or refresh has replaced this reply.
    if (_disposed || snapshot != _snapshot) return;
    _conference = latest?.phase == SipConferencePhase.ended ? null : latest;
    _conferenceId = _conference?.id;
    notifyListeners();
  }

  // -------------------------------------------------------------- Helpers ---

  Future<void> _requireMicrophone() async {
    if (!await _sdk.requestMicrophonePermission()) {
      throw const FormatException(
        'Allow microphone access in the system settings to make calls.',
      );
    }
  }

  /// Two calls must not use the microphone at once. Waits for the SDK to report
  /// the hold, because the request alone does not mean that audio has stopped.
  Future<void> _holdActiveCall() async {
    for (final call in calls.where(canHold).toList()) {
      await _stopRecording(call.id);
      final held = _holdWaiters[call.id] = Completer<bool>();
      try {
        await _sdk.holdCall(call.id);
        await held.future.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        throw const FormatException('The current call could not be held.');
      } finally {
        _holdWaiters.remove(call.id);
      }
    }
  }

  /// Hold, transfer and conference are refused while a call is recording.
  Future<void> _stopRecording(SipCallId id) async {
    if (_recording.contains(id)) await _sdk.stopRecording(id);
  }

  /// A recording path must be given when the call starts. It does not start
  /// the recording.
  Future<SipRecordingPath?> _newRecordingPath() async {
    if (!allowRecording || !supports(SipCapability.recording)) return null;
    return _freshRecordingPath();
  }

  /// A real app should use its own documents folder.
  Future<SipRecordingPath> _freshRecordingPath() async {
    final created = await Directory.systemTemp.createTemp('sip-recording-');
    final folder = await created.resolveSymbolicLinks();
    return SipRecordingPath('$folder${Platform.pathSeparator}call.wav');
  }

  /// The server chooses [serverText]. Show it, but never trust it.
  static String _withServerText(String text, String? serverText) =>
      serverText == null ? text : '$text Server: $serverText';

  void _say(String text) {
    if (!_disposed) _messages.add(text);
  }

  /// Runs one user action and reports its error. Other actions wait their turn
  /// unless [force] is set. Returns whether the SDK accepted the request.
  Future<bool> _run(
    Future<void> Function() action, {
    bool force = false,
  }) async {
    if (_disposed || (busy && !force)) return false;
    final owner = !busy;
    if (owner) busy = true;
    notifyListeners();
    final accepted = await _attempt(action);
    if (owner) busy = false;
    if (!_disposed) notifyListeners();
    return accepted;
  }

  Future<bool> _attempt(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on PlatformException catch (error) {
      // Codes differ between platforms. Show the text, do not branch on it.
      _say(error.message ?? 'The SIP SDK refused the request (${error.code}).');
    } on FormatException catch (error) {
      _say(error.message);
    } on Object catch (error) {
      _say('The request failed (${error.runtimeType}).');
    }
    return false;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    unawaited(_messages.close());
    unawaited(_logSubscription?.cancel());
    logRevision.dispose();
    // A shutdown would also stop the service that should keep the session.
    if (!keepRunning) unawaited(_sdk.shutdown().catchError((Object _) {}));
    super.dispose();
  }
}
