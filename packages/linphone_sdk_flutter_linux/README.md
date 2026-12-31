# linphone_sdk_flutter_linux

Linux implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. On Debian 13 x64, `5.5.49-rc.1` passed a loopback
SIP test of registration, outgoing and incoming calls, hang-up and unregister,
with virtual audio devices. Real audio hardware, other architectures and
production SIP servers are untested.

> **Flutter 3.50.x:** a managed call aborts on dial with stock Flutter 3.50.3.
> Apply the [runner workaround](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/GETTING-STARTED.md#linux-flutter-350x-dial-crash)
> in your app before testing calls.

## Requirements

- Flutter 3.50 or newer with the
  [Linux desktop toolchain](https://docs.flutter.dev/platform-integration/linux/setup)
- A shared, standalone Liblinphone **5.5.49** installation with headers,
  libraries, media plugins and resources

This package does not download or include Liblinphone. A distribution package of
another version, or the Java/JNI build of the SDK, does not work: the build
rejects JNI libraries, and the adapter checks for 5.5.49 before registering.

## Setup

### Build the native SDK

1. Install the
   [upstream build prerequisites](https://gitlab.linphone.org/BC/public/linphone-sdk/-/blob/5.5.49/README.md):
   CMake 3.22 or newer, Ninja, Git, a C/C++ compiler, Python with Pystache and
   six, NASM on x86, and the development headers for your audio backend. The
   default `full` profile also needs the video and AV1 tools, including Meson
   and Perl.
2. From this package's directory, run the helper. It checks out the pinned
   upstream commit and installs the SDK to the prefix you choose:

   ```sh
   ./tool/build_sdk_linux.sh "$HOME/.local/linphone-sdk/5.5.49"
   ```

   For a smaller audio-only build, set `LINPHONE_SDK_PROFILE=audio` and use a
   separate prefix. Both profiles exclude non-free features and optional GPL
   third-party components. The managed API is audio-only with either profile.

### Run your app

From your app's root directory, not this package:

```sh
export LINPHONE_SDK_ROOT="$HOME/.local/linphone-sdk/5.5.49"
export LD_LIBRARY_PATH="$LINPHONE_SDK_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
flutter run -d linux
```

Some distributions install to `lib64` or `lib/<arch-triplet>`; use the actual
directory. Run `flutter clean` after moving the SDK, to clear cached CMake paths.

### Production runtime

`LINPHONE_SDK_ROOT` is only used at build time, and the plugin does not bundle
the SDK libraries. On each target machine:

- Install the matching Liblinphone 5.5.49 runtime with its dependencies, media
  plugins and resources.
- Make its library directory visible to the dynamic loader. On a managed glibc
  host, register it in `/etc/ld.so.conf.d/` and run `ldconfig`. For a private
  installation, set `LD_LIBRARY_PATH` in the app's launcher.
- In a sandbox such as Flatpak or Snap, make the runtime visible inside it and
  grant audio and network access in the packaging configuration.

Test the installed app through its normal launcher on a clean machine. `ldd` on
`liblinphone_sdk_flutter_linux_plugin.so` can reveal missing linked libraries,
but not missing media plugins or resources.

## Features and behavior

The adapter implements and reports every managed capability: `multiCall`,
`recording`, `doNotDisturb`, `conference`, `conferencePresence`,
`conferenceRecording`, `conferenceStatistics`, `audioDevices`, `transfer` and
`multipleAccounts`. It allows several accounts, eight concurrent calls and one
local conference. There is no `foregroundService`, which is Android only. The
loopback test above did not cover recording, transfer, conference, do not
disturb or device selection.

- Linux has no microphone prompt, so `requestMicrophonePermission()` always
  returns `true`. That does not mean a microphone is present or allowed.
- `setMicrophoneMuted()` applies to the current call, not to every call.
- Stop a call recording before holding the call or changing audio devices. A
  conference recording does not block device changes.
- Calls in one conference need different remote SIP addresses.
- Standalone calls use the Speex echo canceller. Conferences use WebRTC when the
  SDK build includes the `libmswebrtc` media plugin and Speex otherwise.
- A conference stays when one remote call is left. Earlier releases turned that
  call back into a normal call.
- The SDK configuration is held in memory, so credentials are not written to a
  configuration file. Events do not include them.
- After `unregister()`, the local account is dropped after eight seconds if the
  SDK reports no result. `Cleared` is an SDK state, not proof that the server
  acknowledged the request.
- The SDK checks the registrar's TLS certificate and hostname. TLS protects
  signalling, not media.

There is no video, push or background call delivery.

## Raw Core smoke test

From `packages/linphone_sdk_flutter_ffi` in the repository, with the SDK and
loader path configured:

```sh
dart run tool/smoke_public_linux.dart "$LINPHONE_SDK_ROOT/lib/liblinphone.so"
```

It checks the SDK version, rejects JNI builds, then starts, iterates and stops a
Core with networking disabled. It makes no calls and does not test audio.

## Native contract test

Configure a Linux Flutter build with
`-DLINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS=ON` and build the
`linphone_sdk_flutter_linux_contract_test` target. It checks state names and SIP
URI rules without contacting a SIP server.

## Local conference media test

```sh
LINPHONE_SDK_ROOT=<prefix> bash tool/verify_local_conference.sh
```

Run it from this package's directory. It needs a C++ compiler and `pulseaudio`.
Four SDK Cores call each other over loopback with virtual audio devices. The
test checks by tone who hears whom while the host merges, leaves, consults,
rejoins and removes calls, and which voices each closed mixed recording
contains. It also checks that a failed merge keeps the calls connected, and
that statistics are empty until measured and plausible afterwards. For PCMU,
PCMA and Opus it reads from the SDK log which echo canceller each stream
starts, not how well it removes echo. It exercises
`local_conference.h`, which the Windows adapter shares, but no sound card, SIP
provider or network.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has its own
[license](https://gitlab.linphone.org/BC/public/linphone-sdk/-/blob/5.5.49/LICENSE.txt),
and the exact build you ship determines the third-party notices and source
obligations. Closed-source apps must resolve licensing for both the wrapper and
Liblinphone. See [third-party notices](THIRD_PARTY_NOTICES.md).
