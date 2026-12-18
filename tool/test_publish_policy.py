"""Regressions for the source-only publication gate."""
from io import BytesIO
import unittest

from check_publish import BASE, file_errors, is_binary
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
