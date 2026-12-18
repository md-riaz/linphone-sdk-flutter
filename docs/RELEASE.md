# Release checklist

The first public release is one coordinated release for Android, iOS,
Windows x64 desktop, macOS and Linux. There is no Android-only first release.

A source-only public RC can precede the device sign-off if explicitly
approved. It must disclose the outstanding live checks, pass release package
checks, and use the same upstream pins as the proposed stable release.
The full runtime protocol still gates stable publication.

## Before live testing

Follow [Versioning](VERSIONING.md) for the coordinated package release and
native SDK pin. Keep an unvalidated candidate on the `-rc.N` version line.

- Pin one upstream SDK release on all five platforms. Record origin,
  revision, digest or SwiftPM checksum, linked module licenses and notices.
  Validate claimed minimum OS versions and architectures before claiming
  tested support. Publish wrapper sources, not native SDK artifacts. Keep
  fetches on the official pinned endpoints listed in [provenance](PROVENANCE.md).
- Build the example from a clean checkout on each native toolchain. Check
  package discovery, fresh SDK install, desktop runtime library loading,
  Apple signing/entitlements and Android permission handling.
- Run the [native export audit](../packages/linphone_sdk_flutter_ffi/tool/NATIVE-EXPORT-GATE.md)
  against the exact release artifacts. Verify the Android Java catalog and
  typed Dart generation. Run the actual SDK Core smoke test on each host;
  cover event delivery and cleanup separately from SDK symbol availability.
- Verify installed-package use, not only workspace resolution. Replace
  git/path overrides with hosted version constraints for publishing.
- Verify pub.dev package names and publisher ownership; add final repo,
  documentation and issue links only when publicly reachable. Omit private
  repo/support URLs from pub metadata. Include LICENSE, README,
  CHANGELOG and a runnable app-facing example. Review package archive contents.

Dispatch `apple-build-check.yml` on the candidate branch once GitHub runners
are available. The existing workflow filename permits a feature-branch run
without first merging; on the candidate it covers Apple, Android and Windows.
Confirm the run's head SHA. GitHub reruns keep the original SHA and ref, so
start a fresh run instead of rerunning an old main-branch attempt. A hosted
failure before job start is not a native build result.

## Managed facade release scope

The first release must demonstrate the public [managed softphone flow](SOFTPHONE.md)
without using expert bindings: call control for addressed calls, DTMF, audio
routing, local DND, explicit ordinary-call WAV recording, blind and attended
transfer, and a local audio conference. Applications still own UI, persisted
history, storage policy and background service integration. A capability
advertisement or successful build is not a pass for a native behavior.

## Device and media sign-off

Before the stable release, complete the [runtime protocol](RUNTIME-VERIFICATION.md) on all five targets
at the candidate SHA. Do not promote a successful compile, export audit,
fixture test or offline Core smoke into a claim about real SIP audio.

## Publication

Run `python3 tool/check_publish.py --dry-run --consumer` with the pinned
Flutter SDK on PATH and Python 3.12+. This runs Pub validation, inspects the generated local
archives and resolves a blank Flutter consumer using temporary local
overrides. If the public registry is unreachable, use `--archives --consumer`
for the offline archive and consumer checks only. Neither mode uploads a
package or proves hosted dependency resolution.

1. After the checks pass and publication is approved, publish in dependency order: platform interface and standalone FFI package, then
   five native adapters, then the app-facing package. First-time dependent-package
   validation can flag siblings not yet on the public registry; don't push a partial public release just
   to test it.
2. Submit the first version of each package manually under the approved
   publisher; verify resolution from a blank Flutter app. Only release the
   app-facing package after all native packages are available.
3. For subsequent releases, configure pub.dev trusted publishing (OIDC) and protected per-package tags such as
   `linphone_sdk_flutter_windows-v{{version}}`. Require a green matrix
   and an approval gate; keep long-lived publishing credentials out of CI.
