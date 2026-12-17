import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:linphone_sdk_flutter_ffi/linphone_sdk_flutter_ffi.dart' as raw;
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show SipTransport;

import 'native_sdk.dart';

/// A sanitized error from the typed Liblinphone API.
final class LinphoneSdkException implements Exception {
  const LinphoneSdkException(this.operation, this.message, {this.nativeStatus});

  final String operation;
  final String message;
  final int? nativeStatus;

  @override
  String toString() {
    final code = nativeStatus == null ? '' : ' (native status $nativeStatus)';
    return 'LinphoneSdkException: $operation$code: $message';
  }
}

/// SIP account settings. [username] is the Digest login; it may differ from the
/// user part of [identity]. Credentials are never printed by the facade.
final class LinphoneAccountConfig {
  const LinphoneAccountConfig({
    required this.identity,
    required this.registrar,
    required this.username,
    required this.password,
    this.transport = SipTransport.tls,
  });

  final String identity;
  final String registrar;
  final String username;
  final String password;
  final SipTransport transport;
}

enum SipCoreState { off, startup, on, shutdown, configuring, ready, unknown }

enum SipRegistrationState {
  none,
  progress,
  ok,
  cleared,
  failed,
  refreshing,
  unknown,
}

enum SipCallDirection { outgoing, incoming, unknown }

enum SipCallState {
  idle,
  incomingReceived,
  pushIncomingReceived,
  outgoingInit,
  outgoingProgress,
  outgoingRinging,
  outgoingEarlyMedia,
  connected,
  streamsRunning,
  pausing,
  paused,
  resuming,
  referred,
  error,
  end,
  pausedByRemote,
  updatedByRemote,
  incomingEarlyMedia,
  updating,
  released,
  earlyUpdatedByRemote,
  earlyUpdating,
  unknown;

  bool get isTerminal => this == error || this == end || this == released;
}

/// A snapshot of the remote SIP address's identity and host, copied into Dart.
final class SipRemoteParty {
  const SipRemoteParty({
    required this.username,
    required this.domain,
    required this.explicitPort,
    required this.secure,
  });

  final String? username;
  final String? domain;
  final int? explicitPort;

  /// Whether the URI uses the SIPS scheme; not a claim about SRTP media.
  final bool secure;
}

T _fromIndex<T>(List<T> values, int index) =>
    index >= 0 && index < values.length - 1 ? values[index] : values.last;

String? _readString(ffi.Pointer<ffi.Char> pointer) =>
    pointer == ffi.nullptr ? null : pointer.cast<Utf8>().toDartString();

void _checkStatus(String operation, int status) {
  if (status != 0) {
    throw LinphoneSdkException(
      operation,
      'Liblinphone rejected the operation.',
      nativeStatus: status,
    );
  }
}

ffi.Pointer<T> _nonNull<T extends ffi.NativeType>(
  String operation,
  ffi.Pointer<T> pointer,
) {
  if (pointer == ffi.nullptr) {
    throw LinphoneSdkException(operation, 'Liblinphone returned no object.');
  }
  return pointer;
}

/// Owns one exact-SDK C core for foreground SIP audio on Windows and Linux.
///
/// Use only on the Flutter app's main Dart isolate, and never alongside another
/// Liblinphone core or raw SDK operations. [open] opts into advanced mode for
/// the process; do not switch to the platform-channel client afterwards.
/// Calls are deliberately synchronous and serialized; this layer provides no
/// FFI callbacks or event stream. Call [iterate] regularly (about every 20 ms)
/// and poll [calls] and account/call states. Cancel your timer before [close].
///
/// This class is not a finalizer. Always await [close] before exiting. Native
/// pointers never leave this facade; an account or call handle must not be
/// used after the session closes.
final class LinphoneCoreSession {
  LinphoneCoreSession._(this._sdk, this._core);

  static bool _owned = false;
  static const iterationInterval = Duration(milliseconds: 20);

  final raw.LiblinphoneBindings _sdk;
  final ffi.Pointer<raw.LinphoneCore> _core;
  final Map<int, LinphoneAudioCall> _calls = {};
  LinphoneSipAccount? _account;
  Stopwatch? _unregisterWait;
  Future<void>? _closeFuture;
  bool _closed = false;
  bool _shutdownStarted = false;

