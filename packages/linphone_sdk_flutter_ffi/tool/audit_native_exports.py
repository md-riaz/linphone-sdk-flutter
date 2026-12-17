#!/usr/bin/env python3
"""Audit native export tables without loading/executing the SDK binaries."""

import argparse
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import stat
import sys
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile

try:
    import lief
except ImportError as error:
    raise SystemExit("Install tool/native_audit_requirements.txt in a venv.") from error


HERE = Path(__file__).resolve().parent
CATALOG = HERE.parent / "lib/src/generated/public_api.json"
BASELINE = HERE / "export_audit_5_5_49.json"
APPLE_SPM = {
    "ios-linphone": "1e2a68be36749e178ac28ac9a9a02fa7911eb6b57e44d59fe6e538a709f110a4",
    "ios-bctoolbox": "572bab95a17ec74d0d8f78622c93e28e18db82042ff824e256a9294f89ac01ce",
    "macos-linphone": "ec316b436377f1a156f9acedb1b11664089f6c7273908ef31dcede16b89e6405",
    "macos-bctoolbox": "7bbac5b9ca1d09ed7bd0027bb796f527f2fdee9350f84c015f5be62b9f5a4db9",
}
ANDROID = {
    "arm64-v8a": "arm64", "armeabi-v7a": "arm", "x86": "x86", "x86_64": "x64",
}
CPU = {
    "AARCH64": "arm64", "ARM64": "arm64", "ARM": "arm",
    "I386": "x86", "X86": "x86", "X86_64": "x64", "AMD64": "x64",
}
APPLE_TARGETS = {
    "ios": {("ios", "arm64"), ("ios-simulator", "arm64"), ("ios-simulator", "x64")},
    "macos": {("macos", "arm64"), ("macos", "x64")},
}
RELEASE_TARGETS = (
    {f"android-{abi}" for abi in ANDROID}
    | {"windows-x64", "linux-standalone-x64"}
    | {f"{platform}-{arch}" for variants in APPLE_TARGETS.values()
       for platform, arch in variants}
)
CORE_MINIMUM = {
    "linphone_core_get_version", "linphone_factory_get",
    "linphone_factory_create_core_3", "linphone_core_start",
    "linphone_core_iterate", "linphone_core_unref",
}


TYPED_DESKTOP_REQUIRED = frozenset("""
bctbx_list_get_data
bctbx_list_next
linphone_account_get_state
linphone_account_params_enable_register
linphone_account_params_enable_unregister_at_stop
linphone_account_params_set_identity_address
linphone_account_params_set_server_address
linphone_account_params_unref
linphone_account_unref
linphone_address_get_domain
linphone_address_get_port
linphone_address_get_secure
linphone_address_get_username
linphone_address_set_transport
linphone_address_unref
linphone_auth_info_unref
linphone_call_accept_with_params
linphone_call_get_dir
linphone_call_get_duration
linphone_call_get_microphone_muted
linphone_call_get_remote_address
linphone_call_get_state
linphone_call_params_enable_audio
linphone_call_params_enable_video
linphone_call_params_set_account
linphone_call_params_unref
linphone_call_pause
linphone_call_ref
linphone_call_resume
linphone_call_send_dtmf
linphone_call_set_microphone_muted
linphone_call_terminate
linphone_call_unref
linphone_core_add_account
linphone_core_add_auth_info
linphone_core_create_account
linphone_core_create_account_params
linphone_core_create_call_params
linphone_core_enable_auto_iterate
linphone_core_enable_push_notification
linphone_core_enable_video_capture
linphone_core_enable_video_display
linphone_core_get_calls
linphone_core_get_calls_nb
linphone_core_get_global_state
linphone_core_get_version
linphone_core_invite_address_with_params
linphone_core_iterate
linphone_core_remove_account
linphone_core_remove_auth_info
linphone_core_set_default_account
linphone_core_set_max_calls
linphone_core_start
linphone_core_stop_async
linphone_core_unref
linphone_core_verify_server_certificates
linphone_core_verify_server_cn
linphone_factory_create_address
linphone_factory_create_auth_info
linphone_factory_create_core_3
linphone_factory_get
linphone_factory_set_data_resources_dir
linphone_factory_set_msplugins_dir
linphone_factory_set_sound_resources_dir
linphone_factory_set_top_resources_dir
""".split())


