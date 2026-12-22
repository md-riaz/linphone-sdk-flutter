# Native SDK provenance

This project wraps the official Liblinphone **5.5.49** release, not a fork. The
upstream Git tag identifies the SDK source at commit `2e0df66a7805a1ccb7f4e27dcc6c36de215069b1`.
Linux builds that Git revision directly; Apple resolves the official SwiftPM
Git release tags. Android and Windows consume the matching vendor artifacts
from their official hosts, not a build or mirror we publish.

| Target | Source and integrity |
|---|---|
| Android | [Belledonne Maven](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/), AAR SHA-256 `8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1` |
| iOS | [SwiftPM release manifest](https://download.linphone.org/releases/ios/spm/linphone-sdk-swift-ios-5.5.49/Package.swift), version pinned to 5.5.49 and XCFramework SHA-256 values verified by SwiftPM during resolution |
| macOS | [SwiftPM release manifest](https://download.linphone.org/releases/macos/sdk/spm/linphone-sdk-swift-macos-5.5.49/Package.swift), version pinned to 5.5.49 and XCFramework SHA-256 values verified by SwiftPM during resolution |
| Windows x64 | [Upstream Windows archive](https://download.linphone.org/releases/windows/sdk/linphone-sdk-win64-5.5.49.zip), archive SHA-256 `344739b49a92f1c4be63a20b3eb6b6f65ca37e9dfec804b6730b0b1c688325e8`, enforced in CMake |
| Linux | [Upstream source](https://gitlab.linphone.org/BC/public/linphone-sdk/-/tree/5.5.49), checkout verified at `2e0df66a7805a1ccb7f4e27dcc6c36de215069b1` plus its submodule pins |

The Android POM's license metadata labels GPLv3 while the corresponding
[SDK source tag includes AGPLv3](https://github.com/BelledonneCommunications/linphone-sdk/blob/5.5.49/LICENSE.txt).
Check the exact distributed artifact and its component notices before shipping
a binary app. Pinning is not a substitute for reviewing distribution rights.
No native SDK binary is part of the source distribution.

The public Dart API design was informed by the Siprix SDK. No Siprix code or
binaries are used.
