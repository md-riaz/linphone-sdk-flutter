#!/usr/bin/env python3
"""Fail if a federated adapter or generator drifts off the pinned SDK."""
from pathlib import Path
import json
import re

ROOT = Path(__file__).resolve().parents[1] / "packages"
BASE = "linphone_sdk_flutter_"
FFI = ROOT / (BASE + "ffi")
ANDROID = ROOT / (BASE + "android")
LINUX = ROOT / (BASE + "linux")
WINDOWS = ROOT / (BASE + "windows")


def read_json(path):
    return json.loads(path.read_text())


def captured(path, pattern):
    match = re.search(pattern, path.read_text(), re.MULTILINE)
    if not match:
        raise SystemExit(f"Missing or malformed SDK pin in {path.name}: {pattern}")
    return match[1]


api = read_json(FFI / "lib/src/generated/public_api.json")
version, commit = api["sdk"], api["commit"]
audit_path = FFI / "tool" / f"export_audit_{version.replace('.', '_')}.json"
audit = read_json(audit_path)
android = read_json(
    ANDROID / "android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json"
)
android_hash = audit["artifacts"]["android-aar"]["sha256"]
windows_hash = audit["artifacts"]["windows"]["sha256"]
checks = [
    ("native audit version", audit["sdk"], version),
    ("native audit commit", audit["commit"], commit),
    ("Android catalog version", android["sdkVersion"], version),
    ("Android catalog AAR hash", android["aarSha256"], android_hash),
    ("Android official Maven origin", captured(ANDROID / "android/build.gradle.kts",
                                               r'url = uri\("([^"]+)"\)'),
     "https://download.linphone.org/releases/android/maven_repository"),
    ("Linux official Git origin", captured(LINUX / "tool/build_sdk_linux.sh",
                                            r'^readonly UPSTREAM=(\S+)$'),
     "https://gitlab.linphone.org/BC/public/linphone-sdk.git"),
    ("Windows official SDK origin", captured(WINDOWS / "windows/linphone_sdk.cmake",
                                              r'"(https://[^"]+)".*\)'),
     "https://download.linphone.org/releases/windows/sdk/${_linphone_windows_archive}"),
    ("Android Maven dependency", captured(ANDROID / "android/build.gradle.kts",
                                          r'linphone-sdk-android:([0-9.]+)'), version),
    ("Android strict Gradle pin", captured(ANDROID / "android/build.gradle.kts",
                                           r'strictly\("([0-9.]+)"\)'), version),
    ("Android runtime version", captured(next(
        (ANDROID / "android/src/main/java").rglob("AndroidPublicSdkCatalog.java")),
        r'SDK_VERSION = "([^"]+)"'), version),
    ("Android Java generator version", captured(ANDROID / "tool/generate_android_public_sdk.py",
                                               r"^SDK_VERSION = '([^']+)'"), version),
    ("Android Java generator AAR hash", captured(ANDROID / "tool/generate_android_public_sdk.py",
                                                r"^AAR_SHA256 = '([^']+)'"), android_hash),
    ("Dart FFI loader", captured(FFI / "lib/src/loader.dart",
                                 r"linphonePinnedVersion = '([^']+)'"), version),
    ("C binding generator version", captured(FFI / "tool/generate_bindings.py",
                                             r'^VERSION = "([^"]+)"'), version),
    ("C binding generator commit", captured(FFI / "tool/generate_bindings.py",
                                            r'^REVISION = "([^"]+)"'), commit),
    ("Linux install version", captured(LINUX / "tool/build_sdk_linux.sh",
                                       r'^readonly VERSION=([0-9.]+)$'), version),
    ("Linux source commit", captured(LINUX / "tool/build_sdk_linux.sh",
                                     r'^readonly COMMIT=([0-9a-f]+)$'), commit),
    ("Linux runtime version", captured(LINUX / "linux/linphone_sdk_flutter_linux_plugin.cc",
                                       r'kSdkVersion\[\] = "([^"]+)"'), version),
    ("Windows SDK version", captured(WINDOWS / "windows/linphone_sdk.cmake",
                                     r'_linphone_windows_version "([^"]+)"'), version),
    ("Windows SDK archive hash", captured(WINDOWS / "windows/linphone_sdk.cmake",
                                          r'_linphone_windows_sha256 "([^"]+)"'), windows_hash),
]
for host in ("ios", "macos"):
    package = BASE + host
    swift = ROOT / package / host / package
    checks.extend((
        (f"{host} official SwiftPM Git origin", captured(swift / "Package.swift",
                                                        r'url: "([^"]+)"'),
         f"https://gitlab.linphone.org/BC/public/linphone-sdk-swift-{host}.git"),
        (f"{host} SwiftPM SDK version", captured(swift / "Package.swift",
                                                  r'exact: "([^"]+)"'), version),
        (f"{host} runtime SDK version", captured(swift / "Sources" / package / "AppleNativeSdk.swift",
                                                 r'guard version == "([^"]+)"'), version),
    ))

errors = [f"{label}: {actual} != {expected}" for label, actual, expected in checks if actual != expected]
if errors:
    raise SystemExit("SDK pin mismatch:\n" + "\n".join(errors))
print(f"PASS {len(checks)} version, commit and artifact hash checks for Liblinphone {version}.")