  static bool get isSupported => Platform.isLinux || Platform.isWindows;

  /// Opens an ephemeral core without an on-disk SIP configuration.
  ///
  /// Use [libraryPath] and [assetRoot] only as trusted local SDK locations.
  static Future<LinphoneCoreSession> open({
    String? libraryPath,
    String? assetRoot,
  }) async {
    if (!isSupported) {
      throw UnsupportedError(
        'The typed FFI core is currently available on Windows and Linux. '
        'Use LinphoneSdk for foreground audio on Android, iOS and macOS.',
      );
    }
    if (_owned) {
      throw const LinphoneSdkException(
        'open',
        'Another typed core is already opening or active on this isolate.',
      );
    }
    _owned = true;
    try {
      final sdk = await openNativeLinphone(
        libraryPath: libraryPath,
        assetRoot: assetRoot,
      );
      final runtime = raw.linphoneRuntimeInfo(sdk);
      if (runtime.hasJniEntrypoint) {
        throw const LinphoneSdkException(
          'open',
          'This build uses JVM/JNI. Install the non-JNI desktop SDK.',
        );
      }
      final factory = _nonNull('open', sdk.linphone_factory_get());
      if (Platform.isWindows) _configureWindowsResources(sdk, factory, runtime);
      final core = _nonNull(
        'open',
        sdk.linphone_factory_create_core_3(
          factory,
          ffi.nullptr,
          ffi.nullptr,
          ffi.nullptr,
        ),
      );
      var started = false;
      try {
        sdk.linphone_core_enable_auto_iterate(core, 0);
        sdk.linphone_core_set_max_calls(core, 1);
        sdk.linphone_core_enable_push_notification(core, 0);
        sdk.linphone_core_enable_video_capture(core, 0);
        sdk.linphone_core_enable_video_display(core, 0);
        sdk.linphone_core_verify_server_certificates(core, 1);
        sdk.linphone_core_verify_server_cn(core, 1);
        _checkStatus('open', sdk.linphone_core_start(core));
        started = true;
        return LinphoneCoreSession._(sdk, core);
      } finally {
        if (!started) sdk.linphone_core_unref(core);
      }
    } catch (error) {
      _owned = false;
      if (error is LinphoneSdkException) rethrow;
      if (error is raw.LinphoneLoadException) {
        throw LinphoneSdkException('open', error.message);
      }
      if (error is StateError) {
        throw LinphoneSdkException('open', error.message);
      }
      throw const LinphoneSdkException(
        'open',
        'Could not load or initialize the exact Liblinphone SDK.',
      );
    }
  }

  static void _configureWindowsResources(
    raw.LiblinphoneBindings sdk,
    ffi.Pointer<raw.LinphoneFactory> factory,
    raw.LinphoneRuntimeInfo runtime,
  ) {
    final dll = Uri.file(runtime.origin, windows: true);
    final roots = [dll.resolve('.'), dll.resolve('../')];
    final root = roots.where((uri) {
      return File.fromUri(uri.resolve('share/linphone/rootca.pem'))
              .existsSync() &&
          File.fromUri(uri.resolve('share/belr/grammars/sip_grammar.belr'))
              .existsSync();
    }).firstOrNull;
    if (root == null) {
      throw const LinphoneSdkException(
        'open',
        'The matching Windows SDK resource directories are missing.',
      );
    }
    using((arena) {
      ffi.Pointer<ffi.Char> path(String relative) => root
          .resolve(relative)
          .toFilePath(windows: true)
          .toNativeUtf8(allocator: arena)
          .cast<ffi.Char>();
      sdk.linphone_factory_set_top_resources_dir(factory, path('share'));
      sdk.linphone_factory_set_data_resources_dir(
        factory,
        path('share/linphone'),
      );
      sdk.linphone_factory_set_sound_resources_dir(
        factory,
        path('share/sounds/linphone'),
      );
      sdk.linphone_factory_set_msplugins_dir(
        factory,
        path('lib/mediastreamer/plugins'),
      );
    });
  }

  /// Whether this session and all its handles have been released.
  bool get isClosed => _closed;

  SipCoreState get state {
    if (_closed) return SipCoreState.off;
    return _nativeState;
  }

