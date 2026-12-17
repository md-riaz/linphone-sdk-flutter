#!/usr/bin/env python3
"""Rebuild the raw public Liblinphone 5.5.49 C API bindings with pinned inputs."""

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
from pathlib import Path, PurePosixPath

VERSION = "5.5.49"
REVISION = "2e0df66a7805a1ccb7f4e27dcc6c36de215069b1"
ARCHIVE_SHA256 = "6b284b27f0eb5a4bf97db3f7a65865883359ce5771db1e33bcb7b0eab87f3cde"
ARCHIVE_URL = (
    "https://codeload.github.com/BelledonneCommunications/linphone-sdk/tar.gz/"
    + REVISION
)
INCLUDE_DIRS = (
    "liblinphone/include", "bctoolbox/include", "ortp/include",
    "mediastreamer2/include",
)
PUBLIC_HEADER_SECTIONS = (
    ("ROOT_HEADER_FILES", "linphone"),
    ("C_API_HEADER_FILES", "linphone/api"),
    ("ENUMS_HEADER_FILES", "linphone/enums"),
)
EXCLUDED_HEADER = {
    "linphone/flexi-api-client.h": "C++ API (not C ABI)",
}
EXCLUDED_FUNCTIONS = {
    "linphone_core_enable_logs_with_cb": "callback receives platform-dependent C va_list",
    "linphone_core_set_log_handler": "callback receives platform-dependent C va_list",
}
COMPANION_FUNCTIONS = (
    "bctbx_free", "bctbx_list_get_data", "bctbx_list_next",
)

TOOL = Path(__file__).resolve().parent
PACKAGE = TOOL.parent


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def prepare_headers(archive: Path, destination: Path):
    with archive.open("rb") as data:
        actual = hashlib.file_digest(data, "sha256").hexdigest()
    if actual != ARCHIVE_SHA256:
        raise SystemExit(f"Upstream archive SHA-256 mismatch: {actual}")
    with tarfile.open(archive, "r:gz") as source:
        for member in source:
            path = PurePosixPath(member.name)
            if not member.isfile() or path.is_absolute() or ".." in path.parts:
                continue
            rel = PurePosixPath(*path.parts[1:])
            name = str(rel)
            if (
                name != "liblinphone/include/CMakeLists.txt"
                and not (
                    rel.suffix == ".h"
                    and any(name.startswith(include + "/") for include in INCLUDE_DIRS)
                )
            ):
                continue
            target = destination.joinpath(*rel.parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            with source.extractfile(member) as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst)


def make_entrypoint(headers: Path, output: Path):
    cmake = (headers / "liblinphone/include/CMakeLists.txt").read_text()
    # Start with the SDK's documented C umbrella before any legacy header.
    result = ["linphone/core.h"]
    for name, folder in PUBLIC_HEADER_SECTIONS:
        section = re.search(r"set\(" + name + r"\s+(.*?)\)", cmake, re.S)
        if section is None:
            raise SystemExit(f"SDK install manifest does not contain {name}")
        result.extend(
            f"{folder}/{line.strip()}"
            for line in section.group(1).splitlines()
            if re.fullmatch(r"[\w-]+\.h", line.strip())
        )
    entries = [name for name in dict.fromkeys(result) if name not in EXCLUDED_HEADER]
    output.write_text("".join(f"#include <{name}>\n" for name in entries))
    return entries


