import 'package:flutter/services.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// SIP signalling transport. TLS does not by itself enable SRTP media.
enum SipTransport { udp, tcp, tls }

/// Whether an event represents a registration or call transition.
enum SipEventKind { registration, call }

/// A state transition from the native engine.
final class SipEvent {
  const SipEvent(this.kind, this.state);
  final SipEventKind kind;

  /// Native enum name such as Ok, IncomingReceived, StreamsRunning or End.
  /// The exact set can grow without dropping unknown SDK states.
  final String state;
}

/// Platform contract for the single-account, foreground audio API.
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
      _ => throw const FormatException('Unknown Liblinphone event kind.'),
    };
    return SipEvent(kind, raw['state'] as String);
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
}
