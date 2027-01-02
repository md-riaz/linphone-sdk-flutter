#!/usr/bin/env python3
"""Test native build/packaging rules with local fixtures; no SDK code or SIP."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def run(*args, env=None, check=True):
    return subprocess.run(args, env=env, check=check, text=True, capture_output=True)


def write(root, path, value=""):
    target = root / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(value)


class NativePackagingTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("c++"), "C++ compiler required")
    def test_desktop_incoming_policy_accepts_early_media_only_while_ringing(self):
        native_dirs = {
            "linux": ROOT / "packages/linphone_sdk_flutter_linux/linux",
            "windows": ROOT / "packages/linphone_sdk_flutter_windows/windows",
        }
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            external_headers = os.environ.get("LINPHONE_TEST_INCLUDE")
            include = Path(external_headers) if external_headers else root
            if not external_headers:
                # This fixture needs state names, not SDK libraries or sockets.
                write(root, "linphone/enums/call-enums.h", """
enum LinphoneCallState {
  LinphoneCallStateIdle, LinphoneCallStateIncomingReceived,
  LinphoneCallStateIncomingEarlyMedia, LinphoneCallStatePushIncomingReceived,
  LinphoneCallStateOutgoingEarlyMedia, LinphoneCallStateConnected,
  LinphoneCallStateStreamsRunning, LinphoneCallStatePaused,
  LinphoneCallStateError, LinphoneCallStateEnd, LinphoneCallStateReleased,
};
""")
            write(root, "incoming.cc", """
#include "incoming_call_policy.h"
using linphone_sdk_flutter::IsRingingIncomingCall;
using linphone_sdk_flutter::ShouldAutoDeclineIncomingCall;
static_assert(IsRingingIncomingCall(LinphoneCallStateIncomingReceived));
static_assert(IsRingingIncomingCall(LinphoneCallStateIncomingEarlyMedia));
static_assert(!IsRingingIncomingCall(LinphoneCallStatePushIncomingReceived));
static_assert(!IsRingingIncomingCall(LinphoneCallStateOutgoingEarlyMedia));
static_assert(!IsRingingIncomingCall(LinphoneCallStateIdle));
static_assert(!IsRingingIncomingCall(LinphoneCallStateConnected));
static_assert(!IsRingingIncomingCall(LinphoneCallStateStreamsRunning));
static_assert(!IsRingingIncomingCall(LinphoneCallStatePaused));
static_assert(!IsRingingIncomingCall(LinphoneCallStateError));
static_assert(!IsRingingIncomingCall(LinphoneCallStateEnd));
static_assert(!IsRingingIncomingCall(LinphoneCallStateReleased));
// A previously surfaced call keeps the same visible lifecycle after DND
// is enabled between IncomingReceived and IncomingEarlyMedia.
static_assert(!ShouldAutoDeclineIncomingCall(false, false, LinphoneCallStateIncomingReceived));
static_assert(!ShouldAutoDeclineIncomingCall(true, true, LinphoneCallStateIncomingEarlyMedia));
static_assert(!ShouldAutoDeclineIncomingCall(true, true, LinphoneCallStateIncomingReceived));
static_assert(!ShouldAutoDeclineIncomingCall(true, true, LinphoneCallStateEnd));
static_assert(!ShouldAutoDeclineIncomingCall(true, true, LinphoneCallStateReleased));
static_assert(ShouldAutoDeclineIncomingCall(true, false, LinphoneCallStateIncomingReceived));
static_assert(ShouldAutoDeclineIncomingCall(true, false, LinphoneCallStateIncomingEarlyMedia));
static_assert(!ShouldAutoDeclineIncomingCall(true, false, LinphoneCallStatePushIncomingReceived));
static_assert(!ShouldAutoDeclineIncomingCall(true, false, LinphoneCallStateStreamsRunning));
int main() { return 0; }
""")
            headers = []
            for platform, directory in native_dirs.items():
                headers.append((directory / "incoming_call_policy.h").read_bytes())
                exe = root / f"incoming-{platform}"
                run("c++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                    "-I", str(include), "-I", str(directory),
                    str(root / "incoming.cc"), "-o", str(exe))
                run(str(exe))
            self.assertEqual(*headers)

    def test_desktop_adapters_share_local_conference_rules(self):
        # verify_local_conference.sh runs the Linux copy against the real SDK.
        for header in ("local_conference.h", "call_details.h", "managed_settings.h",
                       "conference_audio_summary.h", "accounts.h", "sip_rules.h", "log_relay.h"):
            with self.subTest(header):
                self.assertEqual(
                    (ROOT / "packages/linphone_sdk_flutter_linux/linux" / header).read_bytes(),
                    (ROOT / "packages/linphone_sdk_flutter_windows/windows" / header).read_bytes())

    def test_windows_sdk_download_extracts_everything_it_requires(self):
        script = (ROOT / "packages/linphone_sdk_flutter_windows/windows/linphone_sdk.cmake").read_text()
        extracted = re.findall(r"^ +linphone-sdk/win64/(\S+)$", script, re.M)
        required = re.search(r"set\(_linphone_required_entries\n(.*?)\n\)", script, re.S)[1].split()
        self.assertIn("lib/bctoolbox.lib", required)
        for entry in required:
            self.assertTrue(any(entry == item or entry.startswith(item + "/") for item in extracted), entry)

    @unittest.skipUnless(shutil.which("c++"), "C++ compiler required")
    def test_windows_avx2_check(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            write(root, "cpu.cc", """