def digest(path):
    with path.open("rb") as data:
        return hashlib.file_digest(data, "sha256").hexdigest()


def require_hash(path, expected):
    observed = digest(path)
    if observed != expected:
        raise ValueError(f"SHA-256 mismatch for {path}: expected {expected}, got {observed}")
    return observed


def arch(cpu):
    try:
        return CPU[cpu.name]
    except KeyError:
        raise ValueError(f"unsupported SDK binary CPU: {cpu.name}") from None


def binary_exports(path):
    """Map (kind, architecture) to exported names; no import table fallbacks."""
    kind = lief.is_elf(str(path)), lief.is_pe(str(path)), lief.is_macho(str(path))
    if kind[0]:
        binary = lief.ELF.parse(str(path))
        if not binary or binary.header.file_type.name != "DYN":
            raise ValueError(f"not an ELF shared library: {path}")
        return {("elf", arch(binary.header.machine_type)): {
            export.name for export in binary.dynamic_symbols if export.exported
        }}
    if kind[1]:
        binary = lief.PE.parse(str(path))
        export = binary.get_export() if binary else None
        if not export:
            raise ValueError(f"missing PE export table: {path}")
        return {("pe", arch(binary.header.machine)): {
            entry.name for entry in export.entries if entry.name
        }}
    if kind[2]:
        configs = lief.MachO.ParserConfig.quick
        configs.parse_dyld_exports = True
        universal = lief.MachO.parse(str(path), config=configs)
        if not universal:
            raise ValueError(f"could not parse Mach-O: {path}")
        results = {}
        for binary in universal:
            if binary.header.file_type.name != "DYLIB" or not binary.build_version:
                raise ValueError(f"no dylib or build-platform metadata: {path}")
            platform = binary.build_version.platform.name.lower().replace("_", "-")
            key = (platform, arch(binary.header.cpu_type))
            if key in results:
                raise ValueError(f"duplicate Mach-O slice {key}: {path}")
            results[key] = {symbol.name.removeprefix("_") for symbol in binary.exported_symbols}
        return results
    raise ValueError(f"unsupported native binary format: {path}")


@contextmanager
def staged(zip_file, member):
    # Never expand untrusted archive member paths onto the host filesystem.
    with TemporaryDirectory(prefix="linphone-export-audit-") as name:
        path = Path(name) / PurePosixPath(member).name
        with zip_file.open(member) as source, path.open("wb") as destination:
            shutil.copyfileobj(source, destination)
        yield path


def zip_exports(z, member):
    with staged(z, member) as path:
        return binary_exports(path)


def one_member(z, condition, what):
    members = [file.filename for file in z.infolist()
               if not file.is_dir() and not stat.S_ISLNK(file.external_attr >> 16)
               and condition(file.filename)]
    if len(members) != 1:
        raise ValueError(f"expected exactly one {what}, got {members}")
    return members[0]


def matched(primary, companion, labels):
    if set(primary) != set(labels) or set(companion) != set(labels):
        raise ValueError(f"unexpected primary/companion slice sets: "
                         f"{sorted(primary)} and {sorted(companion)}, expected {sorted(labels)}")
    return {label: (primary[slice_key], companion[slice_key])
            for slice_key, label in sorted(labels.items())}


def archive_exports(label, path):
    with ZipFile(path) as z:
        if label == "android-aar":
            result = {}
            for abi, cpu in ANDROID.items():
                key = {("elf", cpu): f"android-{abi}"}
                result.update(matched(
                    zip_exports(z, f"jni/{abi}/liblinphone.so"),
                    zip_exports(z, f"jni/{abi}/libbctoolbox.so"), key,
                ))
            return result

        if label == "windows":
            main = one_member(z, lambda p: p.endswith("/bin/liblinphone.dll"), "SDK DLL")
            companion = one_member(
                z,
                lambda p: p in {main.rsplit("/", 1)[0] + "/" + name
                                for name in ("bctoolbox.dll", "libbctoolbox.dll")},
                "sibling BCToolbox DLL",
            )
            return matched(zip_exports(z, main), zip_exports(z, companion),
                           {("pe", "x64"): "windows-x64"})

        if label == "linux-upstream-ubuntu-java":
            main = one_member(z, lambda p: PurePosixPath(p).name in
                              ("liblinphone.so", "liblinphone.so.10"), "SDK ELF")
            companion = one_member(z, lambda p: PurePosixPath(p).name in
                                   ("libbctoolbox.so", "libbctoolbox.so.1"), "BCToolbox ELF")
            return matched(zip_exports(z, main), zip_exports(z, companion),
                           {("elf", "x64"): "linux-ubuntu24.04-java-jni-x64"})

    raise ValueError(f"unknown SDK archive {label}")


