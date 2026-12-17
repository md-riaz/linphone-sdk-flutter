import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'session_mode.dart';

const _methods = MethodChannel('linphone_sdk_flutter_android/public_sdk');
const _events = EventChannel('linphone_sdk_flutter_android/public_sdk/events');

/// Opens expert access to the pinned Liblinphone Java SDK on Android.
///
/// Before switching from the managed `LinphoneSdk` client, await its shutdown.
/// Do not attempt to start another core through FFI or another Flutter engine.
Future<AndroidLinphoneSession> openAndroidLinphone() async {
  _requireAndroidHost();
  linphoneSdkMode.claimAdvanced();
  return AndroidLinphoneSession.connect(_methods, _events);
}

/// Describes the pinned Java operations and callbacks this adapter exposes.
///
/// Does not create a Core or take ownership from the managed SDK.
Future<AndroidLinphoneCatalog> describeAndroidLinphone() async {
  _requireAndroidHost();
  return AndroidLinphoneCatalog.read(_methods);
}

void _requireAndroidHost() {
  if (!Platform.isAndroid) {
    throw UnsupportedError(
      'The Java SDK bridge only runs on Android. Use native.dart on '
      'supported desktop and Apple hosts.',
    );
  }
  if (ServicesBinding.rootIsolateToken == null) {
    throw StateError('Use the Android SDK on the root Flutter isolate.');
  }
}

/// Exact wire identifiers supported by the bundled Android SDK bridge.
final class AndroidLinphoneCatalog {
  AndroidLinphoneCatalog._(this.sdkVersion, this.operations, this.callbacks);

  final String sdkVersion;
  final Map<String, List<String>> operations;
  final Map<String, List<String>> callbacks;

  @visibleForTesting
  static Future<AndroidLinphoneCatalog> read(MethodChannel channel) async {
    final value = await channel.invokeMapMethod<String, Object?>('describe');
    final version = value?['sdkVersion'];
    if (version is! String || version.isEmpty) {
      throw const FormatException('Missing Android SDK version.');
    }
    return AndroidLinphoneCatalog._(
      version,
      _readEntries(value?['operations']),
      _readEntries(value?['callbacks']),
    );
  }

  static Map<String, List<String>> _readEntries(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const FormatException('Invalid Android SDK catalog.');
    }
    final result = <String, List<String>>{};
    for (final entry in value.entries) {
      final key = entry.key;
      final methods = entry.value;
      if (key is! String ||
          methods is! List<Object?> ||
          methods.any((item) => item is! String)) {
        throw const FormatException('Invalid Android SDK catalog entry.');
      }
      result[key] = List.unmodifiable(methods.cast<String>());
    }
    return Map.unmodifiable(result);
  }
}

/// An opaque SDK object, valid only in the session that returned it.
///
/// It is not a pointer. Pass it as an argument to [AndroidLinphoneSession.invoke]
/// instead of using JVM or C addresses.
final class AndroidLinphoneObject {
  AndroidLinphoneObject._(this._session, this._id, this.type);

  final AndroidLinphoneSession _session;
  final int _id;
  bool _released = false;

  /// The upstream Java SDK interface name, such as `Call`.
  final String type;

  bool get isValid => _session.isOpen && !_released;

  @override
  String toString() => 'AndroidLinphoneObject($type)';
}

/// A callback from an upstream Java listener attached to a native object.
final class AndroidLinphoneEvent {
  AndroidLinphoneEvent._(this.subscription, this.method, List<Object?> args)
    : arguments = List.unmodifiable(args);

  final int subscription;
  final String method;
  final List<Object?> arguments;
}

/// One owner of the Android Java SDK.
///
/// The plugin dispatches calls on the native owner Looper. Futures indicate
/// Java operation completion, not completion of asynchronous SIP actions.
final class AndroidLinphoneSession {
  AndroidLinphoneSession._(this._channel, this._eventChannel);

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final _handles = <int, AndroidLinphoneObject>{};
  late final AndroidLinphoneObject core;
  late final AndroidLinphoneObject factory;
  late final Stream<AndroidLinphoneEvent> events = _eventChannel
      .receiveBroadcastStream()
      .where((_) => isOpen)
      .map((message) {
        if (message is! Map<Object?, Object?> ||
            message['subscription'] is! int ||
            message['method'] is! String ||
            message['arguments'] is! List<Object?>) {
          throw const FormatException('Invalid Android SDK callback.');
        }
        return AndroidLinphoneEvent._(
          message['subscription']! as int,
          message['method']! as String,
          (message['arguments']! as List<Object?>).map(_decode).toList(),
        );
      });

  Future<void>? _closing;
  bool get isOpen => _closing == null;

  @visibleForTesting
  static Future<AndroidLinphoneSession> connect(
    MethodChannel channel,
    EventChannel events,
  ) async {
    final session = AndroidLinphoneSession._(channel, events);
    final response = await channel.invokeMapMethod<String, Object?>('open');
    try {
      session.core = session._root(response?['core'], 'Core');
      session.factory = session._root(response?['factory'], 'Factory');
      return session;
    } on FormatException {
      // The platform already accepted open; dispose of its ownership even if
      // an incompatible adapter returned an unusable protocol response.
      try {
        await session.close();
      } on PlatformException {
        // Do not hide the original protocol failure. The platform keeps its
        // ownership fence active if the native core could not stop safely.
      }
      rethrow;
    }
  }

