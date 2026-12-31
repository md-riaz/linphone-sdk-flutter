# Validation status

This page records what has been tested for the 5.5.49 release candidates and what has not. These
are development checks, not a release certification. Build, runtime,
SIP registration, audio and feature coverage are separate gates. None of the
checks used production SIP services or credentials.

| Target | Build or dependency check | SDK runtime / device check |
|---|---|---|
| Android | Pinned Maven AAR and Java/Dart bridge contracts checked; advanced arm64 smoke APK built and passed 16 KiB ZIP alignment | APK not installed; device Core, permissions, callbacks and two-way audio unverified |
| iOS | 5.5.49 SwiftPM and device/simulator Mach-O exports checked; the rc.6 debug example built unsigned with Xcode 16.4 | Never signed, installed or run; Core, calls and audio unverified |
| Windows x64 | Official ZIP checksum verified; MSVC Flutter example built and bundled | RDP conference statistics show active Opus RTP on two legs and MSWebRTCAEC enabled; physical-device speech and echo outcome unverified |
| macOS | 5.5.49 SwiftPM and both Mach-O architectures checked; the rc.6 debug example built with Xcode 16.4 on Apple silicon and Intel; supported floor 13 | Never run; Core, calls and audio unverified |
| Linux x64 | Standalone non-JNI 5.5.49 built from pinned upstream source for a limited local profile; Flutter x64 debug example built and bundled | Published RC passed isolated SIP Digest registration, incoming/outgoing calls, hangup, unregister and virtual audio via FFI. Flutter managed path also passed with the tested runner workaround; unmodified Flutter 3.50.3 runner aborts on dial. See below. |

## Release candidate 6

`5.5.49-rc.6` adds the recording directory, ended calls, account options, the
incoming call timeout and per-call mute.

- Linux: `verify_plugin.sh` passed twice, with 333 checks each time, against the
  real SDK over loopback with virtual audio. It covers all the additions,
  including mute by audio level through hold, answer and conference merge.
  `verify_local_conference.sh` passed too. Attended transfer was not covered.
- The gain check that failed now and then in release candidate 5 was a test
  error. A gain change in a conference reopens the microphone, and the virtual
  capture is silent for about two seconds; the check measured inside that gap.
- iOS and macOS: the adapter code ran on Linux against the real SDK, with stubs
  for Flutter and AVFoundation. This covered the additions on both.
- Android: fixtures with fake SDK objects cover the additions, also for a call
  that ends while no Flutter engine is attached. The method channel code was only
  compiled. Nothing ran on a device or emulator.
- Windows: the adapter was type-checked and built, but not run. This includes the
  recording path conversion with its 8.3 fallback and the UTF-8 manifest advice.