def apple_exports(path, platform, framework):
    result = {}
    with ZipFile(path) as z:
        plist = one_member(z, lambda p: p.endswith(f"{framework}.xcframework/Info.plist"),
                           f"{framework} XCFramework Info.plist")
        base = plist.rsplit("/", 1)[0]
        items = plistlib.loads(z.read(plist))["AvailableLibraries"]
        for item in items:
            if item["SupportedPlatform"] != platform:
                raise ValueError(f"unexpected platform in {path.name}: {item}")
            variant = item.get("SupportedPlatformVariant")
            label = platform if not variant else f"{platform}-{variant}"
            prefix = f"{base}/{item['LibraryIdentifier']}/{item['LibraryPath']}/"
            member = one_member(
                z, lambda p: p.startswith(prefix) and PurePosixPath(p).name == framework,
                f"{item['LibraryIdentifier']} executable",
            )
            exports = zip_exports(z, member)
            advertised = {(label, "x64" if name == "x86_64" else name)
                          for name in item["SupportedArchitectures"]}
            if set(exports) != advertised or set(result) & advertised:
                raise ValueError(f"Mach-O headers do not match {path.name} Info.plist for {label}")
            result.update(exports)
    if set(result) != APPLE_TARGETS[platform]:
        raise ValueError(f"not all required {platform} slices are present")
    return result


def parse_keyed(items, option):
    output = {}
    for value in items:
        key, sep, content = value.partition("=")
        if not sep or not key or not content or key in output:
            raise ValueError(f"{option} expects unique LABEL=PATH entries")
        output[key] = content
    return output