#include "cpu_features.h"
using linphone_sdk_flutter::SupportsAvx2;
constexpr uint32_t kFma = 1u << 12, kOsXsave = 1u << 27, kAvx = 1u << 28, kAvx2 = 1u << 5;
static_assert(SupportsAvx2(kFma | kOsXsave | kAvx, kAvx2, 0x7));
static_assert(!SupportsAvx2(kFma | kOsXsave | kAvx, 0, 0x7));
static_assert(!SupportsAvx2(kOsXsave | kAvx, kAvx2, 0x7));
static_assert(!SupportsAvx2(kFma | kAvx, kAvx2, 0x7));
static_assert(!SupportsAvx2(kFma | kOsXsave, kAvx2, 0x7));
static_assert(!SupportsAvx2(kFma | kOsXsave | kAvx, kAvx2, 0x3));
""")
            run("c++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-fsyntax-only",
                "-I", str(ROOT / "packages/linphone_sdk_flutter_windows/windows"), str(root / "cpu.cc"))

    def test_windows_resources_resolve_to_runner_directory(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            plugin = ROOT / "packages/linphone_sdk_flutter_windows/windows/CMakeLists.txt"
            write(root, "plugin/CMakeLists.txt", plugin.read_text())
            write(root, "plugin/linphone_sdk.cmake", '''
set(_linphone_windows_prefix "${CMAKE_SOURCE_DIR}/sdk")
set(_linphone_windows_bctoolbox "${_linphone_windows_prefix}/lib/bctoolbox.lib")
''')
            write(root, "plugin/linphone_sdk_flutter_windows_plugin.cpp", "int fake_plugin;\n")
            write(root, "plugin/include/linphone_sdk_flutter_windows/linphone_sdk_flutter_windows_plugin_c_api.h")
            write(root, "runner.cc", "int main() { return 0; }\n")
            write(root, "CMakeLists.txt", """cmake_minimum_required(VERSION 3.14)
