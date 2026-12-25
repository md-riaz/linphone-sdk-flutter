import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show LinphonePlatform, MethodChannelLinphone;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.managed/methods');
  const events = EventChannel('linphone.managed/events');
  const eventControl = MethodChannel('linphone.managed/events');
  const sip = LinphoneSdk();
  const first = SipCallId('c1');
  const second = SipCallId('c2');
  const mixer = SipConferenceId('m1');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final commands = <MethodCall>[];
  final path = SipRecordingPath('/tmp/local-test.wav');

  setUp(() {
    final previous = LinphonePlatform.instance;
    LinphonePlatform.instance = MethodChannelLinphone(
      methods: methods,
      nativeEvents: events,
    );
    commands.clear();
    messenger.setMockMethodCallHandler(methods, (call) async {
      commands.add(call);
      return switch (call.method) {
        'getManagedCapabilities' => [
          'multiCall',
          'conference',
          'conferencePresence',
          'conferenceRecording',
          'conferenceStatistics',
          'futureVendorOnly',
        ],
        'dialCall' => first.value,
        'createConference' => mixer.value,
        'getCalls' => [
          {
            'id': first.value,
            'direction': 'outgoing',
            'state': 'StreamsRunning',
            'remoteUri': 'sip:101@example.test',
            'remoteDisplayName': 'Lab peer',
            'conferenceId': mixer.value,
          },
        ],
        'getAudioDevices' => [
          {'id': 'usb', 'name': 'USB', 'canRecord': true, 'canPlay': true},
        ],
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(eventControl, (_) async => null);
    addTearDown(() {
      LinphonePlatform.instance = previous;
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(eventControl, null);
    });
  });

  test('typed IDs and values map to one stable native contract', () async {
    expect(await sip.getManagedCapabilities(), {
      SipCapability.multiCall,
      SipCapability.conference,
      SipCapability.conferencePresence,
      SipCapability.conferenceRecording,
      SipCapability.conferenceStatistics,
    });
    expect(
      await sip.dialCall(
        Uri.parse('sip:101@example.test'),
        recordFilePath: path,
      ),
      first,
    );
    await sip.answerCall(second);
    await sip.rejectCall(second);
    await sip.holdCall(first);
    await sip.resumeCall(first);
    await sip.sendDtmf(first, SipDtmfTone.star);
    await sip.transferCall(first, Uri.parse('sips:103@example.test'));
    await sip.transferCallToCall(first, second);
    await sip.setDoNotDisturb(true);
    await sip.startRecording(first, path);
    await sip.stopRecording(first);
    expect(await sip.createConference([first, second]), mixer);
    await sip.addConferenceCall(mixer, second);
    await sip.removeConferenceCall(mixer, first);
    await sip.endConference(mixer);
    await sip.leaveConference(mixer);
    await sip.rejoinConference(mixer);
    expect(await sip.getConference(), isNull);
    await sip.startConferenceRecording(mixer, path);
    await sip.stopConferenceRecording(mixer);
    await sip.hangUpCall(first);
    await sip.setAudioDevices(outputId: const SipAudioDeviceId('usb'));
    expect(commands.map((entry) => [entry.method, entry.arguments]), [
      ['getManagedCapabilities', null],
      [
        'dialCall',
        {
          'uri': 'sip:101@example.test',
          'recordFilePath': '/tmp/local-test.wav',
        },
      ],
      [
        'answerCall',
        {'callId': 'c2'},
      ],
      [
        'rejectCall',
        {'callId': 'c2'},
      ],
      [
        'holdCall',
        {'callId': 'c1'},
      ],
      [
        'resumeCall',
        {'callId': 'c1'},
      ],
      [
        'sendDtmf',
        {'callId': 'c1', 'tone': '*'},
      ],
      [
        'transferCall',
        {'callId': 'c1', 'uri': 'sips:103@example.test'},
      ],
      [
        'transferCallToCall',
        {'callId': 'c1', 'targetCallId': 'c2'},
      ],
      [
        'setDoNotDisturb',
        {'enabled': true},
      ],
      [
        'startRecording',
        {'callId': 'c1', 'filePath': '/tmp/local-test.wav'},
      ],
      [
        'stopRecording',
        {'callId': 'c1'},
      ],
      [
        'createConference',
        {
          'callIds': ['c1', 'c2'],
        },
      ],
      [
        'addConferenceCall',
        {'conferenceId': 'm1', 'callId': 'c2'},
      ],
      [
        'removeConferenceCall',
        {'conferenceId': 'm1', 'callId': 'c1'},
      ],
      [
        'endConference',
        {'conferenceId': 'm1'},
      ],
      [
        'leaveConference',
        {'conferenceId': 'm1'},
      ],
      [
        'rejoinConference',
        {'conferenceId': 'm1'},
      ],
      ['getConference', null],
      [
        'startConferenceRecording',
        {'conferenceId': 'm1', 'filePath': '/tmp/local-test.wav'},
      ],
      [
        'stopConferenceRecording',
        {'conferenceId': 'm1'},
      ],
      [
        'hangUpCall',
        {'callId': 'c1'},
      ],
      [
        'setAudioDevices',
        {'outputId': 'usb'},
      ],
    ]);
  });

  test(
    'typed snapshots and events preserve stable IDs and caller identity',
    () async {
      final call = (await sip.getCalls()).single;
      expect(call.id, first);
      expect(call.phase, SipCallPhase.mediaRunning);
      expect(call.direction, SipCallDirection.outgoing);
      expect(call.remoteUri, Uri.parse('sip:101@example.test'));
      expect(call.remoteDisplayName, 'Lab peer');
      expect(call.conferenceId, mixer);
      final device = (await sip.getAudioDevices()).single;
      expect(device.id, const SipAudioDeviceId('usb'));
      expect(device.canPlay, isTrue);

      final event = sip.events.first;
      await Future<void>.delayed(Duration.zero);
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'kind': 'call',
          'state': 'FutureNativeState',
          'callId': 'c1',
          'conferenceId': 'm1',
          'remoteUri': 'sip:101@example.test',
        }),
        (_) {},
      );
      final received = await event;
      expect(received.state, 'FutureNativeState');
      expect(received.callPhase, SipCallPhase.unknown);
      expect(received.callId, first);
      expect(received.conferenceId, mixer);
      expect(received.remoteUri, call.remoteUri);
    },
  );

  const snapshot = <String, Object?>{
    'id': 'm1',
    'state': 'Created',
    'joined': false,
    'callIds': ['c1', 'c2'],
  };
  final malformedSnapshots = <Object>[
    'm1',
    {...snapshot, 'id': ''},
    {...snapshot, 'state': null},
    {...snapshot, 'joined': 1},
    {...snapshot}..remove('callIds'),
    {
      ...snapshot,
      'callIds': ['c1', ''],
    },
  ];

  Future<void> sendConferenceEvent([Object? conference]) async {
    await Future<void>.delayed(Duration.zero);
    await messenger.handlePlatformMessage(
      events.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'kind': 'conference',
        'state': 'Created',
        'conferenceId': 'm1',
        'conference': ?conference,
      }),
      (_) {},
    );
  }

  test('getConference decodes a read-only membership snapshot', () async {
    messenger.setMockMethodCallHandler(methods, (_) async => snapshot);
    final conference = (await sip.getConference())!;
    expect(conference.id, mixer);
    expect(conference.state, 'Created');
    expect(conference.phase, SipConferencePhase.active);
    expect(conference.joined, isFalse);
    expect(conference.callIds, [first, second]);
    expect(() => conference.callIds.add(first), throwsUnsupportedError);
  });

  test('conference events carry the membership snapshot', () async {
    final event = sip.events.first;
    await sendConferenceEvent(snapshot);
    final received = await event;
    expect(received.kind, SipEventKind.conference);
    expect(received.conferenceId, mixer);
    expect(received.conference?.id, mixer);
    expect(received.conference?.joined, isFalse);
    expect(received.conference?.callIds, [first, second]);
  });

  test('conference events from older adapters have no snapshot', () async {
    final event = sip.events.first;
    await sendConferenceEvent();
    final received = await event;
    expect(received.conferencePhase, SipConferencePhase.active);
    expect(received.conference, isNull);
  });

  test('malformed conference snapshots are format errors', () async {
    for (final malformed in malformedSnapshots) {
      messenger.setMockMethodCallHandler(methods, (_) async => malformed);
      await expectLater(
        sip.getConference(),
        throwsFormatException,
        reason: '$malformed',
      );
    }
    final event = sip.events.first;
    final expectation = expectLater(event, throwsFormatException);
    await sendConferenceEvent(malformedSnapshots.last);
    await expectation;
  });

  test('conference recording events carry only the conference ID', () async {
    final received = sip.events.take(3).toList();
    await Future<void>.delayed(Duration.zero);
    for (final state in ['Started', 'Stopped', 'Failed']) {
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'kind': 'recording',
          'state': state,
          'conferenceId': 'm1',
        }),
        (_) {},
      );
    }
    final recorded = await received;
    expect(recorded.map((event) => event.recordingPhase), [
      SipRecordingPhase.started,
      SipRecordingPhase.stopped,
      SipRecordingPhase.failed,
    ]);
    for (final event in recorded) {
      expect(event.kind, SipEventKind.recording);
      expect(event.conferenceId, mixer);
      expect(event.callId, isNull);
      expect(event.conferencePhase, isNull);
    }
  });

  test('native conference recording errors reach the caller', () async {
    messenger.setMockMethodCallHandler(methods, (_) async {
      throw PlatformException(code: 'RECORDING_ACTIVE');
    });
    final active = throwsA(
      isA<PlatformException>().having(
        (error) => error.code,
        'code',
        'RECORDING_ACTIVE',
      ),
    );
    await expectLater(sip.startConferenceRecording(mixer, path), active);
    await expectLater(sip.stopConferenceRecording(mixer), active);
  });

  const statistics = <String, Object?>{
    'conferenceId': 'm1',
    'joined': true,
    'echoCancellationEnabled': false,
    'legs': <Object?>[],
  };
  const fullLeg = <String, Object?>{
    'callId': 'c1',
    'codec': 'opus',
    'clockRateHz': 48000,
    'packetsSent': 500,
    'packetsReceived': 490,
    'packetsLost': -1,
    'packetsLate': 2,
    'lossPercent': 1.5,
    'latePercent': 0.5,
    'remoteLossPercent': 2,
    'roundTripMs': 42.5,
    'jitterBufferMs': 60,
    'receiveKbps': 31.5,
    'sendKbps': 32,
  };
  List<Object?> measured(SipCallStatistics leg) => [
    leg.codec,
    leg.clockRateHz,
    leg.packetsSent,
    leg.packetsReceived,
    leg.packetsLost,
    leg.packetsLate,
    leg.lossPercent,
    leg.latePercent,
    leg.remoteLossPercent,
    leg.roundTripMs,
    leg.jitterBufferMs,
    leg.receiveKbps,
    leg.sendKbps,
  ];
  Future<SipConferenceStatistics> statisticsOf(Object? reply) {
    messenger.setMockMethodCallHandler(methods, (call) async {
      commands.add(call);
      return reply;
    });
    return sip.getConferenceStatistics(mixer);
  }

  test('conference statistics decode every field', () async {
    final result = await statisticsOf({
      ...statistics,
      'echoCancellerFilter': 'MSWebRTCAEC',
      'inputRoute': 'Bluetooth',
      'outputRoute': 'Speaker',
      'legs': [fullLeg],
    });
    expect(commands.single.method, 'getConferenceStatistics');
    expect(commands.single.arguments, {'conferenceId': 'm1'});
    expect(result.conferenceId, mixer);
    expect(result.joined, isTrue);
    expect(result.echoCancellationEnabled, isFalse);
    expect(result.echoCancellerFilter, 'MSWebRTCAEC');
    expect(result.inputRoute, 'Bluetooth');
    expect(result.outputRoute, 'Speaker');
    expect(result.legs.single.callId, first);
    expect(measured(result.legs.single), [
      'opus',
      48000,
      500,
      490,
      -1,
      2,
      1.5,
      0.5,
      2.0,
      42.5,
      60.0,
      31.5,
      32.0,
    ]);
    expect(() => result.legs.clear(), throwsUnsupportedError);
  });

  test('unmeasured statistics stay null and zero stays zero', () async {
    final result = await statisticsOf({
      ...statistics,
      'legs': [
        {'callId': 'c1'},
        {for (final key in fullLeg.keys) key: null, 'callId': 'c2'},
        {'callId': 'c3', 'packetsSent': 0, 'lossPercent': 0},
      ],
    });
    expect(result.echoCancellerFilter, isNull);
    expect(result.inputRoute, isNull);
    expect(result.outputRoute, isNull);
    expect(measured(result.legs[0]), everyElement(isNull));
    expect(measured(result.legs[1]), everyElement(isNull));
    expect(result.legs[2].packetsSent, 0);
    expect(result.legs[2].lossPercent, 0.0);
    expect(result.legs[2].packetsReceived, isNull);
  });

  test('malformed statistics are format errors', () async {
    for (final malformed in <Object?>[
      null,
      'm1',
      {...statistics, 'conferenceId': ''},
      {...statistics, 'joined': 1},
      {...statistics}..remove('echoCancellationEnabled'),
      {...statistics, 'outputRoute': 3},
      {...statistics}..remove('legs'),
      {
        ...statistics,
        'legs': [<String, Object?>{}],
      },
      for (final entry in <String, Object>{
        'codec': 8,
        'packetsSent': 1.5,
        'roundTripMs': '42',
      }.entries)
        {
          ...statistics,
          'legs': [
            {...fullLeg, entry.key: entry.value},
          ],
        },
    ]) {
      await expectLater(
        statisticsOf(malformed),
        throwsFormatException,
        reason: '$malformed',
      );
    }
  });

  test('native statistics errors reach the caller', () async {
    messenger.setMockMethodCallHandler(methods, (_) async {
      throw PlatformException(code: 'CONFERENCE_NOT_FOUND');
    });
    await expectLater(
      sip.getConferenceStatistics(mixer),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'CONFERENCE_NOT_FOUND',
        ),
      ),
    );
  });

  test('incoming early media remains an actionable incoming phase', () {
    const event = SipEvent(
      SipEventKind.call,
      'IncomingEarlyMedia',
      callId: first,
    );
    expect(event.callPhase, SipCallPhase.incoming);
    expect(event.callId, first);
  });

  test(
    'invalid input is rejected before crossing the method channel',
    () async {
      expect(() => SipRecordingPath('not-absolute.wav'), throwsArgumentError);
      await expectLater(
        sip.createConference([first, first]),
        throwsArgumentError,
      );
      await expectLater(
        sip.dialCall(Uri.parse('https://example.test')),
        throwsArgumentError,
      );
      await expectLater(
        sip.transferCallToCall(first, first),
        throwsArgumentError,
      );
      await expectLater(sip.setAudioDevices(), throwsArgumentError);
      const blank = SipConferenceId('  ');
      await expectLater(sip.leaveConference(blank), throwsArgumentError);
      await expectLater(sip.rejoinConference(blank), throwsArgumentError);
      await expectLater(
        sip.getConferenceStatistics(blank),
        throwsArgumentError,
      );
      await expectLater(
        sip.startConferenceRecording(blank, path),
        throwsArgumentError,
      );
      await expectLater(
        sip.stopConferenceRecording(blank),
        throwsArgumentError,
      );
      expect(commands, isEmpty);
    },
  );

  test(
    'older adapters report unsupported groups, not simulated success',
    () async {
      messenger.setMockMethodCallHandler(methods, null);
      expect(await sip.getManagedCapabilities(), isEmpty);
      await expectLater(
        sip.createConference([first, second]),
        throwsA(isA<MissingPluginException>()),
      );
      await expectLater(
        sip.getConference(),
        throwsA(isA<MissingPluginException>()),
      );
      await expectLater(
        sip.startConferenceRecording(mixer, path),
        throwsA(isA<MissingPluginException>()),
      );
      await expectLater(
        sip.stopConferenceRecording(mixer),
        throwsA(isA<MissingPluginException>()),
      );
      await expectLater(
        sip.getConferenceStatistics(mixer),
        throwsA(isA<MissingPluginException>()),
      );
    },
  );
}