def run(args):
    source = json.loads(CATALOG.read_text())
    baseline = json.loads(BASELINE.read_text())
    public = set(source["public_c_functions"]) - set(source["excluded_functions"])
    helper = set(source["bctoolbox_companions"])
    expected = public | helper
    if (source["sdk"], source["commit"], len(expected)) != (
        baseline["sdk"], baseline["commit"], baseline["bound_symbol_count"]
    ):
        raise ValueError("generated header catalog and native audit baseline do not match")
    if (CORE_MINIMUM | TYPED_DESKTOP_REQUIRED) - expected:
        raise ValueError("required runtime profile references unbound symbols")
    known = set(baseline["common_missing_symbols_in_audited_native_binaries"])
    allowances = json.loads(args.allow_missing.read_text()) if args.allow_missing else {}
    pinned = {label: item["sha256"] for label, item in baseline["artifacts"].items()
              if label in {"android-aar", "windows", "linux-upstream-ubuntu-java"}}
    pinned.update(APPLE_SPM)

    artifacts = parse_keyed(args.artifact, "--artifact")
    unknown = set(artifacts) - set(pinned)
    if unknown:
        raise ValueError(f"unknown artifact ID(s): {sorted(unknown)}")
    binary_hashes = {label: require_hash(Path(path), pinned[label])
                     for label, path in sorted(artifacts.items())}
    targets = {}
    for label in sorted(set(artifacts) - set(APPLE_SPM)):
        targets.update(archive_exports(label, Path(artifacts[label])))

    for platform in APPLE_TARGETS:
        primary, companion = f"{platform}-linphone", f"{platform}-bctoolbox"
        present = {label for label in (primary, companion) if label in artifacts}
        if present and len(present) != 2:
            raise ValueError(f"provide both {primary} and {companion} archives")
        if present:
            labels = {key: "-".join(key) for key in APPLE_TARGETS[platform]}
            targets.update(matched(
                apple_exports(Path(artifacts[primary]), platform, "linphone"),
                apple_exports(Path(artifacts[companion]), platform, "bctoolbox"),
                labels,
            ))

    if args.linux:
        main, companion = args.linux
        expected_linux_hashes = getattr(args, "linux_sha256", None)
        if expected_linux_hashes:
            binary_hashes["linux-local-sdk"] = require_hash(main, expected_linux_hashes[0])
            binary_hashes["linux-local-bctoolbox"] = require_hash(companion, expected_linux_hashes[1])
        else:
            binary_hashes["linux-local-sdk"] = digest(main)
            binary_hashes["linux-local-bctoolbox"] = digest(companion)
    elif getattr(args, "linux_sha256", None):
        raise ValueError("--linux-sha256 requires --linux")
    if args.linux:
        targets.update(matched(binary_exports(main), binary_exports(companion),
                               {("elf", "x64"): "linux-standalone-x64"}))
        if "JNI_OnLoad" in targets["linux-standalone-x64"][0]:
            raise ValueError("Linux standalone runtime has JNI_OnLoad; select a non-JNI build.")

    if not targets:
        raise ValueError("select at least one input artifact with --artifact or --linux")
    unknown = set(allowances) - (RELEASE_TARGETS | {"linux-ubuntu24.04-java-jni-x64"})
    if unknown:
        raise ValueError(f"unknown target(s) in absent-symbol allowlist: {sorted(unknown)}")

    missing_targets = sorted(RELEASE_TARGETS - set(targets))
    report = {
        "sdk": baseline["sdk"], "commit": baseline["commit"], "parser": lief.__version__,
        "sdk_lookups": len(expected), "artifact_sha256": binary_hashes,
        "missing_release_targets": missing_targets, "targets": {},
    }
    failed = args.require_all and bool(missing_targets)
    for label, (linphone, bctoolbox) in sorted(targets.items()):
        available = (public & linphone) | (helper & (bctoolbox | linphone))
        missing = expected - available
        allow = set(allowances.get(label, []))
        if allow - expected:
            raise ValueError(f"unknown generated symbol(s) for {label}: {sorted(allow - expected)}")
        if label in (RELEASE_TARGETS - {"linux-standalone-x64"}) or label == "linux-ubuntu24.04-java-jni-x64":
            allow |= known
        required = CORE_MINIMUM | helper
        if label in {"windows-x64", "linux-standalone-x64"}:
            required |= TYPED_DESKTOP_REQUIRED
        critical = required - available
        regression = missing - allow
        failed |= bool(critical or regression)
        report["targets"][label] = {
            "found": len(available), "missing": sorted(missing),
            "missing_required": sorted(critical), "unexpected_missing": sorted(regression),
        }
        print(f"{label}: {len(available)}/{len(expected)} lookups in export tables"
              f"; {len(regression)} unexpected absences")
    if args.report:
        args.report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    if failed:
        for label, details in report["targets"].items():
            for message, field in (("required", "missing_required"),
                                   ("unexpected", "unexpected_missing")):
                if details[field]:
                    print(f"{label} missing {message}: {', '.join(details[field])}", file=sys.stderr)
        if args.require_all and missing_targets:
            print(f"Missing release targets: {', '.join(missing_targets)}", file=sys.stderr)
    return int(failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifact", metavar="ID=ARCHIVE", action="append", default=[],
                        help="checksum-pinned upstream archive; see NATIVE-EXPORT-GATE.md")
    parser.add_argument("--linux", metavar=("LIBLINPHONE", "LIBBCTOOLBOX"), type=Path, nargs=2,
                        help="locally built standalone Linux x64 artifacts (hashes recorded)")
    parser.add_argument("--linux-sha256", metavar=("SDK_HASH", "COMPANION_HASH"), nargs=2,
                        help="assert the Linux binaries match the approved release build hashes")
    parser.add_argument("--allow-missing", type=Path, help="reviewed JSON {target: [symbol, ...]}")
    parser.add_argument("--report", type=Path, help="write full JSON evidence")
    parser.add_argument("--require-all", action="store_true", help="fail on untested release slices")
    args = parser.parse_args()
    try:
        return run(args)
    except (BadZipFile, KeyError, OSError, RuntimeError, ValueError) as error:
        parser.exit(2, f"Cannot audit native SDK: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
