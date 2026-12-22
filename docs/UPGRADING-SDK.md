# Upgrading Liblinphone

Keep the application API stable when changing SDKs. The managed `LinphoneSdk`
facade owns no vendor-specific types; native adapters own the Core, iteration
and callbacks. The expert APIs are versioned bindings, not a second SIP engine.
An app using the managed API should not need to change for an upstream bump
unless the supported behavior genuinely changes.

1. Record the official release tag, commit and source/license information.
   Update all five native adapters and the [provenance table](PROVENANCE.md)
   together, including SDK/runtime guards, Android AAR hash, Apple SwiftPM
   manifests and minimum OS versions, Windows ZIP hash, and Linux submodule
   pin. Do not bundle SDK binaries in a pub archive as part of a bump.
2. Regenerate the [C bindings and declaration catalog](../packages/linphone_sdk_flutter_ffi/tool/README.md)
   from the new headers. Regenerate the Android Java catalog from the exact AAR
   with `generate_android_public_sdk.py` in the Android package's `tool/`
   directory. From the repo root regenerate the typed facade:
   `python3 tool/generate_android_dart_api.py`. Do not hand-edit generated Dart.
3. Review the API diff, in particular changed listener signatures, ownership,
   nullability, required and optional exports, and resources. Audit actual
   binaries with the [native export gate](../packages/linphone_sdk_flutter_ffi/tool/NATIVE-EXPORT-GATE.md).
   Record unavailable symbols or platform features rather than silently stubbing
   them. Keep optional expert APIs out of the managed facade.
4. Run `python3 tool/check_sdk_pins.py` and the workspace checks, validate the
   publication archives, then repeat the [runtime verification](RUNTIME-VERIFICATION.md) on the intended candidate.
   Document behavior changes in release notes. The package version uses the
   new SDK version as its base; follow the [version rules](VERSIONING.md).

Use the [release manifest and version rules](VERSIONING.md) to synchronize
the eight Dart packages after native pins have been updated.
