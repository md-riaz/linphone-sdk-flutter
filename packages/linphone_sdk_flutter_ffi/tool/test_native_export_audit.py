"""Focused tests of provenance, platform matching and actual native export extraction."""

import argparse
import hashlib
import io
from contextlib import redirect_stderr, redirect_stdout
import json
from pathlib import Path
import platform
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import audit_native_exports as audit


class NativeExportAuditTests(unittest.TestCase):
    def test_mutated_archive_fails_provenance(self):
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "sdk.zip"
            payload = b"original"
            path.write_bytes(payload)
            expected = hashlib.sha256(payload).hexdigest()
            self.assertEqual(audit.require_hash(path, expected), expected)
            path.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                audit.require_hash(path, expected)

    def test_same_cpu_device_and_simulator_do_not_match(self):
        with self.assertRaisesRegex(ValueError, "unexpected primary/companion slice sets"):
            audit.matched(
                {("ios", "arm64"): {"linphone_core_get_version"}},
                {("ios-simulator", "arm64"): {"bctbx_free"}},
                {("ios", "arm64"): "ios-arm64"},
            )

    def test_single_target_cannot_pass_gate(self):
        baseline = json.loads(audit.BASELINE.read_text())
        source = json.loads(audit.CATALOG.read_text())
        known = set(baseline["common_missing_symbols_in_audited_native_binaries"])
        platform_exports = set(source["public_c_functions"]) - known
        helper = set(source["bctoolbox_companions"])
        with TemporaryDirectory() as tmp, patch.object(audit, "require_hash", return_value="0" * 64), patch.object(
            audit, "archive_exports", return_value={"windows-x64": (platform_exports, helper)}
        ), redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            common = {"artifact": ["windows=fixture.zip"], "linux": None, "allow_missing": None,
                      "report": Path(tmp) / "report.json"}
            self.assertEqual(audit.run(argparse.Namespace(**common, require_all=False)), 0)
            self.assertEqual(audit.run(argparse.Namespace(**common, require_all=True)), 1)
            report = json.loads(common["report"].read_text())
            self.assertIn("linux-standalone-x64", report["missing_release_targets"])
            self.assertNotIn("windows-x64", report["missing_release_targets"])

    def test_typed_profile_covers_current_workspace_facade(self):
        facade = (audit.HERE.parent.parent / "linphone_sdk_flutter/lib/src/"
                  "linphone_core_session.dart")
        if not facade.exists():
            self.skipTest("standalone raw SDK package, no Flutter application facade")
        import re
        calls = set(re.findall(r"\b((?:linphone|bctbx)_[a-z_0-9]+)\(", facade.read_text()))
        self.assertIn("linphone_call_send_dtmf", calls)
        self.assertTrue(calls <= audit.TYPED_DESKTOP_REQUIRED, calls - audit.TYPED_DESKTOP_REQUIRED)

    @unittest.skipUnless(platform.system() == "Linux" and shutil.which("cc"), "requires Linux and cc")
    def test_elf_gate_reads_only_dynamic_exports(self):
        with TemporaryDirectory() as tmp:
            source = Path(tmp) / "test.c"
            binary = Path(tmp) / "libfixture.so"
            source.write_text(
                'extern int puts(const char*);\n'
                '__attribute__((visibility("hidden"))) int hidden(void) { return puts("x"); }\n'
                'int linphone_core_start(void) { return hidden(); }\n'
            )
            subprocess.run(["cc", "-fPIC", "-shared", "-o", binary, source], check=True)
            exports, = audit.binary_exports(binary).values()
            self.assertIn("linphone_core_start", exports)
            self.assertNotIn("hidden", exports)
            self.assertNotIn("puts", exports)


if __name__ == "__main__":
    unittest.main()