- A [native build run](https://github.com/md-riaz/linphone-sdk-flutter/actions/runs/52945285021)
  built the debug example for Android arm64, Windows x64, iOS (unsigned), and
  macOS on Apple silicon and Intel from the same code, before the version change.

No phone, Mac, Windows PC, SIP provider, real microphone or speaker was used.

## Release candidate 5

`5.5.49-rc.5` adds managed settings, call details and statistics, several
accounts, and an Android foreground service.

- Linux: `verify_plugin.sh` ran the compiled plugin against the real SDK over
  loopback with virtual audio. It covers settings, playback, ringing, call
  details, the conference microphone and audio summary, several accounts on two
  Digest registrars, and account removal. `verify_local_conference.sh` passed
  again. Attended transfer was not covered.
- The Linux debug example, built without the runner workaround, lists `libgcc_s`
  before the Flutter engine. That app was not used for calls.
- One of these checks, the level heard after changing the microphone gain during
  a conference, failed in three runs during development and in none of 26 repeats
  with extra measurements. The cause was found for release candidate 6.
- iOS and macOS: the adapter code ran on Linux against the real SDK, with stubs
  for Flutter and AVFoundation. This covered accounts on both and the settings on
  macOS.
- Android: fixtures with fake SDK objects cover accounts, the service's decisions
  and the handover between Flutter engines. Three arm64 debug APKs built. The
  service, its notifications, Doze behavior and the boot recipe have never run on
  a device or emulator.
- Windows: the adapter was type-checked and built, but not run. The headers it
  shares with Linux were tested there.
- A [native build run](https://github.com/md-riaz/linphone-sdk-flutter/actions/runs/52888630416)
  built the debug example for Android arm64, Windows x64, iOS (unsigned), and
  macOS on Apple silicon and Intel from the same code, before the version change.

No phone, Mac, Windows PC, SIP provider, real microphone or speaker was used.

## Release candidate 4

`5.5.49-rc.4` changes the native adapters and adds conference APIs.

- Linux: `verify_local_conference.sh` ran four real SDK Cores over loopback with
  virtual audio. It covers leaving, rejoining, membership, mixed recordings,
  statistics, failed merges and which echo canceller each stream starts. The
  debug example built. The example was not used for calls.
- Android: fixtures with fake SDK objects passed and three arm64 debug APKs
  built. None was run on a device.
- Windows: on Windows 10 Pro x64 through RDP, Flutter 3.50.3 / Dart 3.14.3 and
  Visual Studio Community 2026 built the example with MSVC. The official Windows
  SDK archive SHA-256 matched the pin in [provenance](PROVENANCE.md); the bundle
  included its native DLLs, grammar, CA bundle, sounds, WASAPI plugin and the
  AVX2 WebRTC plugin. The executable stayed running when launched from a separate
  working directory.
- Windows RDP conference: redirected `Remote Audio` endpoints were available. A
  conference statistics capture showed the local participant joined with echo
  cancellation `On` using `MSWebRTCAEC`; leg 102 negotiated Opus at 48 kHz and
  reported 3,125 sent / 2,397 received RTP packets, zero lost and late packets,
  0.0% remote loss, 10.5 ms round trip, and nonzero send/receive bitrates.
  This establishes active conference RTP, not subjective two-way speech or
  physical speaker/microphone echo performance. Routes were reported `Unknown`
  over RDP. The capture included a second leg (103), but its complete statistics
  were not recorded.
- iOS and macOS: `ManagedCallControls.swift` type-checked against the SDK's Swift
  wrapper. After the release, the unchanged rc.4 adapters built on GitHub's
  macOS 15 runners with Xcode 16.4 and Flutter 3.50.3: the iOS example unsigned
  and the macOS example on Apple silicon and Intel, all in debug mode. The iOS
  example also built with Xcode 26.6. None was run.
- The same [native build run](https://github.com/md-riaz/linphone-sdk-flutter/actions/runs/52219671282)
  built the Android arm64 and Windows x64 debug examples.

No physical microphone or speaker was used. The Windows RDP conference used a
non-production SIP endpoint; how well echo is removed and whether speech was
heard at either endpoint were not measured.

## Release candidate 3

`5.5.49-rc.3` changes the example app, its documentation and release tooling.
The native adapter code, Dart API and SDK pins are the same as in rc.2. The
example tests use a fake adapter and make no SIP calls. Android arm64 debug
APKs of the softphone, the lab client and the SDK smoke app were built from the
same source before the version change; none was run on a device. The Linux
runner change was not compiled.

## Release candidate 2

`5.5.49-rc.2` changes documentation, package metadata and code formatting only.
Its native adapter code and SDK pins are the same as in rc.1. The SIP and runtime
results on this page come from rc.1 and were not repeated for rc.2. Two Android
arm64 debug APKs, including the SDK smoke app, were built from the same source
before the version change; neither was run on a device.

## Expert SDK verification

- The exact 5.5.49 Android Java catalog and JVM checks cover **2,639**
  operations, **217** callback signatures across **18** listener pairs, and
  an exclusive owner check. The Dart wrappers cover **82** object types and
  **103** enums. The catalog lists the exclusions and their reasons. These
  counts do not prove each operation or listener on a device. The Android
  arm64 APK build included the exact SDK catalog and generated typed API.
- Generated C bindings contain **3,858** lookups, including three BCToolbox
  helpers. Inspected official binaries for the Android C runtime, Windows,
  Apple and the Ubuntu JNI fixture each expose **3,841**. The same 17
  symbols are absent from the inspected vendor artifacts. Inspect
  [the exact native audit](../packages/linphone_sdk_flutter_ffi/tool/NATIVE-EXPORT-GATE.md);
  don't infer optional feature support from symbol lookup alone.
- The native C loader passed version and symbol checks against the official
  Ubuntu JNI ELF without starting a Core. The separate non-JNI Linux build
  passed the real Core smoke test with OpenSSL, SRTP, ALSA/Pulse and vCard
  enabled. The standalone binary exposed the same 3,841 audited symbols.
  Video, AV1, advanced IM, database persistence, LIME, ZRTP and
  optional media components were outside that local profile.
- Flutter tests exercise Java channel encoding, typed handle lifetimes,
  callbacks, catalog/permissions routing and the managed Dart client using
  fixtures. Typed desktop ownership, call states and shutdown use a C fixture.
  A separate public Dart entrypoint test loaded the real standalone Linux SDK.

## Release preparation checks

- On Flutter 3.50.3 / Dart 3.14.3, workspace analysis and 32 local Dart/Flutter
  tests passed. Three optional tests which require an installed official
  native SDK were skipped in this check; the earlier Linux offline SDK
  evidence above remains separate.
- The two CMake fixture checks passed: Windows resources resolve beneath the
  runner bundle, and Linux rejects a same-version JNI library both at
  configure time and before managed Core startup. These are not MSVC or Linux
  example rebuild results for the new code.
- All eight `5.5.49-rc.1` versions are public on pub.dev. Registry checks
  returned HTTP 200 for all eight, and all downloaded archive SHA-256 values
  matched the registry. A clean Flutter consumer with no overrides resolved
  all eight versions and passed app-facing import analysis. On prepublication
  dry-run the known optional homepage/repository advisory was present.

- The SDK pin consistency gate checks version, source commit and artifact
  hashes across adapters and generators. Build-only jobs are prepared, not
  evidence that the candidate was built on Apple or Windows.

## Managed softphone facade candidate

The facade, package docs, and manual softphone example are in place. Workspace
analysis and 36 Dart/Flutter tests passed; three opt-in SDK/runtime tests were
not rerun. Six invalid Dart type cases fail analysis as intended. Static wire
checks cover 20 operations on Dart and all five adapter sources. The CMake
fixture checks still pass.

- Android: strict Java 17 target compilation against the checksum-verified
  official 5.5.49 AAR, Android 36 and Flutter embedding. SDK-interface fixtures
  cover addressed calls, DTMF, local DND and conference rollback/control.
  WAV finalization fixtures passed.
- Linux: native C++ object compiled against exact 5.5.49 and Flutter headers;
  local path, WAV and state fixtures passed.
- Windows: MinGW x64 C++ object compiled against pinned Flutter/SDK headers.
  This is not a full MSVC Flutter build or runtime test.
- iOS and macOS: Swift syntax checked and APIs compared to the exact shared
  SDK wrapper. No Xcode build or device execution was performed for this
  candidate.

These facade preparation checks do not establish hardware audio, transfer,
recording, DND, or mixer behavior on an actual device.

## Published RC: Linux loopback results

- Debian 13 x64, Flutter 3.50.3 / Dart 3.14.3, Liblinphone 5.5.49 standalone
  from the pinned upstream commit, built with a limited audio profile.
- The hosted FFI and managed entry points used a disposable loopback SIP peer.
  Tests checked Digest registration, outgoing and incoming call events, RTP,
  hangup, and unregister. Synthetic tones and virtual devices verified audio,
  not microphone/speaker hardware or production PBX interoperability.
- Stock Flutter 3.50.3 reproduced a managed dial abort. Linking system
  `libgcc_s` before the Flutter engine in the test app's Linux runner let
  the same call flow pass without `LD_PRELOAD`. See
  [Linux troubleshooting](GETTING-STARTED.md#linux-flutter-350x-dial-crash).
  No workaround is applied automatically by the SDK.
- The Linux workaround result is not unmodified-runner or cross-platform
  sign-off. Recheck on a stable Flutter engine with the upstream fix and follow
  the [runtime protocol](RUNTIME-VERIFICATION.md) before stable publication.