def public_symbols(clang: str, entry: Path, flags: list[str], ast_path: Path):
    # The Linux SDK defines LINPHONE_PUBLIC as empty, so mark those annotations
    # before parsing. This distinguishes genuine declarations from dependency or
    # private functions without assuming any name prefix.
    with ast_path.open("w") as target:
        run(
            clang, *flags, '-DLINPHONE_PUBLIC=__attribute__((visibility("default")))',
            "-Xclang", "-ast-dump=json", "-fsyntax-only", str(entry), stdout=target,
        )
    tree = json.loads(ast_path.read_text())
    result = set()
    functions = set()
    for node in tree["inner"]:
        if node["kind"] != "FunctionDecl":
            continue
        functions.add(node["name"])
        if not any(child["kind"] == "VisibilityAttr" for child in node.get("inner", ())):
            continue
        if node.get("variadic", False):
            raise SystemExit(f"Unexpected variadic public C function: {node['name']}")
        result.add(node["name"])
    if len(result) < 3000:
        raise SystemExit(f"Only {len(result)} C API declarations; headers are incomplete")
    if not set(EXCLUDED_FUNCTIONS) <= result:
        raise SystemExit("One or more explicit exclusions are no longer declared")
    if not set(COMPANION_FUNCTIONS) <= functions:
        raise SystemExit("Expected public BCToolbox companion declaration not found")
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--archive", type=Path, help="pre-downloaded pinned upstream tar.gz")
    p.add_argument("--clang", default="clang-19", help="LLVM 19.1.7 clang executable")
    p.add_argument("--libclang", default="auto", help="path to matching libclang; 'auto' scans")
    p.add_argument("--dart", default="dart")
    p.add_argument("--out-dir", type=Path, default=PACKAGE / "lib/src/generated")
    p.add_argument("--work-parent", type=Path, help="scratch storage with at least 400 MB free")
    p.add_argument("--offline", action="store_true", help="only resolve cached Dart packages")
    args = p.parse_args()

    version = run(args.clang, "--version", capture_output=True, text=True).stdout
    if "clang version 19.1.7" not in version:
        raise SystemExit("The reproducible generator requires Clang 19.1.7.")
    clang_resource = run(
        args.clang, "-print-resource-dir", capture_output=True, text=True,
    ).stdout.strip()
    output = args.out_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="linphone-ffigen-", dir=args.work_parent) as work:
        work = Path(work)
        archive = args.archive
        if archive is None:
            archive = work / "linphone-sdk.tar.gz"
            with urllib.request.urlopen(ARCHIVE_URL, timeout=180) as src, archive.open("wb") as dst:
                shutil.copyfileobj(src, dst)
        headers = work / "headers"
        prepare_headers(archive, headers)
        entry = work / "public_api.h"
        entries = make_entrypoint(headers, entry)
        flags = [
            "-x", "c", "-std=gnu11", f"-resource-dir={clang_resource}",
            *(f"-I{headers / include}" for include in INCLUDE_DIRS),
        ]
        public = public_symbols(args.clang, entry, flags, work / "public_ast.json")
        expected = set(COMPANION_FUNCTIONS) | (public - EXCLUDED_FUNCTIONS.keys())
        symbols = work / "symbols.txt"
        symbols.write_text("".join(name + "\n" for name in sorted(expected)))

        # Keep generator dependencies out of the runtime pub workspace.
        generator = work / "ffigen"
        shutil.copytree(TOOL / "ffigen", generator, ignore=shutil.ignore_patterns(".dart_tool"))
        run(
            args.dart, "pub", "get", "--enforce-lockfile",
            *(["--offline"] if args.offline else []), cwd=generator,
        )
        generated = work / "liblinphone_bindings.dart"
        run(
            args.dart, "run", "generate.dart", str(entry), str(symbols),
            str(generated), args.libclang, *flags, cwd=generator,
        )
        catalog = work / "public_api.json"
        catalog.write_text(json.dumps({
            "sdk": VERSION,
            "commit": REVISION,
            "headers": entries,
            "excluded_headers": EXCLUDED_HEADER,
            "excluded_functions": EXCLUDED_FUNCTIONS,
            "bctoolbox_companions": sorted(COMPANION_FUNCTIONS),
            "public_c_functions": sorted(public),
        }, indent=2) + "\n")
        run(
            "python3", str(TOOL / "verify_public_api.py"),
            "--generated", str(generated), "--catalog", str(catalog),
        )
        shutil.copy2(generated, output / generated.name)
        shutil.copy2(catalog, output / catalog.name)


if __name__ == "__main__":
    main()
