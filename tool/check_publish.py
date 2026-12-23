#!/usr/bin/env python3
"""Validate Linphone Flutter release packages without uploading."""
from pathlib import Path, PurePosixPath
from sync_release_version import release
import argparse
import json
import os
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = "linphone_sdk_flutter"
PROJECT_URL = "https://github.com/md-riaz/linphone-sdk-flutter"
ORDER = tuple(BASE + p for p in (
    "_platform_interface", "_ffi", "_android", "_ios", "_macos", "_linux", "_windows", "",
))
COMMON = {"pubspec.yaml", "README.md", "CHANGELOG.md", "LICENSE", "THIRD_PARTY_NOTICES.md"}
REQUIRED = {
    BASE: {"example/pubspec.yaml", "example/lib/main.dart", "example/lib/android_sdk_smoke.dart",
           "example/lib/managed_softphone.dart", "example/lib/sip_controller.dart",
           "example/README.md",
           "doc/MANAGED-API.md", "doc/SOFTPHONE.md",
           "doc/managed-contract.json", "llms.txt"},
    BASE + "_android": {"android/build.gradle.kts", "android/consumer-rules.pro",
                        "android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json"},
    BASE + "_ios": {"ios/linphone_sdk_flutter_ios/Package.swift"},
    BASE + "_macos": {"macos/linphone_sdk_flutter_macos/Package.swift"},
    BASE + "_linux": {"linux/CMakeLists.txt", "linux/incoming_call_policy.h", "tool/build_sdk_linux.sh"},
    BASE + "_windows": {"windows/CMakeLists.txt", "windows/incoming_call_policy.h", "windows/linphone_sdk.cmake"},
}
BLOCKED_EXTENSION = re.compile(
    r"(?i)(?:\.a|\.aab|\.aar|\.apk|\.dll|\.dylib|\.ipa|\.jar|\.jks|\.keystore|\.lib|"
    r"\.p12|\.pfx|\.mobileprovision|\.so(?:\.[0-9]+)*|\.tar\.gz|\.zip)$"
)
BINARY_SIGNATURES = (
    b"\x7fELF", b"!<arch>\n", b"!<thin>\n", b"\xca\xfe\xba\xbe",
    b"\xca\xfe\xba\xbf", b"\xbe\xba\xfe\xca", b"\xbf\xba\xfe\xca",
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf",
    b"\xcf\xfa\xed\xfe", b"PK\x03\x04", b"PK\x05\x06",
    b"\x1f\x8b", b"7z\xbc\xaf'\x1c", b"\x00asm",
)


def is_binary(stream):
    header = stream.read(64)
    if header.startswith(BINARY_SIGNATURES):
        return True
    if len(header) == 64 and header.startswith(b"MZ"):
        offset = int.from_bytes(header[60:64], "little")
        if offset >= 64:
            stream.seek(offset)
            return stream.read(4) == b"PE\0\0"
    return False


BLOCKED_COMPONENT = {
    ".dart_tool", ".gradle", ".git", "ephemeral", "DerivedData", "Pods",
    "local.properties", "key.properties", "pubspec_overrides.yaml", "__pycache__",
}


def file_errors(package, names):
    required = COMMON | {f"lib/{package}.dart"} | REQUIRED.get(package, set())
    errors = [f"required file missing: {name}" for name in sorted(required - set(names))]
    for name in sorted(names):
        path = PurePosixPath(name)
        if (path.is_absolute() or ".." in path.parts
                or any(part in BLOCKED_COMPONENT or part == ".env"
                       or part.startswith(".env.") or part.endswith(".xcframework")
                       for part in path.parts)
                or BLOCKED_EXTENSION.search(path.name)):
            errors.append(f"local, sensitive or binary file: {name}")
    return errors


def metadata_errors(package, spec):
    """Require the exact public project links that pub.dev shows and verifies."""
    expected = {
        "homepage": PROJECT_URL,
        "repository": f"{PROJECT_URL}/tree/main/packages/{package}",
        "issue_tracker": f"{PROJECT_URL}/issues",
    }
    return [
        f"pubspec must contain exactly one '{key}: {url}'"
        for key, url in expected.items()
        if re.findall(rf"(?m)^{key}[ \t]*:[ \t]*(.*?)[ \t]*$", spec) != [url]
    ]


def has_non_hosted_dependency(spec):
    # Entries under the top-level "screenshots" key also have a "path" field.
    spec = re.sub(r"(?m)^screenshots:[ \t]*\n(?:[ \t]+.*\n?)*", "", spec)
    return re.search(r"^\s+(?:path|git):", spec, re.MULTILINE) is not None


def check_source(package):
    root = ROOT / "packages" / package
    files = subprocess.check_output(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "."],
        cwd=root,
    ).decode().split("\0")
    errors = file_errors(package, {name for name in files if name})
    spec = (root / "pubspec.yaml").read_text()
    errors.extend(metadata_errors(package, spec))
    if re.search(r"^(publish_to|dependency_overrides):", spec, re.MULTILINE):
        errors.append("publish_to or dependency_overrides found in release package")
    if has_non_hosted_dependency(spec):
        errors.append("non-hosted dependency")
    return errors


