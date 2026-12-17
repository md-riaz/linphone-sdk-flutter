#!/usr/bin/env python3
"""Cross-check facade operation names against Dart and five host adapters."""
from pathlib import Path
import json

PACKAGES = Path(__file__).resolve().parents[1] / "packages"
BASE = "linphone_sdk_flutter"
spec = json.loads((PACKAGES / BASE / "doc/managed-contract.json").read_text())
operations = {spec["capabilityMethod"]}
for group in spec["capabilities"].values():
    operations.update(group)
roots = {
    "Dart": (PACKAGES / f"{BASE}_platform_interface/lib", "*.dart"),
    "Android": (PACKAGES / f"{BASE}_android/android/src/main/java", "*.java"),
    "iOS": (PACKAGES / f"{BASE}_ios/ios", "*.swift"),
    "macOS": (PACKAGES / f"{BASE}_macos/macos", "*.swift"),
    "Linux": (PACKAGES / f"{BASE}_linux/linux", "*.cc"),
    "Windows": (PACKAGES / f"{BASE}_windows/windows", "*.cpp"),
}
missing = []
for name, (root, suffix) in roots.items():
    texts = "\n".join(p.read_text() for p in root.rglob(suffix))
    for operation in sorted(operations):
        if f"'{operation}'" not in texts and f'"{operation}"' not in texts:
            missing.append(f"{name}: {operation}")
apple_helpers = [next(roots[host][0].rglob("ManagedCallControls.swift")) for host in ("iOS", "macOS")]
if apple_helpers[0].read_bytes() != apple_helpers[1].read_bytes():
    missing.append("Shared iOS/macOS managed control sources differ")
if missing:
    raise SystemExit("Missing managed operation handlers/dispatch names:\n" + "\n".join(missing))
print(f"PASS managed wire names: {len(operations)} operations across Dart and five adapters.")
