#!/usr/bin/env python3
"""Publish a source-only Liblinphone RC interactively, or verify it without upload."""
import argparse
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory
import time
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

from check_publish import BASE, ORDER, ROOT, check_archive, check_source
from sync_release_version import release

REGISTRY = "https://pub.dev"
# A package only depends on predecessors in this map. Verify hosted state, not
# workspace resolution, before publishing any dependent package.
DEPS = {name: (ORDER[:2] if name == BASE else (ORDER[0],))
        if name not in ORDER[:2] else () for name in ORDER}
DEPS[BASE] = ORDER[:-1]


def clean_head(expected=None):
    if subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT).strip():
        raise ValueError("Git checkout is dirty; use a clean checkout before publishing")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT).decode().strip()
    if expected is not None and head != expected:
        raise ValueError("Git HEAD changed during the release")
    return head


def request(path, limit, missing_ok=False):
    try:
        with urlopen(REGISTRY + path, timeout=20) as response:
            data = response.read(limit + 1)
    except HTTPError as error:
        if error.code == 404 and missing_ok:
            return None
        raise ValueError(f"pub.dev {path}: HTTP {error.code}") from error
    if len(data) > limit:
        raise ValueError(f"pub.dev {path}: response exceeded the allowed size")
    return data


def hosted_version(name, version):
    data = request(f"/api/packages/{name}/versions/{version}", 1024 * 1024, missing_ok=True)
    if data is None:
        return None
    record = json.loads(data)
    expected = {"name": name, "version": version}
    if record.get("version") != version or any(
        record.get("pubspec", {}).get(key) != value for key, value in expected.items()
    ):
        raise ValueError(f"Unexpected registry metadata for {name} {version}")
    return record


def members(archive):
    digests = {}
    size = 0
    with tarfile.open(fileobj=BytesIO(archive), mode="r:gz") as source:
        for entry in source:
            if entry.isdir():
                continue
            if not entry.isfile() or entry.name in digests:
                raise ValueError(f"Unexpected archive member: {entry.name}")
            size += entry.size
            if size > 25 * 1024 * 1024:
                raise ValueError("Archive exceeds the uncompressed size limit")
            with source.extractfile(entry) as content:
                digests[entry.name] = sha256(content.read()).hexdigest()
    return digests


def verify_existing(name, version, record, archive):
    published = request(f"/api/archives/{name}-{version}.tar.gz", 12 * 1024 * 1024)
    if sha256(published).hexdigest() != record.get("archive_sha256"):
        raise ValueError(f"Registry checksum mismatch for {name} {version}")
    if members(published) != members(archive.read_bytes()):
        raise ValueError(
            f"{name} {version} is already hosted but differs from this checkout. "
            "Do not overwrite it or continue this release."
        )


def wait_for_version(name, version, archive):
    for attempt in range(37):
        record = hosted_version(name, version)
        if record is not None:
            verify_existing(name, version, record, archive)
            return
        if attempt == 0:
            print(f"Waiting for {name} {version} to appear on pub.dev...", flush=True)
        if attempt < 36:
            time.sleep(5)
    raise ValueError(f"{name} {version} is not visible yet. Rerun to resume; do not republish manually.")


def acceptable_dry_run(code, output):
    return code == 0 and bool(re.search(r"(?m)^Package has 0 warnings\.", output))


def preflight(dart, name, version, allow_propagation=False):
    package = ROOT / "packages" / name
    for attempt in range(13 if allow_propagation else 1):
        result = subprocess.run([dart, "pub", "publish", "--dry-run"], cwd=package,
                                capture_output=True, text=True, encoding="utf-8", errors="replace",
                                stdin=subprocess.DEVNULL, timeout=90)
        combined = result.stdout + "\n" + result.stderr
        # Pub prints validation lines on stdout; avoid accepting unrelated stderr.
        if acceptable_dry_run(result.returncode, result.stdout) and not result.stderr.strip():
            print(combined, end="", flush=True)
            return
        waiting = ("version solving failed" in combined.lower() and
                   any(dep in combined for dep in DEPS[name]))
        if waiting and attempt < 12:
            print(f"Waiting for {name}'s hosted dependencies to resolve...", flush=True)
            time.sleep(10)
            continue
        print(combined, end="", flush=True)
        raise ValueError(f"Dry-run did not pass for {name} {version}; no upload attempted for it")


def confirm_publication(version, existing, non_interactive, confirm_version):
    """Require explicit authorization before any missing package is uploaded."""
    if existing == set(ORDER):
        return True
    if non_interactive:
        if confirm_version != version:
            raise ValueError(
                f"Non-interactive publishing requires --confirm-version {version}"
            )
        return True
    if not sys.stdin.isatty():
        raise ValueError(
            "Publishing needs an interactive console, or use --non-interactive "
            f"--confirm-version {version}"
        )
    if input(f"Type {version} to proceed to Pub upload prompts: ").strip() != version:
        print("Cancelled; no package uploaded by this run.")
        return False
    return True


def hosted_consumer(dart, flutter, directory, version):
    app = directory / "hosted_consumer"
    app.mkdir()
    env = dict(os.environ, PUB_CACHE=str(directory / "hosted_cache"))
    subprocess.run([flutter, "create", "--empty", "--no-pub", "--platforms=linux",
                    "--project-name=release_consumer", "."], cwd=app, env=env, check=True)
    (app / "pubspec.yaml").write_text(
        "name: release_consumer\npublish_to: none\nenvironment:\n  sdk: '>=3.14.0 <4.0.0'\n"
        "dependencies:\n  flutter:\n    sdk: flutter\n"
        f"  {BASE}: '{version}'\n", encoding="utf-8"
    )
    subprocess.run([flutter, "pub", "get"], cwd=app, env=env, check=True)
    result = subprocess.check_output([dart, "pub", "deps", "--json"], cwd=app, env=env)
    resolved = {p["name"]: (p["version"], p.get("source")) for p in json.loads(result)["packages"]}
    for name in ORDER:
        if resolved.get(name) != (version, "hosted"):
            raise ValueError(f"Fresh consumer did not resolve hosted {name} {version}")
    print(f"PASS: fresh external app resolved all eight hosted packages at {version}.", flush=True)


