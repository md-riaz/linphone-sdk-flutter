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

The app-facing package and its adapters accept only sibling releases built
against the same exact native SDK. For RC 1 the range is
`>=5.5.49-rc.1 <5.5.50-0`. The upper bound excludes even prereleases of
the next SDK. Compatible wrapper fixes on the same SDK can resolve together;
do not make breaking sibling API changes within that range. The native SDK
pin itself remains exact on all targets. Apps add only `linphone_sdk_flutter`.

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