project(install_fixture LANGUAGES CXX)
add_executable(fixture runner.cc)
set(BINARY_NAME fixture)
set_target_properties(fixture PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner")
set(CMAKE_INSTALL_PREFIX "$<TARGET_FILE_DIR:fixture>")
function(apply_standard_settings target)
endfunction()
# Emulate this branch of the Flutter Windows runner without a Windows build.
set(MSVC TRUE)
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_VS_PLATFORM_NAME x64)
set(CMAKE_FIND_LIBRARY_SUFFIXES .lib)
add_subdirectory(plugin)
""")
            resources = {
                "share/linphone/rootca.pem": "fixture certificate",
                "share/belr/grammars/sip_grammar.belr": "fixture grammar",
                "share/sounds/fixture": "fixture sound",
                "lib/mediastreamer/plugins/libmswasapi.dll": "fixture plugin",
                "lib/mediastreamer/plugins/libmswebrtc.dll": "fixture plugin",
            }
            for path, contents in resources.items():
                write(root, "sdk/" + path, contents)
            write(root, "sdk/share/doc/linphone-sdk/LICENSE.md", "fixture license")
            write(root, "sdk/lib/bctoolbox.lib", "fixture import library")
            build = root / "build"
            run("cmake", "-S", str(root), "-B", str(build))
            stale = build / "runner/lib/mediastreamer/plugins/libmswebrtc.dll"
            write(build, str(stale.relative_to(build)), "copy from an older release")
            run("cmake", "--install", str(build), "--component", "Runtime")
            self.assertFalse(stale.exists())
            for path, content in resources.items():
                installed = path.replace("plugins/libmswebrtc", "plugins-avx2/libmswebrtc")
                self.assertEqual((build / "runner" / installed).read_text(), content)
            self.assertEqual(
                (build / "runner/share/licenses/linphone-sdk/LICENSE.md").read_text(),
                "fixture license",
            )

    @unittest.skipUnless(shutil.which("cc"), "C compiler required")
    def test_linux_configure_rejects_same_soname_jni(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            plugin = ROOT / "packages/linphone_sdk_flutter_linux/linux/CMakeLists.txt"
            write(root, "plugin/CMakeLists.txt", plugin.read_text())
            write(root, "plugin/linphone_sdk_flutter_linux_plugin.cc", "int fake_plugin;\n")
            write(root, "CMakeLists.txt", """cmake_minimum_required(VERSION 3.14)
project(loader_fixture LANGUAGES CXX)
add_library(flutter INTERFACE)
add_library(PkgConfig::GTK INTERFACE IMPORTED)
function(apply_standard_settings target)
endfunction()
add_subdirectory(plugin)
""")
            for label, extra in (("standalone", ""), ("jni", "int JNI_OnLoad(void) { return 0; }")):
                sdk = root / label
                for header in ("linphone/linphonecore.h", "bctoolbox/list.h",
                               "ortp/ortp.h", "mediastreamer2/mscommon.h"):
                    write(sdk, "include/" + header)
                write(sdk, "fixture.c", f'const char* linphone_core_get_version(void) {{ return "5.5.49"; }}\n{extra}\n')
                (sdk / "lib").mkdir()
                for lib in ("linphone", "bctoolbox"):
                    run("cc", "-shared", "-fPIC", str(sdk / "fixture.c"),
                        "-o", str(sdk / f"lib/lib{lib}.so"))
                result = run(
                    "cmake", "-S", str(root), "-B", str(root / f"build-{label}"),
                    env={**os.environ, "LINPHONE_SDK_ROOT": str(sdk)}, check=False,
                )
                if label == "standalone":
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("JNI is not a standalone Flutter Linux SDK", result.stderr)

                # Exercise the exact managed adapter guard against both ELF
                # fixtures, including a same-version library with JNI_OnLoad.
                adapter = (plugin.parent / "linphone_sdk_flutter_linux_plugin.cc").read_text()
                guard = adapter.split("bool HasStandaloneSdk() {", 1)[1].split(
                    "// Both channel handlers", 1,
                )[0]
                write(root, "runtime.cc",
                      '#include <dlfcn.h>\nextern "C" const char* linphone_core_get_version();\n'
                      'bool HasStandaloneSdk() {' + guard +
                      'int main() { return HasStandaloneSdk() ? 0 : 1; }\n')
                exe = root / f"runtime-{label}"
                run("c++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                    str(root / "runtime.cc"), "-L", str(sdk / "lib"), "-llinphone",
                    f"-Wl,-rpath,{sdk / 'lib'}", "-ldl", "-o", str(exe))
                runtime = run(str(exe), check=False)
                self.assertEqual(runtime.returncode, 0 if label == "standalone" else 1)


if __name__ == "__main__":
    unittest.main()
