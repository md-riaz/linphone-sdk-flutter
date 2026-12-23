# Contributing

Bug reports, device test results and pull requests are welcome. For a new
feature or a change to the public Dart API, open an issue first. Report
vulnerabilities through the [security policy](SECURITY.md).

## Development setup

Use Flutter 3.50.3 (Dart 3.14.3) and Python 3.12 or newer. From the repository
root, run the same checks as CI:

```sh
flutter pub get
python3 tool/generate_android_dart_api.py --check
python3 tool/check_sdk_pins.py
python3 tool/sync_release_version.py
python3 tool/check_managed_types.py
python3 tool/check_managed_wire.py
python3 -m unittest discover -s tool -p "test_publish*.py"
python3 tool/check_publish.py --archives --consumer
python3 tool/test_native_packaging.py
dart format --output=none --set-exit-if-changed packages
flutter analyze
(cd packages/linphone_sdk_flutter_platform_interface && flutter test)
(cd packages/linphone_sdk_flutter && flutter test)
(cd packages/linphone_sdk_flutter/example && flutter test)
(cd packages/linphone_sdk_flutter_ffi && dart test)
```

To run the example, set up the target platform first
([getting started](docs/GETTING-STARTED.md)):

```sh
cd packages/linphone_sdk_flutter/example
flutter run -d <device-id>                                 # softphone
flutter run -d <device-id> -t lib/managed_softphone.dart   # lab client
```

## Guidelines

- Keep Liblinphone handles, JNI types and SDK iteration out of the app-facing
  Dart API.
- Add a contract test at the public Dart API and a host-side test for each
  change in native behavior.
- Change all five adapters together when you change the managed contract. The
  iOS and macOS `ManagedCallControls.swift` files must stay identical.
- Do not edit generated Dart by hand.
- Use synthetic data in tests and examples. Never commit SIP credentials,
  private hostnames, logs, SDK binaries, caches or build output.
- State what you tested and on which platform. A successful build is not a call
  test.

## Maintenance

- [SDK upgrade guide](docs/UPGRADING-SDK.md) for a new Liblinphone version
- [Release checklist](docs/RELEASE.md) and [versioning rules](docs/VERSIONING.md)
- [Runtime test protocol](docs/RUNTIME-VERIFICATION.md) for device testing

## License

The project is licensed under [AGPL-3.0-only](LICENSE). Submit only work that
you can contribute under that license.