  SipCoreState get _nativeState => _fromIndex(
    SipCoreState.values,
    _sdk.linphone_core_get_global_state(_core),
  );

  LinphoneSipAccount? get account => _account;

  /// The currently known native calls, including an incoming or held call.
  /// Every returned handle is retained until [LinphoneAudioCall.dispose] or
  /// session closure. Retention does not keep a SIP dialog active.
  List<LinphoneAudioCall> get calls {
    _requireOpen('calls');
    final snapshot = <LinphoneAudioCall>[];
    var next = _sdk.linphone_core_get_calls(_core);
    while (next != ffi.nullptr) {
      final pointer = _sdk.bctbx_list_get_data(next).cast<raw.LinphoneCall>();
      if (pointer != ffi.nullptr) snapshot.add(_retainCall(pointer));
      next = _sdk.bctbx_list_next(next);
    }
    return List.unmodifiable(snapshot);
  }

  /// Runs SDK background work, including SIP registrations and call signalling.
  void iterate() {
    _requireOpen('iterate');
    _sdk.linphone_core_iterate(_core);
    _releaseUnregisteredAccount();
  }

  LinphoneSipAccount register(LinphoneAccountConfig config) {
    _requireOpen('register');
    if (_account != null) {
      throw const LinphoneSdkException(
        'register',
        'Unregister the existing account and wait for it to be released.',
      );
    }

    final username = config.username.trim();
    if (username.isEmpty ||
        _containsControl(username) ||
        config.password.isEmpty ||
        config.password.contains('\u0000')) {
      throw const LinphoneSdkException('register', 'Invalid SIP credentials.');
    }

    return using((arena) {
      final identity = _address(arena, config.identity, userRequired: true);
      try {
        final registrar = _address(arena, config.registrar);
        try {
          return _registerAddresses(
            arena,
            config,
            username,
            identity,
            registrar,
          );
        } finally {
          _sdk.linphone_address_unref(registrar);
        }
      } finally {
        _sdk.linphone_address_unref(identity);
      }
    });
  }

  LinphoneSipAccount _registerAddresses(
    Arena arena,
    LinphoneAccountConfig config,
    String username,
    ffi.Pointer<raw.LinphoneAddress> identity,
    ffi.Pointer<raw.LinphoneAddress> registrar,
  ) {
    if (config.transport != SipTransport.tls &&
        (_sdk.linphone_address_get_secure(identity) != 0 ||
            _sdk.linphone_address_get_secure(registrar) != 0)) {
      throw const LinphoneSdkException(
        'register',
        'A SIPS address requires TLS.',
      );
    }

    final transport = switch (config.transport) {
      SipTransport.udp => raw.LinphoneTransportType.LinphoneTransportUdp,
      SipTransport.tcp => raw.LinphoneTransportType.LinphoneTransportTcp,
      SipTransport.tls => raw.LinphoneTransportType.LinphoneTransportTls,
    };
    _checkStatus(
      'setRegistrarTransport',
      _sdk.linphone_address_set_transport(registrar, transport),
    );

    final params = _nonNull(
      'register',
      _sdk.linphone_core_create_account_params(_core),
    );
    try {
      _checkStatus(
        'setIdentity',
        _sdk.linphone_account_params_set_identity_address(params, identity),
      );
      _checkStatus(
        'setRegistrar',
        _sdk.linphone_account_params_set_server_address(params, registrar),
      );
      _sdk.linphone_account_params_enable_register(params, 1);
      _sdk.linphone_account_params_enable_unregister_at_stop(params, 1);
      final account = _nonNull(
        'register',
        _sdk.linphone_core_create_account(_core, params),
      );
      var accepted = false;
      try {
        final identityUser = _nonNull(
          'register',
          _sdk.linphone_address_get_username(identity),
        );
        final domain = _nonNull(
          'register',
          _sdk.linphone_address_get_domain(identity),
        );
        // The URI user is the AuthInfo lookup key. Digest userid is the login.
        final userId = _readString(identityUser) == username
            ? ffi.nullptr.cast<ffi.Char>()
            : username.toNativeUtf8(allocator: arena).cast<ffi.Char>();
        final password = config.password.toNativeUtf8(allocator: arena);
        final ffi.Pointer<raw.LinphoneAuthInfo> auth;
        try {
          auth = _nonNull(
            'register',
            _sdk.linphone_factory_create_auth_info(
              _sdk.linphone_factory_get(),
              identityUser,
              userId,
              password.cast<ffi.Char>(),
              ffi.nullptr,
              ffi.nullptr,
              domain,
            ),
          );
        } finally {
          // The SDK has copied the password; erase this temporary C buffer.
          password
              .cast<ffi.Uint8>()
              .asTypedList(password.length)
              .fillRange(0, password.length, 0);
        }
        try {
          _sdk.linphone_core_add_auth_info(_core, auth);
          try {
            _checkStatus(
              'register',
              _sdk.linphone_core_add_account(_core, account),
            );
            _sdk.linphone_core_set_default_account(_core, account);
          } catch (_) {
            _sdk.linphone_core_remove_auth_info(_core, auth);
            rethrow;
          }
          final handle = LinphoneSipAccount._(
            this,
            account,
            auth,
            config.identity,
          );
          _account = handle;
          accepted = true;
          return handle;
        } finally {
          if (!accepted) _sdk.linphone_auth_info_unref(auth);
        }
      } finally {
        if (!accepted) _sdk.linphone_account_unref(account);
      }
    } finally {
      _sdk.linphone_account_params_unref(params);
    }
  }

