import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/android_typed.dart';

const calls = MethodChannel('test/linphone/advanced');
const callbacks = EventChannel('test/linphone/callbacks');
const eventMethods = MethodChannel('test/linphone/callbacks');

Map<String, Object?> handle(int id, String type) => {
  'handle': id,
  'type': type,
};

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<MethodCall> requests;
  Object? openResult;
  Object? operationResult;
  Completer<void>? pendingClose;

  setUp(() {
    requests = [];
    pendingClose = null;
    openResult = {'core': handle(1, 'Core'), 'factory': handle(2, 'Factory')};
    operationResult = null;
    messenger.setMockMethodCallHandler(calls, (call) async {
      requests.add(call);
      return switch (call.method) {
        'open' => openResult,
        'describe' => {
          'sdkVersion': '5.5.49',
          'operations': {
            'Core': ['Core#getVersion()Ljava/lang/String;'],
          },
          'callbacks': {
            'Core': ['CoreListener#fixture()V'],
          },
        },
        'invoke' => operationResult,
        'subscribe' => 7,
        'requestMicrophonePermission' => true,
        'requestCameraPermission' => false,
        'close' => await pendingClose?.future,
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(calls, null);
    messenger.setMockMethodCallHandler(eventMethods, null);
  });

  test(
    'pinned JVM operation, typed return handles and nested arguments',
    () async {
      final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
      expect(sdk.core.type, 'Core');
      expect(sdk.factory.type, 'Factory');
      operationResult = handle(3, 'Address');
      final address = await sdk.invoke(
        sdk.factory,
        'Factory#createAddress(Ljava/lang/String;)Lorg/linphone/core/Address;',
        ['sip:100@example.test'],
      ) as AndroidLinphoneObject;
      expect(address.type, 'Address');
      operationResult = [
        handle(3, 'Address'),
        null,
        Uint8List.fromList([3, 4]),
      ];
      final returned = await sdk.invoke(sdk.core, 'Core#fixture()V', [
        [address, null, false],
      ]) as List<Object?>;
      expect(returned, [
        same(address),
        null,
        [3, 4],
      ]);
      expect(requests.last.arguments, {
        'target': 1,
        'operation': 'Core#fixture()V',
        'arguments': [
          [handle(3, 'Address'), null, false],
        ],
      });
      await sdk.close();
    },
  );

  test('rejects foreign, released, reserved and fabricated handles', () async {
    final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
    final other = await AndroidLinphoneSession.connect(calls, callbacks);
    await expectLater(sdk.invoke(other.core, 'foreign'), throwsArgumentError);
    await expectLater(
      sdk.invoke(sdk.core, 'spoof', [handle(3, 'Call')]),
      throwsArgumentError,
    );
    await expectLater(sdk.release(sdk.core), throwsArgumentError);
    operationResult = handle(3, 'Call');
    final call = await sdk.invoke(sdk.core, 'get') as AndroidLinphoneObject;
    await sdk.release(call);
    expect(call.isValid, isFalse);
    await expectLater(sdk.invoke(call, 'stale'), throwsStateError);
    await expectLater(
      sdk.invoke(sdk.core, 'stale result'),
      throwsFormatException,
    );
    await sdk.close();
    await other.close();
  });

  test('catalog is readable without creating a core', () async {
    final catalog = await AndroidLinphoneCatalog.read(calls);
    expect(catalog.sdkVersion, '5.5.49');
    expect(catalog.operations['Core'], ['Core#getVersion()Ljava/lang/String;']);
    expect(catalog.callbacks['Core'], ['CoreListener#fixture()V']);
    expect(requests.map((request) => request.method), ['describe']);
    expect(catalog.operations.clear, throwsUnsupportedError);
  });

  test('requests Android permissions through the advanced channel', () async {
    final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
    expect(await sdk.requestMicrophonePermission(), isTrue);
    expect(await sdk.requestCameraPermission(), isFalse);
    expect(requests.map((request) => request.method), [
      'open',
      'requestMicrophonePermission',
      'requestCameraPermission',
    ]);
    await sdk.close();
    await expectLater(sdk.requestMicrophonePermission(), throwsStateError);
  });

  test(
    'generated typed methods invoke actual pinned Java descriptors',
    () async {
      final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
      operationResult = '5.5.49';
      expect(await sdk.javaCore.getVersion(), '5.5.49');
      expect(requests.last.arguments, {
        'target': 1,
        'operation': 'Core#getVersion()Ljava/lang/String;',
        'arguments': [],
      });
      operationResult = 'On';
      expect(await sdk.javaCore.getGlobalState(), AndroidSdkGlobalState.On);
      expect(requests.last.arguments, {
        'target': 1,
        'operation': 'Core#getGlobalState()Lorg/linphone/core/GlobalState;',
        'arguments': [],
      });
      operationResult = handle(33, 'Address');
      final address = await sdk.javaFactory.createAddress(
        'sip:demo@example.test',
      );
      expect(address, isA<AndroidSdkAddress>());
      operationResult = 'sip:demo@example.test';
      expect(await address!.asStringUriOnly(), 'sip:demo@example.test');
      expect(requests.last.arguments, {
        'target': 33,
        'operation': 'Address#asStringUriOnly()Ljava/lang/String;',
        'arguments': [],
      });
      await address.disposeHandle();
      await sdk.close();
    },
  );

  test(
    'close invalidates all handles and only issues one native close',
    () async {
      final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
      pendingClose = Completer<void>();
      final first = sdk.close();
      expect(sdk.close(), same(first));
      expect(sdk.core.isValid, isFalse);
      await expectLater(sdk.invoke(sdk.core, 'after close'), throwsStateError);
      pendingClose!.complete();
      await first;
      expect(requests.where((call) => call.method == 'close'), hasLength(1));
    },
  );

  test('protocol failure closes an already accepted native session', () async {
    openResult = {'core': handle(1, 'Core'), 'factory': handle(2, 'Other')};
    await expectLater(
      AndroidLinphoneSession.connect(calls, callbacks),
      throwsFormatException,
    );
    expect(requests.map((call) => call.method), ['open', 'close']);
  });

  test(
    'decodes callback handles and forwards subscription lifecycle',
    () async {
      messenger.setMockMethodCallHandler(eventMethods, (_) async => null);
      final sdk = await AndroidLinphoneSession.connect(calls, callbacks);
      final callback = Completer<AndroidLinphoneEvent>();
      final listen = sdk.events.listen(callback.complete);
      final id = await sdk.subscribe(sdk.core);
      expect(id, 7);
      await messenger.handlePlatformMessage(
        callbacks.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'subscription': id,
          'method': 'CoreListener#onCallStateChanged',
          'arguments': [handle(1, 'Core'), handle(3, 'Call'), 'Connected'],
        }),
        (_) {},
      );
      final received = await callback.future;
      expect(received.subscription, id);
      expect(received.method, 'CoreListener#onCallStateChanged');
      expect(received.arguments.first, same(sdk.core));
      expect((received.arguments[1]! as AndroidLinphoneObject).type, 'Call');
      await sdk.unsubscribe(id);
      expect(requests.last.arguments, {'subscription': id});
      await listen.cancel();
      await sdk.close();
    },
  );
}