def fvm_toolchain():
    """Return FVM's project-local Flutter and Dart commands, when installed."""
    bin_dir = ROOT / ".fvm" / "flutter_sdk" / "bin"
    # Git Bash may launch an MSYS Python (os.name == "posix") on Windows.
    # Prefer FVM's Windows launchers when present rather than its CRLF shell scripts.
    suffixes = (".bat", ".cmd", ".exe", "")

    def command(name):
        return next((str(bin_dir / f"{name}{suffix}") for suffix in suffixes
                     if (bin_dir / f"{name}{suffix}").is_file()), None)

    flutter, dart = command("flutter"), command("dart")
    return (flutter, dart) if flutter and dart else None


def run(check_only, non_interactive=False, confirm_version=None):
    if check_only and (non_interactive or confirm_version is not None):
        raise ValueError("--non-interactive and --confirm-version cannot be used with --check")
    if non_interactive and confirm_version is None:
        raise ValueError("--non-interactive requires --confirm-version")
    if confirm_version is not None and not non_interactive:
        raise ValueError("--confirm-version requires --non-interactive")
    os.environ["BOT"] = "true"  # Do not probe cloud instance metadata from Flutter.
    os.environ["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
    os.environ["DART_SUPPRESS_ANALYTICS"] = "true"
    if os.environ.get("PUB_HOSTED_URL", REGISTRY).rstrip("/") != REGISTRY:
        raise ValueError("Unset PUB_HOSTED_URL; this script publishes only to pub.dev")
    os.environ["PUB_HOSTED_URL"] = REGISTRY
    toolchain = fvm_toolchain()
    flutter, dart = toolchain or (shutil.which("flutter"), shutil.which("dart"))
    if not flutter or not dart or Path(flutter).resolve().parent != Path(dart).resolve().parent:
        raise ValueError("Run `fvm install`, or put Flutter 3.50.3's bin directory on PATH (use its bundled dart)")
    flutter_info = json.loads(subprocess.check_output([flutter, "--version", "--machine"]))
    if (flutter_info.get("frameworkVersion"), flutter_info.get("dartSdkVersion")) != ("3.50.3", "3.14.3"):
        raise ValueError("Use the pinned Flutter 3.50.3 / Dart 3.14.3 toolchain")
    head = clean_head()
    sdk, version = release()
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+-rc\.[1-9][0-9]*", version):
        raise ValueError("This script is RC-only; stable publication still requires runtime sign-off")
    for script in ("check_sdk_pins.py", "sync_release_version.py"):
        subprocess.run([sys.executable, str(ROOT / "tool" / script)], cwd=ROOT, check=True)
    subprocess.run([flutter, "pub", "get"], cwd=ROOT, check=True)
    clean_head(head)
    print(f"Candidate {version}, SDK {sdk}, Git {head[:12]}", flush=True)
    with TemporaryDirectory(prefix="linphone-rc-") as temp:
        directory = Path(temp)
        for name in ORDER:
            errors = check_source(name)
            if not errors:
                errors = check_archive(name, dart, directory, False)
            if errors:
                raise ValueError(f"{name}: " + "; ".join(errors))
        # Validate any existing versions before making even the first upload.
        existing = set()
        for name in ORDER:
            record = hosted_version(name, version)
            if record is not None:
                verify_existing(name, version, record, directory / f"{name}.tar.gz")
                existing.add(name)
        for name in ORDER:
            print(f"{'Already hosted (matches)' if name in existing else 'Pending'}: {name}", flush=True)
        if check_only:
            print("Checked all 8 source-only archives and hosted status. No package uploaded.", flush=True)
            return
        if not confirm_publication(version, existing, non_interactive, confirm_version):
            return
        for name in ORDER:
            if name in existing:
                continue
            if any(dep not in existing for dep in DEPS[name]):
                raise ValueError(f"{name} cannot publish before its hosted dependencies")
            archive = directory / f"{name}.tar.gz"
            preflight(dart, name, version, allow_propagation=bool(DEPS[name]))
            clean_head(head)
            # The opt-in non-interactive path still validates every package; it
            # only replaces Pub's confirmation prompt. Pub owns credential storage.
            command = [dart, "pub", "publish"]
            if non_interactive:
                command.append("--force")
            result = subprocess.run(command, cwd=ROOT / "packages" / name)
            if result.returncode:
                raise ValueError(f"{name} upload stopped. Rerun to verify and resume.")
            wait_for_version(name, version, archive)
            existing.add(name)
        hosted_consumer(dart, flutter, directory, version)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true",
                        help="inspect archives and registry state without login or upload")
    parser.add_argument("--non-interactive", action="store_true",
                        help="publish without terminal prompts; requires --confirm-version")
    parser.add_argument("--confirm-version",
                        help="exact RC version that authorizes --non-interactive publishing")
    args = parser.parse_args()
    try:
        run(args.check, args.non_interactive, args.confirm_version)
    except (ValueError, OSError, URLError, tarfile.TarError, subprocess.SubprocessError, EOFError) as error:
        print(f"Stopped: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\nStopped. Rerun to verify any completed uploads.", file=sys.stderr)
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
