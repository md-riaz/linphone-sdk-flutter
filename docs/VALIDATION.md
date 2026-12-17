# Validation status

These are development checks, not a release certification. Compile or AST
checks do not establish that the app starts, registers, or carries audio.

- Flutter 3.50.3 / Dart 3.14.3: workspace resolved, all five default adapters
  discovered, static analysis clean, four Dart tests passed.
- Platform-interface pub.dev dry-run created a package archive and reported
  pending publication metadata (repository URL) and a dirty working tree at
  the time of the check. Nothing was uploaded.
- The controlled SIP test calls below were not run. No production SIP service
  or credentials were used.

| Target | Verified at source/native dependency level | Native example build | Two-way SIP audio |
|---|---|---|---|
| Android | Exact Maven AAR hash; adapter compiled with Java 17 target against Android API 36 and Flutter; D8 dex passed | Pending | Not run |
| iOS | Exact 5.5.49 SwiftPM tag and manifest, actual SDK API signatures and Swift syntax checked | Needs macOS/Xcode | Not run |
| Windows x64 | Official ZIP verified and CMake provisioning exercised; adapter cross-compiled and 59 SDK symbols verified | Needs Flutter/MSVC on Windows | Not run |
| macOS | Exact 5.5.49 SwiftPM tag and manifest; universal XCFramework slice, SDK API signatures and Swift syntax checked | Needs macOS/Xcode | Not run |
| Linux | Exact headers, GTK and Flutter embedder; C++ compile and shared-plugin link passed with an official JNI test build; 14 native contract assertions passed | Pending | Not run |

The Linux link fixture was a vendor JNI build, not a valid standalone desktop test runtime. The packaged setup uses a separate non-JNI upstream source build.

Before release, use [the release checklist](RELEASE.md). Don't advertise OS or
architecture coverage outside the set actually verified on the target hardware.

The manually triggered `Apple native build check` GitHub Actions workflow is
prepared but unrun. It builds the macOS example on Apple Silicon and Intel,
plus an unsigned iOS example. It cannot sign a distribution or certify
physical microphone and two-way audio behavior.
