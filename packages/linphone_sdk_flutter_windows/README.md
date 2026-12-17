# Linphone SDK Flutter for Windows

Endorsed Windows x64 desktop implementation of `linphone_sdk_flutter`.
Applications add the main Flutter dependency; do not add this package directly.

## Build requirements

- Windows x64 desktop with the current Flutter Windows and Visual Studio
  C++ desktop toolchain. No ARM64, x86, or UWP build is advertised. The runner
  needs the current x64 Visual C++ Redistributable and Windows Media Foundation
  (install the Media Feature Pack if using a Windows N edition).
- Flutter 3.50 or newer and Dart 3.14 or newer.
- The [official upstream Liblinphone 5.5.49 Windows x64 SDK][artifact].
  Its native binaries are not stored in this package. CMake downloads the pinned
  archive over HTTPS and checks the SHA-256, extracts it into the build cache,
  and copies the needed DLLs, SIP grammars, CA bundle, and other runtime data
  into the runnable app.

For an offline or pre-provisioned build, download the same SDK, check its
SHA-256 against `windows/linphone_sdk.cmake`, and extract it. In PowerShell,
set the location of the extracted SDK before running Flutter:

```powershell
$env:LINPHONE_WINDOWS_SDK_ROOT = 'C:\deps\linphone-sdk\win64'
flutter build windows --target-platform windows-x64
```

The SDK directory must contain `include`, `lib`, `bin`, and `share`. The CMake
variable `LINPHONE_WINDOWS_SDK_DOWNLOAD=OFF` disables the automatic fetch
for users driving CMake directly. Pre-provisioning confers no redistribution rights.

## Calls and microphone

Supports one SIP account and one foreground audio call. Use the default desktop
microphone and speaker. Configure microphone access under Windows'
**Settings > Privacy & security > Microphone**, including **Let desktop apps
access your microphone**. There is no per-call desktop permission prompt;
`requestMicrophonePermission` returning true means no app-level prompt is
needed, not that Windows detected hardware or enabled access.

SIP registration, unregistration and call commands report command acceptance;
the event stream reports native state. Unregistration retains the credential
until the operation settles or the local timeout expires. An expiry does not
emit a fabricated registration success. The native SDK does not store SIP
account configuration in a persistent linphonerc for this plugin. TLS checks
the registrar's certificate and hostname; signalling TLS is not media encryption.

## Windows verification before first release

Build and start the example from a clean Win64 checkout. Run it once from a
different working directory to catch missing CA, SIP grammar and media files.
With two disposable accounts on an isolated SIP test server, check register,
outgoing audio, incoming answer, two-way audio, mute, hang-up, unregister, and
re-register. Check microphone denial and TLS with an untrusted CA. Keep the full
runnable bundle; a copied executable on its own is not supported.

The wrapper uses AGPL-3.0-only. Check the [SDK source and license][source]
and its component notices before redistributing any built app or SDK binary.
This wrapper is unofficial and not affiliated with Belledonne Communications.

[artifact]: https://download.linphone.org/releases/windows/sdk/linphone-sdk-win64-5.5.49.zip
[source]: https://github.com/BelledonneCommunications/linphone-sdk/tree/5.5.49