  LinphoneAudioCall dial(String sipUri) {
    _requireOpen('dial');
    final account = _account;
    if (account == null ||
        account.isUnregistering ||
        ![
          SipRegistrationState.ok,
          SipRegistrationState.refreshing,
        ].contains(account.state)) {
      throw const LinphoneSdkException(
        'dial',
        'The SIP account is not registered.',
      );
    }
    if (_sdk.linphone_core_get_calls_nb(_core) != 0) {
      throw const LinphoneSdkException(
        'dial',
        'Only one active call is supported.',
      );
    }
    return using((arena) {
      final target = _address(arena, sipUri, userRequired: true);
      try {
        return _withAudioParams('dial', ffi.nullptr, (params) {
          final call = _nonNull(
            'dial',
            _sdk.linphone_core_invite_address_with_params(
              _core,
              target,
              params,
            ),
          );
          return _retainCall(call);
        });
      } finally {
        _sdk.linphone_address_unref(target);
      }
    });
  }

  void _unregister(LinphoneSipAccount account) {
    _requireOpen('unregister');
    if (account.isClosed || account.isUnregistering) return;
    if (_sdk.linphone_core_get_calls_nb(_core) != 0) {
      throw const LinphoneSdkException(
        'unregister',
        'End the active call first.',
      );
    }
    account._unregistering = true;
    _sdk.linphone_core_remove_account(_core, account._pointer);
    _unregisterWait = Stopwatch()..start();
    _releaseUnregisteredAccount();
  }

  void _releaseUnregisteredAccount() {
    final account = _account;
    final wait = _unregisterWait;
    if (account == null || wait == null) return;
    final state = account.state;
    if ([
          SipRegistrationState.none,
          SipRegistrationState.cleared,
          SipRegistrationState.failed,
        ].contains(state) ||
        wait.elapsed >= const Duration(seconds: 6)) {
      // Keep credentials until the unregister operation has had time to complete
      // digest challenges. A timeout does not mean the registrar cleared it.
      _sdk.linphone_core_remove_auth_info(_core, account._auth);
      account._release(state);
      _account = null;
      _unregisterWait = null;
    }
  }

  T _withAudioParams<T>(
    String operation,
    ffi.Pointer<raw.LinphoneCall> call,
    T Function(ffi.Pointer<raw.LinphoneCallParams>) action,
  ) {
    final params = _nonNull(
      operation,
      _sdk.linphone_core_create_call_params(_core, call),
    );
    try {
      _sdk.linphone_call_params_enable_audio(params, 1);
      _sdk.linphone_call_params_enable_video(params, 0);
      final account = _account;
      if (account != null && !account.isUnregistering) {
        _sdk.linphone_call_params_set_account(params, account._pointer);
      }
      return action(params);
    } finally {
      _sdk.linphone_call_params_unref(params);
    }
  }

  LinphoneAudioCall _retainCall(ffi.Pointer<raw.LinphoneCall> call) =>
      _calls.putIfAbsent(
        call.address,
        () => LinphoneAudioCall._(
          this,
          _nonNull('retainCall', _sdk.linphone_call_ref(call)),
        ),
      );

