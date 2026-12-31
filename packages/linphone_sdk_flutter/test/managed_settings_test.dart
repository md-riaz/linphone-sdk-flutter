import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show LinphonePlatform, MethodChannelLinphone;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('linphone.settings/methods');
  const events = EventChannel('linphone.settings/events');
  const eventControl = MethodChannel('linphone.settings/events');
  const sip = LinphoneSdk();
  const call = SipCallId('c1');
  const mixer = SipConferenceId('m1');
  const opus = SipAudioCodecId('opus/48000/2');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final commands = <MethodCall>[];
  final replies = <String, Object?>{};

  setUp(() {
    final previous = LinphonePlatform.instance;
    LinphonePlatform.instance = MethodChannelLinphone(
      methods: methods,
      nativeEvents: events,
    );
    commands.clear();
    replies.clear();
    messenger.setMockMethodCallHandler(methods, (command) async {
      commands.add(command);
      return replies[command.method];
    });
    messenger.setMockMethodCallHandler(eventControl, (_) async => null);
    addTearDown(() {
      LinphonePlatform.instance = previous;
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(eventControl, null);
    });
  });

  test('settings send stable wire arguments', () async {
    await sip.rejectCall(call, reason: SipRejectReason.busy);
    await sip.setAudioCodecs([opus]);
    await sip.setNatPolicy(stunServer: 'stun.example.test:3478');
    await sip.setNatPolicy(iceEnabled: true);
    await sip.setMicrophoneGain(-1.5);
    await sip.setRingtone('/tmp/ring.wav');
    await sip.setRingtone(null);
    await sip.setRingerDevice(const SipAudioDeviceId('usb'));
    await sip.setConferenceMicrophoneMuted(mixer, true);
    await sip.startPlayback(
      r'C:\calls\a.wav',
      start: const Duration(seconds: 1),
      end: const Duration(seconds: 2),
    );
    await sip.startPlayback('/tmp/a.wav');
    await sip.stopPlayback();
    await sip.setUserAgent('LabPhone', '1.0+2');
    await sip.refreshRegistration();
    expect(commands.map((entry) => [entry.method, entry.arguments]), [
      [
        'rejectCall',
        {'callId': 'c1', 'reason': 'busy'},
      ],
      [
        'setAudioCodecs',
        {
          'codecIds': ['opus/48000/2'],
        },
      ],
      [
        'setNatPolicy',
        {'stunServer': 'stun.example.test:3478', 'iceEnabled': false},
      ],
      [
        'setNatPolicy',
        {'iceEnabled': true},
      ],
      [
        'setMicrophoneGain',
        {'decibels': -1.5},
      ],
      [
        'setRingtone',
        {'filePath': '/tmp/ring.wav'},
      ],
      ['setRingtone', <String, Object?>{}],
      [
        'setRingerDevice',
        {'deviceId': 'usb'},
      ],
      [
        'setConferenceMicrophoneMuted',
        {'conferenceId': 'm1', 'muted': true},
      ],
      [
        'startPlayback',
        {'filePath': r'C:\calls\a.wav', 'startMs': 1000, 'endMs': 2000},
      ],
      [
        'startPlayback',
        {'filePath': '/tmp/a.wav'},
      ],
      ['stopPlayback', null],
      [
        'setUserAgent',
        {'name': 'LabPhone', 'version': '1.0+2'},
      ],
      ['refreshRegistration', null],
    ]);
  });

  test('invalid settings never reach the native adapter', () async {
    for (final invalid in <Future<void> Function()>[
      () => sip.setAudioCodecs([]),
      () => sip.setAudioCodecs([opus, opus]),
      () => sip.setNatPolicy(stunServer: 'stun:host; other'),
      () => sip.setMicrophoneGain(double.nan),
      () => sip.setRingtone('ring.wav'),
      () => sip.startPlayback('/tmp/a.mp3'),
      () => sip.startPlayback(
        '/tmp/a.wav',
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 2),
      ),
      () => sip.startPlayback('/tmp/a.wav', start: const Duration(seconds: -1)),
      () => sip.setUserAgent('Lab Phone', '1.0'),
      () => sip.setUserAgent('LabPhone', '1.0\r\nX-Header: 1'),
      () => sip.setConferenceMicrophoneMuted(const SipConferenceId(''), true),
    ]) {
      await expectLater(invalid(), throwsArgumentError);
    }
    expect(commands, isEmpty);
  });

  test('reads codecs, call statistics and playback state', () async {
    replies['getAudioCodecs'] = [
      {
        'id': 'opus/48000/2',
        'name': 'opus',
        'clockRateHz': 48000,
        'channels': 2,
        'enabled': true,
      },
    ];
    replies['getCallStatistics'] = {'callId': 'c1', 'roundTripMs': 12};
    replies['isPlaybackActive'] = true;
    final codec = (await sip.getAudioCodecs()).single;
    expect(codec.id, opus);
    expect(
      [codec.name, codec.clockRateHz, codec.channels, codec.enabled],
      ['opus', 48000, 2, true],
    );
    final statistics = await sip.getCallStatistics(call);
    expect(statistics.roundTripMs, 12.0);
    expect(statistics.lossPercent, isNull);
    expect(await sip.isPlaybackActive(), isTrue);
  });

  test('conference summary keeps unmeasured values null', () async {
    expect(await sip.getConferenceAudioSummary(), isNull);
    replies['getConferenceAudioSummary'] = {
      'conferenceId': 'm1',
      'durationMs': 61000,
      'legCount': 3,
      'worstLossPercent': 2.5,
      'mixerCuts': 0,
    };
    final summary = (await sip.getConferenceAudioSummary())!;
    expect(summary.conferenceId, mixer);
    expect(summary.duration, const Duration(seconds: 61));
    expect(summary.legCount, 3);
    expect(summary.worstLossPercent, 2.5);
    expect(summary.mixerCuts, 0);
    expect(summary.worstRoundTripMs, isNull);
    expect(summary.jitterBufferResets, isNull);
  });

  test('events carry call details, SIP results and device changes', () async {
    final received = <SipEvent>[];
    final subscription = sip.events.listen(received.add);
    addTearDown(subscription.cancel);
    for (final event in <Map<String, Object?>>[
      {
        'kind': 'registration',
        'state': 'Failed',
        'result': {
          'sipCode': 403,
          'reason': 'Forbidden',
          'retryAfterSeconds': 30,
        },
      },
      {
        'kind': 'call',
        'state': 'End',
        'callId': 'c1',
        'details': {
          'remoteHeld': false,
          'transferState': 'Connected',
          'outcome': 'DeclinedElsewhere',
          'result': {'sipCode': 603, 'reason': 'Declined'},
          'outputDeviceId': 'usb',
        },
      },
      {'kind': 'call', 'state': 'Connected', 'callId': 'c1'},
      {'kind': 'audioDevices', 'state': 'Changed'},
    ]) {
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (_) {},
      );
    }
    await pumpEventQueue();
    expect(received[0].result?.sipCode, 403);
    expect(received[0].result?.reason, 'Forbidden');
    expect(received[0].result?.retryAfter, const Duration(seconds: 30));
    expect(received[0].details, isNull);
    final details = received[1].details!;
    expect(details.remoteHeld, isFalse);
    expect(details.transferState, 'Connected');
    expect(details.outcome, SipCallOutcome.declinedElsewhere);
    expect(details.result?.sipCode, 603);
    expect(details.outputDeviceId, const SipAudioDeviceId('usb'));
    expect(details.inputDeviceId, isNull);
    expect(received[2].details, isNull);
    expect(received[3].kind, SipEventKind.audioDevices);
  });

  test('snapshots of older adapters keep new fields null', () async {
    replies['getCalls'] = [
      {'id': 'c1', 'state': 'StreamsRunning', 'direction': 'incoming'},
    ];
    replies['getConference'] = {
      'id': 'm1',
      'state': 'Created',
      'joined': true,
      'callIds': ['c1'],
    };
    expect((await sip.getCalls()).single.details, isNull);
    expect((await sip.getConference())!.microphoneMuted, isNull);
  });
}
