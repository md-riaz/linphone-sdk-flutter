# Contributing

Use Flutter 3.50.3 (Dart 3.14.3) for the current workspace. From the root:

```sh
flutter pub get
python3 tool/generate_android_dart_api.py --check
python3 tool/check_sdk_pins.py
dart format --output=none --set-exit-if-changed packages
flutter analyze --no-pub
(cd packages/linphone_sdk_flutter_platform_interface && flutter test --no-pub)
(cd packages/linphone_sdk_flutter && flutter test --no-pub)
(cd packages/linphone_sdk_flutter_ffi && dart test)
```

Keep app-facing Dart free of Liblinphone handles, JNI types and SDK iteration.
Prefer a contract test at the public Dart API and a host-side test for each
native behavior change. In tests and examples use synthetic data. Never commit
SIP credentials, private hostnames, logs, SDK binaries, caches or build output.

For version bumps, follow the [SDK upgrade guide](docs/UPGRADING-SDK.md).
For release-only work, follow the [release checklist](docs/RELEASE.md) and
[device test protocol](docs/RUNTIME-VERIFICATION.md).
