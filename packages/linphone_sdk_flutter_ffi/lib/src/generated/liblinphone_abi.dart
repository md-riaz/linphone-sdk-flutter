// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:ffi';

/// C `time_t` used by the official SDK and 64-bit Linux source build.
///
/// Windows uses an LLP64 ABI: Dart's [Long] is 32-bit on Windows x64, but the
/// MSVC default `time_t` is 64-bit. 32-bit Android's default NDK ABI uses a
/// 32-bit `time_t`. Custom SDK builds changing `time_t` need regenerated
/// bindings and a separately verified ABI.
@AbiSpecificIntegerMapping({
  Abi.androidArm: Int32(),
  Abi.androidArm64: Int64(),
  Abi.androidIA32: Int32(),
  Abi.androidX64: Int64(),
  Abi.iosArm64: Int64(),
  Abi.iosArm64e: Int64(),
  Abi.iosX64: Int64(),
  Abi.linuxArm64: Int64(),
  Abi.linuxX64: Int64(),
  Abi.macosArm64: Int64(),
  Abi.macosX64: Int64(),
  Abi.windowsX64: Int64(),
})
final class LinphoneTimeT extends AbiSpecificInteger {
  const LinphoneTimeT();
}