  ffi.Pointer<raw.LinphoneAddress> _address(
    Arena arena,
    String uri, {
    bool userRequired = false,
  }) {
    final text = uri.trim();
    final lower = text.toLowerCase();
    if (_containsControl(text) ||
        !(lower.startsWith('sip:') || lower.startsWith('sips:'))) {
      throw const LinphoneSdkException(
        'parseAddress',
        'Expected a SIP or SIPS URI.',
      );
    }
    final address = _sdk.linphone_factory_create_address(
      _sdk.linphone_factory_get(),
      text.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
    );
    if (address == ffi.nullptr) {
      throw const LinphoneSdkException('parseAddress', 'Invalid SIP URI.');
    }
    final domain = _readString(_sdk.linphone_address_get_domain(address));
    final user = _readString(_sdk.linphone_address_get_username(address));
    if (domain == null ||
        domain.isEmpty ||
        (userRequired && (user == null || user.isEmpty))) {
      _sdk.linphone_address_unref(address);
      throw const LinphoneSdkException(
        'parseAddress',
        'The SIP URI is missing a host or user.',
      );
    }
    return address;
  }

  static bool _containsControl(String value) =>
      value.codeUnits.any((code) => code < 0x20 || code == 0x7f);

  /// Stops the native engine and releases retained handles. If shutdown takes
  /// longer than [timeout], retry [close]; the isolate lease remains held.
  Future<void> close({Duration timeout = const Duration(seconds: 8)}) {
    if (_closed) return Future.value();
    final pending = _closeFuture;
    if (pending != null) return pending;
    if (timeout < Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be nonnegative.');
    }
    final completion = Completer<void>();
    _closeFuture = completion.future;
    unawaited(_close(timeout, completion));
    return completion.future;
  }

  Future<void> _close(Duration timeout, Completer<void> completion) async {
    try {
      _shutdownStarted = true;
      final elapsed = Stopwatch()..start();
      var stopRequested = false;
      while (_nativeState != SipCoreState.off) {
        if (!stopRequested && _nativeState == SipCoreState.on) {
          _sdk.linphone_core_stop_async(_core);
          stopRequested = true;
        }
        if (_nativeState == SipCoreState.off) break;
        if (elapsed.elapsed >= timeout) {
          throw const LinphoneSdkException(
            'close',
            'The SDK is still stopping. Retry close before opening another core.',
          );
        }
        _sdk.linphone_core_iterate(_core);
        if (_nativeState != SipCoreState.off) {
          await Future<void>.delayed(iterationInterval);
        }
      }
      for (final call in _calls.values) {
        call._release();
      }
      _calls.clear();
      _account?._release(null);
      _account = null;
      _unregisterWait = null;
      _sdk.linphone_core_unref(_core);
      _closed = true;
      _owned = false;
      completion.complete();
    } catch (error, stack) {
      completion.completeError(error, stack);
    } finally {
      _closeFuture = null;
    }
  }

  void _requireOpen(String operation) {
    if (_closed || _shutdownStarted) {
      throw LinphoneSdkException(
        operation,
        'The SIP core is closed or stopping.',
      );
    }
  }
}

/// An account retained by its session. Unregistration is asynchronous: keep
/// iterating until [isClosed] is true, then another account can be registered.
final class LinphoneSipAccount {
  LinphoneSipAccount._(this._session, this._pointer, this._auth, this.identity);

  final LinphoneCoreSession _session;
  ffi.Pointer<raw.LinphoneAccount> _pointer;
  ffi.Pointer<raw.LinphoneAuthInfo> _auth;
  final String identity;
  bool _unregistering = false;
  SipRegistrationState _lastState = SipRegistrationState.none;

  bool get isClosed => _pointer == ffi.nullptr;
  bool get isUnregistering => _unregistering && !isClosed;

  /// Last known state if the account was unregistered; no longer polled once
  /// its native handle has been released.
  SipRegistrationState get state {
    if (isClosed || _session._shutdownStarted) return _lastState;
    return _lastState = _fromIndex(
      SipRegistrationState.values,
      _session._sdk.linphone_account_get_state(_pointer),
    );
  }

  void unregister() => _session._unregister(this);