def check_archive(package, dart, directory, dry_run):
    archive = Path(directory) / f"{package}.tar.gz"
    root = ROOT / "packages" / package
    errors = []
    if dry_run:
        print(f"\n{package}: dart pub publish --dry-run", flush=True)
        try:
            result = subprocess.run(
                [dart, "pub", "publish", "--dry-run"], cwd=root,
                stdin=subprocess.DEVNULL, timeout=60,
            )
            if result.returncode:
                errors.append(f"Pub dry-run exited {result.returncode}; review output")
        except subprocess.TimeoutExpired:
            errors.append("Pub dry-run timed out; archive inspection is separate")
    # In Dart 3.14.3, --to-archive writes locally and returns before the upload
    # branch. Use skip-validation ONLY paired with that explicit archive path,
    # so packaging can run even while the public registry cannot resolve peers.
    print(f"\n{package}: inspect local Pub archive", flush=True)
    result = subprocess.run(
        [dart, "pub", "publish", "--to-archive", str(archive), "--skip-validation"],
        cwd=root, stdin=subprocess.DEVNULL,
    )
    if result.returncode:
        errors.append(f"local Pub archive exited {result.returncode}")
    if not archive.is_file():
        return errors + ["local Pub archive not produced"]
    with tarfile.open(archive, "r:gz") as tar:
        entries = tar.getmembers()
        errors.extend(
            f"unexpected archive member type: {entry.name}"
            for entry in entries if not entry.isfile() and not entry.isdir()
        )
        errors.extend(file_errors(package, [entry.name for entry in entries if entry.isfile()]))
        for entry in entries:
            if entry.isfile():
                with tar.extractfile(entry) as stream:
                    if is_binary(stream):
                        errors.append(f"binary content in archive: {entry.name}")
    print(f"{package}: archive {archive.stat().st_size:,} compressed bytes", flush=True)
    return errors


def check_consumer(flutter, directory):
    """Exercise a blank app with exactly the local archive contents."""
    packages = Path(directory) / "consumer-packages"
    packages.mkdir()
    for package in ORDER:
        archive = Path(directory) / f"{package}.tar.gz"
        if not archive.is_file():
            raise ValueError(f"missing archive: {package}")
        dest = packages / package
        dest.mkdir()
        with tarfile.open(archive, "r:gz") as tar:
            # Python's data filter also rejects unsafe paths and link types.
            tar.extractall(dest, filter="data")
    app = Path(directory) / "consumer"
    app.mkdir()
    subprocess.run(
        [flutter, "create", "--empty", "--no-pub",
         "--platforms=android,ios,linux,macos,windows",
         "--project-name=linphone_release_consumer", "."],
        cwd=app, check=True,
    )
    (app / "pubspec.yaml").write_text(
        "name: linphone_release_consumer\npublish_to: none\nenvironment:\n"
        "  sdk: '>=3.14.0 <4.0.0'\ndependencies:\n  flutter:\n    sdk: flutter\n"
        f"  {BASE}: '{release()[1]}'\n"
    )
    (app / "pubspec_overrides.yaml").write_text(
        "dependency_overrides:\n" + "".join(
            f"  {package}:\n    path: ../consumer-packages/{package}\n"
            for package in ORDER
        )
    )
    (app / "analysis_options.yaml").write_text("{}\n")
    (app / "lib").mkdir(exist_ok=True)
    (app / "lib" / "main.dart").write_text(
        "import 'package:flutter/widgets.dart';\n"
        "import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';\n"
        "void main() {\n"
        "  const sip = LinphoneSdk();\n"
        "  runApp(Text(sip.runtimeType.toString(), textDirection: TextDirection.ltr));\n"
        "}\n"
    )
    subprocess.run([flutter, "pub", "get", "--offline"], cwd=app, check=True)
    subprocess.run([flutter, "analyze", "--no-pub"], cwd=app, check=True)
    metadata = app / ".flutter-plugins-dependencies"
    plugins = json.loads(metadata.read_text())["plugins"]
    for host in ("android", "ios", "linux", "macos", "windows"):
        assert any(entry["name"] == f"{BASE}_{host}" for entry in plugins[host]), host
    print("PASS blank Flutter consumer from local archives (all five endorsed adapters).")
    print("This is not a hosted pub.dev install or a native runtime check.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true",
                        help="also run Pub validation and inspect local archives")
    parser.add_argument("--archives", action="store_true",
                        help="inspect local Pub archives without online publish validation")
    parser.add_argument("--dart", default=os.environ.get("DART", "dart"),
                        help="Dart binary from the pinned Flutter SDK")
    parser.add_argument("--consumer", action="store_true",
                        help="test a blank Flutter app against all local archives")
    parser.add_argument("--flutter", default=os.environ.get("FLUTTER", "flutter"))
    parser.add_argument("--package", choices=ORDER, action="append",
                        help="select packages by name (repeatable)")
    args = parser.parse_args()
    archive_mode = args.dry_run or args.archives
    dart = shutil.which(args.dart) if archive_mode else None
    if archive_mode and not dart:
        parser.error("Pass --dart with the pinned Flutter SDK")
    flutter = shutil.which(args.flutter) if args.consumer else None
    if args.consumer and (not archive_mode or args.package or not flutter):
        parser.error("--consumer needs --archives or --dry-run, Flutter and all eight packages")
    failed = False
    with tempfile.TemporaryDirectory(prefix="linphone-pub-check-") as directory:
        for package in ORDER:
            if args.package and package not in args.package:
                continue
            errors = check_source(package)
            if not errors and dart:
                errors.extend(check_archive(package, str(Path(dart).absolute()), directory, args.dry_run))
            for error in errors:
                print(f"FAIL {package}: {error}")
            if not errors:
                print(f"PASS {package}", flush=True)
            failed |= bool(errors)
        if flutter:
            try:
                check_consumer(str(Path(flutter).absolute()), directory)
            except (AssertionError, OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
                failed = True
                print(f"FAIL blank Flutter consumer: {error}", flush=True)
    if not archive_mode:
        print("Source inventory only; use --archives or --dry-run for Pub packaging.")
    elif not args.dry_run:
        print("Archive-only verification; the public Pub dry-run was not run.")
    print("No package uploaded.")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
