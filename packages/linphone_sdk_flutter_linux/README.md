# Linphone SDK Flutter for Linux

Linux implementation of the unofficial federated `linphone_sdk_flutter` plugin.
Add the app-facing package to your Flutter app; the Linux package registers
automatically. It uses one foreground SIP account and one audio call at a time.
It does not implement video, push, background delivery, or call recording.

## Install the native SDK

This build expects a shared Liblinphone **5.5.49** development installation
including the headers, transitive libraries, media plugins, and runtime
resources. A distribution-provided package with a
different version or a Java/JNI SDK JAR is not a standalone replacement. This
SDK's CMake metadata reports the 5.5.0 base ABI; the build consumes the
installed headers and shared libraries directly and checks for runtime 5.5.49
before registration. The Flutter package does not download,
include or redistribute native binaries.

1. Install Flutter 3.50+ with the
   [Linux desktop toolchain](https://docs.flutter.dev/platform-integration/linux/setup).
2. Install the [upstream Linux SDK build prerequisites](https://gitlab.linphone.org/BC/public/linphone-sdk/-/blob/5.5.49/README.md).
   These include CMake 3.22+, Ninja, Git, a C/C++ compiler, Python (with
   Pystache and six), NASM for x86, and desktop audio development headers for
   the selected backend. The default full profile also needs the upstream
   video/AV1 toolchain (including Meson and Perl). Check the tagged upstream
   CI build environment for the complete system dependency list.
3. From the Linux package directory, run the helper in a disposable build
   directory. It verifies the upstream Git tag's commit, initializes exact
   submodule revisions, and installs the shared SDK without its Java/JNI
   wrapper to the prefix you choose. The default `full` profile keeps native
   video and AV1 enabled; the Flutter convenience adapter still provides
   foreground audio only. The raw FFI API can call enabled SDK features.
   For a smaller audio-only SDK build set `LINPHONE_SDK_PROFILE=audio` and
   use a separate install prefix. Both profiles exclude non-free features and
   optional GPL third-party components:

   ```sh
   ./tool/build_sdk_linux.sh "$HOME/.local/linphone-sdk/5.5.49"
   export LINPHONE_SDK_ROOT="$HOME/.local/linphone-sdk/5.5.49"
   ```

4. Return to your Flutter application's root (the directory containing your
   app's `pubspec.yaml` and `linux/` runner), not this plugin package. Keep
   `LINPHONE_SDK_ROOT` exported in the same shell. For local testing with the
   SDK's default `lib` directory:

   ```sh
   cd /path/to/your/flutter-app
   export LD_LIBRARY_PATH="$LINPHONE_SDK_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
   flutter run -d linux
   ```

   Some distributions install into `lib64` or `lib/<arch-triplet>`; use the
   actual install directory. After changing the SDK location, use
   `flutter clean` to clear any cached CMake package location.

### Production runtime for 5.5.49-rc.1

`LINPHONE_SDK_ROOT` is a CMake build-time hint. The `LD_LIBRARY_PATH` export
above applies to the development shell and its child processes. The plugin
links to the external SDK but does not bundle its libraries. Install the
matching Liblinphone 5.5.49 runtime on the target, including its shared-library
dependencies, media plugins, and resources.

Make the actual SDK library directory visible to the deployed app's dynamic
loader. On a managed glibc host, register the directory via
`/etc/ld.so.conf.d/` and run `ldconfig`. For an app-specific installation, set
`LD_LIBRARY_PATH` in the production launcher, not in a developer's shell
profile. If the app is sandboxed, the runtime and its library path must be
visible inside the sandbox.

Test the installed app through its normal launcher on a clean target. For a
trusted build, `ldd` on `liblinphone_sdk_flutter_linux_plugin.so` under the same
runtime configuration can flag missing linked libraries; it does not check
media plugins or resources loaded later.

The app's audio server and desktop session control device access.
`requestMicrophonePermission()` reports that this native desktop plugin has no
runtime prompt. It is not a test of hardware availability or of Flatpak/Snap
permissions. A sandboxed host app must request/grant audio and network access
through its own packaging configuration.

Registration and calls are asynchronous; wait for actual events such as `Ok`,
`IncomingReceived`, `StreamsRunning`, and `End`. Unregister asks the SDK to
clear the registration; `Cleared` is an SDK event, not a guaranteed network
acknowledgment. If no terminal event arrives, the local account is dropped after
eight seconds. `shutdown()` tears down the SDK and clears the local session.
Credentials are kept in the SDK's in-memory config and are not logged or included
in plugin events. For TLS, point the account at a registrar with a valid server
certificate; the plugin does not disable certificate/hostname checks.

For redistribution, review the [plugin license](LICENSE), the
[upstream SDK license](https://gitlab.linphone.org/BC/public/linphone-sdk/-/blob/5.5.49/LICENSE.txt),
and the third-party notices/source obligations for the exact build you ship.

## Raw Core smoke test

From the repository's `packages/linphone_sdk_flutter_ffi` directory, after
configuring your SDK install and loader path:

```sh
dart run tool/smoke_public_linux.dart "$LINPHONE_SDK_ROOT/lib/liblinphone.so"
```

The probe uses the public FFI loader and checks the pinned version, rejects
Java/JNI builds, starts and iterates a network-disabled Core with no SIP
accounts, and stops/releases it. It makes no calls and does not validate
two-way audio, camera capture or other features that need devices.

## Native contract test

To build the isolated validation executable, configure a Linux Flutter example
with `-DLINPHONE_SDK_FLUTTER_LINUX_ENABLE_TESTS=ON` in its CMake build
directory and build the `linphone_sdk_flutter_linux_contract_test` target. It
checks the registration/call state names and SIP URI rules without contacting
a SIP service. Actual two-way audio still requires device testing.