  /// Invokes a pinned SDK operation by its exact JVM descriptor identifier.
  ///
  /// Use the exact identifier from the generated allowlist, e.g.
  /// `Core#getCurrentCall()Lorg/linphone/core/Call;`. Arguments and results
  /// use Dart primitives, strings (including enum names), [Uint8List],
  /// immutable lists and [AndroidLinphoneObject] handles. Ordinary maps and
  /// objects from another session are rejected.
  Future<Object?> invoke(
    AndroidLinphoneObject target,
    String operation, [
    List<Object?> arguments = const [],
  ]) async {
    final id = _valid(target);
    if (operation.isEmpty) throw ArgumentError.value(operation, 'operation');
    final result = await _channel.invokeMethod<Object?>('invoke', {
      'target': id,
      'operation': operation,
      'arguments': arguments.map(_encode).toList(growable: false),
    });
    _requireOpen();
    return _decode(result);
  }

  /// Adds the upstream Java listener supported by [target].
  ///
  /// Listen to [events] first. The returned integer identifies this native
  /// subscription. Pass it to [unsubscribe] before releasing its target.
  Future<int> subscribe(AndroidLinphoneObject target) async {
    final response = await _channel.invokeMethod<int>('subscribe', {
      'target': _valid(target),
    });
    _requireOpen();
    if (response == null || response <= 0) {
      throw const FormatException('Invalid Android SDK subscription ID.');
    }
    return response;
  }

  Future<void> unsubscribe(int subscription) async {
    _requireOpen();
    if (subscription <= 0) {
      throw ArgumentError.value(subscription, 'subscription');
    }
    await _channel.invokeMethod<void>('unsubscribe', {
      'subscription': subscription,
    });
  }

  /// Requests microphone access from the current Android Activity.
  Future<bool> requestMicrophonePermission() =>
      _requestPermission('requestMicrophonePermission');

  /// Requests camera access if the host app declares the camera permission.
  Future<bool> requestCameraPermission() =>
      _requestPermission('requestCameraPermission');

  Future<bool> _requestPermission(String method) async {
    _requireOpen();
    final granted = await _channel.invokeMethod<bool>(method);
    _requireOpen();
    return granted ?? false;
  }

  /// Releases this handle from the Dart bridge, not a SIP call itself.
  ///
  /// [core] and [factory] are session-owned; close the session to release them.
  Future<void> release(AndroidLinphoneObject object) async {
    final id = _valid(object);
    if (identical(object, core) || identical(object, factory)) {
      throw ArgumentError('Close the session to release Core and Factory.');
    }
    object._released = true;
    try {
      await _channel.invokeMethod<void>('release', {'target': id});
    } on PlatformException catch (error) {
      // Android checks subscriptions before mutating the registry.
      if (error.code == 'ANDROID_SDK_SUBSCRIBED' && isOpen) {
        object._released = false;
      }
      rethrow;
    }
  }

  /// Detaches listeners and closes the native core owned by this session.
  ///
  /// Cancel event stream subscriptions when finished. Closed handles are
  /// invalid immediately, even if native shutdown has not yet completed.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _handles.clear();
    await _channel.invokeMethod<void>('close');
  }

  void _requireOpen() {
    if (!isOpen) throw StateError('This Android SDK session is closed.');
  }

  int _valid(AndroidLinphoneObject object) {
    _requireOpen();
    if (!identical(object._session, this)) {
      throw ArgumentError('This object belongs to another SDK session.');
    }
    if (object._released) throw StateError('This SDK object was released.');
    return object._id;
  }

  AndroidLinphoneObject _root(Object? value, String type) {
    final object = _decode(value);
    if (object is! AndroidLinphoneObject || object.type != type) {
      throw FormatException('Invalid Android SDK $type handle.');
    }
    return object;
  }

  Object? _encode(Object? value) {
    if (value is AndroidLinphoneObject) {
      return {'handle': _valid(value), 'type': value.type};
    }
    if (value == null ||
        value is bool ||
        value is num ||
        value is String ||
        value is Uint8List) {
      return value;
    }
    if (value is List<Object?>) {
      return value.map(_encode).toList(growable: false);
    }
    throw ArgumentError(
      'Unsupported Android SDK argument: ${value.runtimeType}.',
    );
  }

  Object? _decode(Object? value) {
    if (value == null ||
        value is bool ||
        value is num ||
        value is String ||
        value is Uint8List) {
      return value;
    }
    if (value is List<Object?>) return List.unmodifiable(value.map(_decode));
    if (value is Map<Object?, Object?>) {
      final id = value['handle'];
      final type = value['type'];
      if (id is int && id > 0 && type is String && type.isNotEmpty) {
        final previous = _handles[id];
        if (previous != null) {
          if (!previous._released && previous.type == type) return previous;
          // An event queued before release may arrive afterwards. Never
          // reanimate that handle or accept its ID with a different type.
          throw const FormatException(
            'Stale or conflicting Android SDK handle.',
          );
        }
        return _handles[id] = AndroidLinphoneObject._(this, id, type);
      }
    }
    throw const FormatException('Invalid value from Android SDK bridge.');
  }
}
