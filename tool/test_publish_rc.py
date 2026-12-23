from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
import tarfile
import unittest
from unittest.mock import patch

import publish_rc as rc


def archive(content, name="README.md", mtime=0):
    output = BytesIO()
    with tarfile.open(fileobj=output, mode="w:gz") as tar:
        member = tarfile.TarInfo(name)
        member.size = len(content)
        member.mtime = mtime
        tar.addfile(member, BytesIO(content))
    return output.getvalue()


class PublishRcTest(unittest.TestCase):
    def test_noninteractive_publish_requires_explicit_confirmation(self):
        with patch.object(rc, "clean_head") as clean_head:
            with self.assertRaisesRegex(ValueError, "--confirm-version"):
                rc.run(False, non_interactive=True)
            clean_head.assert_not_called()

    def test_confirm_publication_requires_exact_version(self):
        existing = set()
        with self.assertRaisesRegex(ValueError, "--confirm-version 5.5.49-rc.2"):
            rc.confirm_publication("5.5.49-rc.2", existing, True, "5.5.49-rc.1")
        self.assertTrue(rc.confirm_publication("5.5.49-rc.2", existing, True, "5.5.49-rc.2"))

    def test_interactive_publish_requires_terminal(self):
        with patch.object(rc.sys.stdin, "isatty", return_value=False):
            with self.assertRaisesRegex(ValueError, "--non-interactive"):
                rc.confirm_publication("5.5.49-rc.2", set(), False, None)

    def test_dry_run_requires_zero_warnings(self):
        missing_links = (
            "Package validation found the following potential issue:\n"
            '* It\'s strongly recommended to include a "homepage" or '
            '"repository" field in your pubspec.yaml\n'
            "The server may enforce additional checks.\n\nPackage has 1 warning.\n")
        self.assertTrue(rc.acceptable_dry_run(0, "Package has 0 warnings."))
        self.assertFalse(rc.acceptable_dry_run(65, missing_links))
        self.assertFalse(rc.acceptable_dry_run(0, missing_links))
        self.assertFalse(rc.acceptable_dry_run(65, "Package has 0 warnings."))
        self.assertFalse(rc.acceptable_dry_run(0, "Package has 10 warnings."))
        self.assertFalse(rc.acceptable_dry_run(0, "unexpected successful output"))

    def test_fvm_toolchain_uses_project_sdk(self):
        with TemporaryDirectory() as directory:
            bin_dir = Path(directory) / ".fvm" / "flutter_sdk" / "bin"
            bin_dir.mkdir(parents=True)
            for name in ("flutter", "dart"):
                (bin_dir / name).touch()
            with patch.object(rc, "ROOT", Path(directory)):
                self.assertEqual(rc.fvm_toolchain(),
                                 (str(bin_dir / "flutter"), str(bin_dir / "dart")))
            for name in ("flutter.bat", "dart.bat"):
                (bin_dir / name).touch()
            with patch.object(rc, "ROOT", Path(directory)):
                self.assertEqual(rc.fvm_toolchain(),
                                 (str(bin_dir / "flutter.bat"), str(bin_dir / "dart.bat")))

    def test_fvm_toolchain_requires_both_commands(self):
        with TemporaryDirectory() as directory:
            bin_dir = Path(directory) / ".fvm" / "flutter_sdk" / "bin"
            bin_dir.mkdir(parents=True)
            (bin_dir / "flutter").touch()
            with patch.object(rc, "ROOT", Path(directory)):
                self.assertIsNone(rc.fvm_toolchain())

    def test_publish_graph(self):
        self.assertEqual(len(rc.ORDER), 8)
        for index, name in enumerate(rc.ORDER):
            self.assertLessEqual(set(rc.DEPS[name]), set(rc.ORDER[:index]))
        self.assertEqual(rc.DEPS[rc.BASE], rc.ORDER[:-1])

    def test_archive_equivalence_ignores_metadata_not_source_changes(self):
        local = archive(b"original", mtime=1)
        self.assertEqual(rc.members(local), rc.members(archive(b"original", mtime=2)))
        self.assertNotEqual(rc.members(local), rc.members(archive(b"changed", mtime=1)))

    def test_resume_rejects_unrelated_package_under_same_version(self):
        bad = archive(b"different")
        with TemporaryDirectory() as directory:
            local = Path(directory) / "source.tar.gz"
            local.write_bytes(archive(b"original"))
            with patch.object(rc, "request", return_value=bad):
                with self.assertRaisesRegex(ValueError, "differs from this checkout"):
                    rc.verify_existing(rc.BASE, "5.5.49-rc.1",
                                       {"archive_sha256": rc.sha256(bad).hexdigest()}, local)
                with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                    rc.verify_existing(rc.BASE, "5.5.49-rc.1", {}, local)

    def test_registry_absence_and_unexpected_id(self):
        with patch.object(rc, "request", return_value=None):
            self.assertIsNone(rc.hosted_version(rc.BASE, "5.5.49-rc.1"))
        with patch.object(rc, "request", return_value=b'{"version":"wrong"}'):
            with self.assertRaisesRegex(ValueError, "Unexpected registry metadata"):
                rc.hosted_version(rc.BASE, "5.5.49-rc.1")


if __name__ == "__main__":
    unittest.main()
