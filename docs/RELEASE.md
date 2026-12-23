# Release checklist

For maintainers. Every release covers Android, iOS, Windows x64 desktop, macOS
and Linux together; there are no single-platform releases.

[5.5.49-rc.1 is published](https://pub.dev/packages/linphone_sdk_flutter/versions/5.5.49-rc.1).
A source-only release candidate can precede device sign-off. It must disclose the outstanding live checks, pass release package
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
- Verify pub.dev package names and publisher ownership. Each pubspec links the
  public repository, package directory and issue tracker; `check_publish.py`
  verifies those links. Include LICENSE, README,
  CHANGELOG and a runnable app-facing example. Review package archive contents.

Dispatch `apple-build-check.yml` on the candidate branch once GitHub runners
are available. The existing workflow filename permits a feature-branch run
without first merging; it covers Apple, Android and Windows.
Confirm the run's head SHA. GitHub reruns keep the original SHA and ref, so
start a fresh run instead of rerunning an old main-branch attempt. A hosted
failure before job start is not a native build result.

## Managed facade release scope

The first stable release must demonstrate the public [managed softphone flow](SOFTPHONE.md)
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

### Publish an RC from Windows Git Bash

Install [FVM](https://fvm.app/) and Python 3.12 or newer. Use a normal Git
Bash window on the PC where you will open Google sign-in, then install the
Flutter version pinned in [`.fvmrc`](../.fvmrc):

```bash
git -c core.autocrlf=false clone https://github.com/md-riaz/linphone-sdk-flutter.git
cd linphone-sdk-flutter
fvm install
bash tool/publish_rc.sh --check  # optional: no login or upload
bash tool/publish_rc.sh
```

Some Git Bash (mintty) configurations do not expose stdin as a Windows
console. The launcher uses `winpty` when necessary and available. Otherwise,
open Windows Terminal PowerShell in the same checkout and run:

```powershell
py -3 tool/publish_rc.py
```

A successful `--check` does not test interactive input. Review the eight
archives and type the exact RC version to start. Follow Pub's per-package
confirmation prompts. To deliberately publish from a non-interactive terminal,
use the exact candidate version as an explicit guard:

```powershell
py -3 tool/publish_rc.py --non-interactive --confirm-version 5.5.49-rc.2
```

This uses Pub's `--force` only after the script's archive, version, Git-clean,
and hosted-version checks pass; it never uses `--skip-validation`. The first
publish opens or prints
a Google authorization link; open it in the **browser on the same PC**
and choose the intended Google account. Do not paste passwords, codes,
callback URLs, or tokens into chat. Pub manages credentials and reuses
them for the other packages under that local user.

The script uploads in dependency order: platform interface and standalone
FFI package, five native adapters, then the app-facing package. It waits
for each hosted version, rechecks the archive, and requires a dry run with no
warnings. It never forces
publication or bypasses validation on the upload command. A native SDK
binary in a package archive stops the release.

For the next RC, pull the reviewed commit with the new synchronized version
and run the same command. If a run stops halfway, rerun from the same clean
checkout. The script skips an existing version only if the hosted archive
matches by file contents. Do not publish changed files under a version that
is already hosted. Use a checkout without line-ending conversions so the
archives are comparable across machines.

The script tests a new app outside the workspace with a clean cache and no
overrides, confirming that all eight packages resolve from pub.dev. This is
not a native runtime test. Consumers add only `linphone_sdk_flutter`.

Stable releases still require the runtime sign-off above. For future CI
publication, consider pub.dev trusted publishing (OIDC), protected
per-package tags and approval gates. Keep long-lived publishing credentials
out of CI.