  void _release(SipRegistrationState? finalState) {
    if (isClosed) return;
    if (finalState != null) _lastState = finalState;
    _session._sdk.linphone_auth_info_unref(_auth);
    _auth = ffi.nullptr;
    _session._sdk.linphone_account_unref(_pointer);
    _pointer = ffi.nullptr;
  }
}

/// A retained foreground audio call. Dispose ended handles you no longer use;
/// the session will also release all remaining handles on [LinphoneCoreSession.close].
final class LinphoneAudioCall {
  LinphoneAudioCall._(this._session, this._pointer);

  final LinphoneCoreSession _session;
  ffi.Pointer<raw.LinphoneCall> _pointer;

  raw.LiblinphoneBindings get _sdk => _session._sdk;

  bool get isDisposed => _pointer == ffi.nullptr;

  SipCallState get state {
    _requireHandle('callState');
    return _fromIndex(
      SipCallState.values,
      _sdk.linphone_call_get_state(_pointer),
    );
  }

  SipCallDirection get direction {
    _requireHandle('callDirection');
    return _fromIndex(
      SipCallDirection.values,
      _sdk.linphone_call_get_dir(_pointer),
    );
  }

  SipRemoteParty? get remoteParty {
    _requireHandle('remoteParty');
    final address = _sdk.linphone_call_get_remote_address(_pointer);
    if (address == ffi.nullptr) return null;
    final port = _sdk.linphone_address_get_port(address);
    return SipRemoteParty(
      username: _readString(_sdk.linphone_address_get_username(address)),
      domain: _readString(_sdk.linphone_address_get_domain(address)),
      explicitPort: port > 0 ? port : null,
      secure: _sdk.linphone_address_get_secure(address) != 0,
    );
  }

  Duration get duration {
    _requireHandle('callDuration');
    return Duration(seconds: _sdk.linphone_call_get_duration(_pointer));
  }

  bool get isMicrophoneMuted {
    _requireHandle('microphoneMuted');
    return _sdk.linphone_call_get_microphone_muted(_pointer) != 0;
  }

  void answer() {
    if (![
      SipCallState.incomingReceived,
      SipCallState.incomingEarlyMedia,
    ].contains(state)) {
      throw const LinphoneSdkException('answer', 'The call is not ringing.');
    }
    _session._withAudioParams('answer', _pointer, (params) {
      _checkStatus(
        'answer',
        _sdk.linphone_call_accept_with_params(_pointer, params),
      );
    });
  }

  void hangUp() {
    _requireActive('hangUp');
    _checkStatus('hangUp', _sdk.linphone_call_terminate(_pointer));
  }

  void hold() {
    _requireActive('hold');
    _checkStatus('hold', _sdk.linphone_call_pause(_pointer));
  }

  void resume() {
    _requireActive('resume');
    _checkStatus('resume', _sdk.linphone_call_resume(_pointer));
  }

  void setMicrophoneMuted(bool muted) {
    _requireActive('mute');
    _sdk.linphone_call_set_microphone_muted(_pointer, muted ? 1 : 0);
  }

  void sendDtmf(String digit) {
    _requireActive('sendDtmf');
    final normalized = digit.toUpperCase();
    if (normalized.length != 1 || !'0123456789*#ABCD'.contains(normalized)) {
      throw ArgumentError.value(
        digit,
        'digit',
        'Expected a single DTMF digit.',
      );
    }
    _checkStatus(
      'sendDtmf',
      _sdk.linphone_call_send_dtmf(_pointer, normalized.codeUnitAt(0)),
    );
  }

  /// Releases this view without ending the SIP call.
  void dispose() {
    if (isDisposed) return;
    _session._requireOpen('disposeCall');
    final key = _pointer.address;
    _release();
    _session._calls.remove(key);
  }

  void _release() {
    if (isDisposed) return;
    _sdk.linphone_call_unref(_pointer);
    _pointer = ffi.nullptr;
  }

  void _requireHandle(String operation) {
    _session._requireOpen(operation);
    if (isDisposed) {
      throw LinphoneSdkException(operation, 'The call handle was released.');
    }
  }

  void _requireActive(String operation) {
    _requireHandle(operation);
    if (state.isTerminal) {
      throw LinphoneSdkException(operation, 'The call has already ended.');
    }
  }
}
