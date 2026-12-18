# Versioning

All eight published Dart packages share the same release version. Its
numeric base is the **exact upstream Liblinphone SDK version**, not the
Flutter plugin's age. For a native 5.5.49 pin:

| Package version | Meaning |
|---|---|
| `5.5.49-rc.1` | Unstable release candidate for Liblinphone 5.5.49 |
| `5.5.49` | Stable release on that exact SDK |
| `5.5.49+1`, `5.5.49+2` | Compatible wrapper corrections on the same SDK |

Only change the base after all supported platforms move to the new native
pin and its artifacts and behavior have been validated. Do not disguise a
breaking Dart API change as a wrapper revision. If a breaking change cannot
be avoided, revisit the version policy explicitly before shipping it.
[Pub orders build suffixes](https://pub.dev/packages/pub_semver#semantics);
other SemVer tools may ignore them for ordering, so do not deduce native
compatibility from a version string outside this policy.

The app-facing package depends on its own adapters, platform interface and
FFI package at exact matching versions. Third-party Dart dependencies are
not pinned by this rule. An app still adds only `linphone_sdk_flutter`.

Pub warns that internal exact constraints are narrow. This is expected for
the coordinated native-ABI packages: widening the constraints would let the
solver mix adapters and bindings from different releases. The standard
`pub publish --dry-run` currently exits 65 for packages declaring those
exact sibling pins. Keep reporting the warnings; review them separately
from archive/consumer checks and do not automatically ignore warnings when
publishing.
To inspect the local plugin build without loading native code:

```dart
final info = LinphoneSdk.buildInfo;
// info.packageVersion
// info.pinnedNativeSdkVersion
```

## Prepare a version

1. For a new native release, first follow the
   [SDK upgrade guide](UPGRADING-SDK.md). Do not change only the version
   string; validate the actual artifact hashes for every supported target.
2. Set `nativeSdk` and `package` in `tool/release_version.json`. Run
   `python3 tool/sync_release_version.py --write` from the workspace root.
   This rewrites the release manifests, internal pins, example dependency
   and Dart build metadata. The example application's own version is separate.
3. Add an entry for the candidate to each release CHANGELOG. Keep published
   history intact. Run `python3 tool/sync_release_version.py` and
   `python3 tool/check_sdk_pins.py`. Continue with the
   [release checklist](RELEASE.md). Updating the repository version does not
   create a release, tag, or public publication.
