import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

export 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show SipEvent, SipEventKind, SipTransport;

/// Controls the host's foreground Liblinphone core.
///
/// Subscribe to [events] before issuing commands. Command completion means
/// the native SDK accepted the request; events describe the SIP outcome.
final class LinphoneSdk {
  const LinphoneSdk();

  LinphonePlatform get _platform => LinphonePlatform.instance;

  Stream<SipEvent> get events => _platform.events;

  /// `username` is the Digest login, which may differ from the identity URI user.
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    SipTransport transport = SipTransport.tls,
  }) => _platform.register(
    identity: identity,
    registrar: registrar,
    username: username,
    password: password,
    transport: transport,
  );

  Future<void> unregister() => _platform.unregister();

  /// Call before dialing or answering. The operating system may show a prompt.
  Future<bool> requestMicrophonePermission() =>
      _platform.requestMicrophonePermission();

  Future<void> dial(String sipUri) => _platform.dial(sipUri);
  Future<void> answer() => _platform.answer();
  Future<void> hangUp() => _platform.hangUp();
  Future<void> setMicrophoneMuted(bool muted) =>
      _platform.setMicrophoneMuted(muted);

  /// Dispose of the native core and in-memory SIP configuration.
  Future<void> shutdown() => _platform.shutdown();
}
