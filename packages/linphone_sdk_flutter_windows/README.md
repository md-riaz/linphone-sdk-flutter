# linphone_sdk_flutter_windows

Windows implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. The adapter has been cross-compiled, but never
built with MSVC or run on Windows. Building, registration, calls and audio on
Windows are unverified.

## Requirements

- Windows x64 desktop. ARM64, x86 and UWP are not supported.
- Flutter 3.50 or newer and the Visual Studio C++ desktop toolchain
- On the target machine: the x64 Visual C++ Redistributable and Windows Media
  Foundation (install the Media Feature Pack on Windows N editions)

## Setup

No configuration is needed for an online build. CMake downloads the
[official Liblinphone 5.5.49 x64 SDK](https://download.linphone.org/releases/windows/sdk/linphone-sdk-win64-5.5.49.zip),
checks its SHA-256 and copies the DLLs, SIP grammars, CA bundle and other
runtime files into the app bundle. Distribute the whole bundle; the executable
does not work on its own.

Releases through `5.5.49-rc.3` do not extract `bctoolbox.lib` from the download,
so CMake stops with "Pinned Liblinphone BCToolbox import library is missing."
Use the offline setup below with those releases.

For an offline build, download the same archive, check it against the SHA-256 in
[`windows/linphone_sdk.cmake`](windows/linphone_sdk.cmake) and extract it. The
directory must contain `include`, `lib`, `bin` and `share`:

```powershell
$env:LINPHONE_WINDOWS_SDK_ROOT = 'C:\deps\linphone-sdk\win64'
flutter build windows
```

If you run CMake directly, `LINPHONE_WINDOWS_SDK_DOWNLOAD=OFF` disables the
download.

### Microphone access

Users control access in Settings > Privacy & security > Microphone, including
"Let desktop apps access your microphone". Windows shows no prompt for desktop
apps, so `requestMicrophonePermission()` always returns `true`. That does not
mean a microphone is present or allowed.

## Features and behavior

The adapter implements and reports every managed capability: `multiCall`,
`recording`, `doNotDisturb`, `conference`, `conferencePresence`,
`conferenceRecording`, `conferenceStatistics`, `audioDevices`, `transfer` and
`multipleAccounts`. It allows several accounts, eight concurrent calls and one
local conference. There is no `foregroundService`, which is Android only.

- The SDK configuration is held in memory, so credentials are not written to a
  configuration file.
- After `unregister()`, the credentials are kept until the SDK reports a result,
  for up to eight seconds. A timeout is not reported as a successful unregister.
- Every call merged into a conference must have a different remote SIP address.
- A conference stays when one remote call is left.
- Standalone calls use the Speex echo canceller. Conferences use WebRTC when the
  processor supports AVX2 and Speex otherwise. The WebRTC plugin is bundled in
  `lib/mediastreamer/plugins-avx2` and loaded only after that check. Do not move
  it to `lib/mediastreamer/plugins`, where the SDK loads it on every processor.
- The SDK checks the registrar's TLS certificate and hostname. TLS protects
  signalling, not media.

There is no video, push or background call delivery.

## Verify on Windows

Build the example from a clean checkout and start it once from a different
working directory, to catch missing runtime files. With two disposable accounts
on a test SIP server, check registration, calls and audio in both directions,
mute, hang-up, unregister and a second registration. Check echo with a real
speaker and microphone in PCMU, PCMA and wideband calls and in a three-party
conference, also without `libmswebrtc.dll` or AVX2. Also check denied
microphone access and an untrusted TLS certificate. The
[runtime test protocol](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/RUNTIME-VERIFICATION.md)
has the full list.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has its own
[license](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt)
and component notices. Supplying the SDK yourself does not change the
redistribution terms. Closed-source apps must resolve licensing for both the
wrapper and Liblinphone. See [third-party notices](THIRD_PARTY_NOTICES.md).
