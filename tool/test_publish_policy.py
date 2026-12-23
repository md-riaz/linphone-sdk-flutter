"""Regressions for the source-only publication gate."""
from io import BytesIO
import unittest

from check_publish import (
    BASE, ORDER, PROJECT_URL, ROOT, file_errors, has_non_hosted_dependency, is_binary,
    metadata_errors,
)
from sync_release_version import sibling_constraint


class PublishPolicyTest(unittest.TestCase):
    def test_extensionless_native_binary_or_archive(self):
        for signature in (b"\x7fELF", b"\xfe\xed\xfa\xcf", b"!<arch>\n",
                          b"PK\x03\x04", b"\x1f\x8b", b"\x00asm"):
            with self.subTest(signature=signature):
                self.assertTrue(is_binary(BytesIO(signature + b"more content")))

    def test_extensionless_pe_and_text_starting_with_mz(self):
        pe = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0"
        self.assertTrue(is_binary(BytesIO(pe)))
        self.assertFalse(is_binary(BytesIO(b"MZ text is not a PE file")))
        self.assertFalse(is_binary(BytesIO(b"// Portable source code\n")))

    def test_archive_names_still_reject_native_outputs(self):
        entries = ("vendor/liblinphone.so.11", "sdk/Linphone.xcframework/Info.plist")
        for entry in entries:
            self.assertIn(f"local, sensitive or binary file: {entry}", file_errors(BASE, entries))

    def test_next_native_sdk_prereleases_are_outside_our_range(self):
        self.assertEqual(sibling_constraint("5.5.49", "5.5.49-rc.1"),
                         "'>=5.5.49-rc.1 <5.5.50-0'")

    def test_screenshot_paths_do_not_hide_or_look_like_local_dependencies(self):
        shots = "screenshots:\n  - description: A call\n    path: example/a.png\n"
        hosted = "dependencies:\n  ffi: ^2.2.0\n"
        self.assertFalse(has_non_hosted_dependency(hosted + shots))
        for source in ("path: ../ffi", "git: https://example.com/ffi.git"):
            local = f"dependencies:\n  ffi:\n    {source}\n"
            self.assertTrue(has_non_hosted_dependency(local + shots))
            self.assertTrue(has_non_hosted_dependency(shots + local))

    def test_every_package_links_to_its_own_public_source(self):
        for package in ORDER:
            with self.subTest(package=package):
                spec = (ROOT / "packages" / package / "pubspec.yaml").read_text()
                self.assertEqual(metadata_errors(package, spec), [])

    def test_missing_wrong_or_duplicate_project_links_are_rejected(self):
        spec = (f"homepage: {PROJECT_URL}\n"
                f"repository: {PROJECT_URL}/tree/main/packages/{BASE}\n"
                f"issue_tracker: {PROJECT_URL}/issues\n")
        self.assertEqual(metadata_errors(BASE, spec), [])
        self.assertEqual(len(metadata_errors(BASE, "")), 3)
        # A valid link to a sibling package is still wrong for this package.
        self.assertEqual(len(metadata_errors(BASE + "_ffi", spec)), 1)
        self.assertEqual(len(metadata_errors(BASE, spec + "homepage: https://example.com\n")), 1)
        self.assertEqual(len(metadata_errors(BASE, spec.replace("homepage:", "# homepage:"))), 1)
