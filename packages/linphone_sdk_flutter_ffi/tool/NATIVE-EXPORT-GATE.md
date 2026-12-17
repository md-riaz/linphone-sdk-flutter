# Native export coverage gate (Liblinphone 5.5.49)

`verify_public_api.py` checks that generated Dart declarations cover the
pinned installed C header catalog. `audit_native_exports.py` goes one step
further: compare those declarations with the **actual binary export tables**
of each target, without loading or executing any SDK code. It extracts only
required library members, with no archive paths written to the filesystem.

Use Python 3.11+ and install the pinned LIEF parser in a dedicated virtual
environment:

```sh
python3 -m venv /tmp/linphone-native-audit
. /tmp/linphone-native-audit/bin/activate
python -m pip install -r tool/native_audit_requirements.txt
python -B -m unittest discover -s tool -p test_native_export_audit.py
```

## Inputs

- `android-aar`, `windows` and optional `linux-upstream-ubuntu-java` IDs use
  the published URL and SHA-256 in `export_audit_5_5_49.json`. Java/JNI exports
  are informational; the JAR does not satisfy standalone Linux coverage.
- `ios-linphone`, `ios-bctoolbox`, `macos-linphone` and `macos-bctoolbox`
  refer to the two framework ZIPs advertised in each pinned vendor manifest:
  [iOS 5.5.49](https://download.linphone.org/releases/ios/spm/linphone-sdk-swift-ios-5.5.49/Package.swift)
  and
  [macOS 5.5.49](https://download.linphone.org/releases/macos/sdk/spm/linphone-sdk-swift-macos-5.5.49/Package.swift).
  Pass full, checksum-matching ZIPs, not sparse/ranged extracts.
- `--linux` selects the two actual **non-JNI** shared libraries from the
  standalone pinned x64 SDK **build you intend to distribute**. Record that
  build's source commit, CMake options, dependent libraries and environment
  separately. The command records both binary SHA-256 hashes, not the source
  build provenance. Use `--linux-sha256 SDK_HASH COMPANION_HASH` to compare
  binaries to an approved build. An ELF with `JNI_OnLoad` is rejected here.

Example pre-release run from this package directory, with SDK files already
downloaded and the local release SDK compiled:

```sh
python tool/verify_public_api.py
python tool/audit_native_exports.py --require-all \
  --artifact android-aar=/sdk/linphone-sdk-android-5.5.49.aar \
  --artifact windows=/sdk/linphone-sdk-win64-5.5.49.zip \
  --artifact ios-linphone=/sdk/ios/linphone.xcframework.zip \
  --artifact ios-bctoolbox=/sdk/ios/bctoolbox.xcframework.zip \
  --artifact macos-linphone=/sdk/macos/linphone.xcframework.zip \
  --artifact macos-bctoolbox=/sdk/macos/bctoolbox.xcframework.zip \
  --linux /sdk/linux/lib/liblinphone.so.10 /sdk/linux/lib/libbctoolbox.so.1 \
  --report /tmp/linphone-release-native-exports.json
```

Omit `--require-all` to audit a selected target. Required Core and BCToolbox
helpers may never be absent. Desktop audits also require every raw function
used by the typed Linux/Windows session. The existing reviewed baseline covers the
shared missing declarations in the pinned binary distributions. For a custom
Linux build or other measured exceptions, review the report, then pass
`--allow-missing` with a JSON object mapping target labels to the precisely
reviewed symbols. New or unreviewed absences fail even when a known optional
symbol is absent too. Use the full matrix flag for release; this gate expects
four Android ABIs, one Windows x64, one standalone Linux x64, iOS arm64,
iOS simulator arm64 and x64, and macOS arm64 and x64. These are audit targets,
not statements of Flutter/device support for each ABI.

## Separate runtime/device gates

Export parity is not ABI calling-convention, dependency loading, callback
safety, or functionality parity. After this gate, reproduce a load/version
probe on every supported target; compile and smoke-test Core creation and
cleanup through the actual host; independently test SIP registration,
incoming/outgoing calls, two-way audio, and the lifecycle/permissions.
SIP outcomes and optional feature support should be reported independently
from the number of generated C functions.
