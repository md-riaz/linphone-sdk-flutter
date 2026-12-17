# Regenerate and audit the raw Liblinphone bindings

The raw type signatures come from the Linphone SDK's **5.5.49** C
headers at commit `2e0df66a7805a1ccb7f4e27dcc6c36de215069b1`. The
generator reads the installed public-header list from the tagged
`liblinphone/include/CMakeLists.txt` rather than asking a model to recreate
function signatures. It uses Clang's native type information and matches each
`LINPHONE_PUBLIC` function to its exact C symbol. An independently checked
catalog lists every declaration and exception.

## Reproduction

Run on a Linux x64 build host with Python 3.11+, Dart 3.14, and
Clang/libclang **19.1.7**:

```sh
python3 tool/generate_bindings.py \
  --clang clang-19 \
  --libclang /usr/lib/llvm-19/lib/libclang.so.1
python3 tool/verify_public_api.py
```

The generator downloads the exact source commit and checks the archive's
SHA-256 before extracting only the relevant headers. Pass
`--archive /path/to/linphone-sdk.tar.gz` to reuse a pre-fetched archive or
`--offline` to resolve the locked generator dependencies from a local Dart
cache. The standalone generator uses FFIgen **23.0.0**. Generator dependencies
are kept out of the plugin's runtime workspace. The generated Dart source is
committed as text; SDK binaries and headers are not included in the package.

## Coverage and portability

- **3,857** annotated public C function declarations found. **3,855** get raw
  Dart methods. Three BCToolbox companion methods for SDK allocation and
  borrowed list access give **3,858** lazy native symbol lookups in total.
- `linphone_core_enable_logs_with_cb` and `linphone_core_set_log_handler` are
  excluded because their callbacks take C `va_list`, whose representation
  differs between target ABIs. Use the logging-service message callbacks,
  which provide an already formatted C string, for new integrations.
- Header macros, inline-only helpers, C++ methods such as
  `flexi-api-client.h`, and unannotated implementation symbols are not exported
  C functions and are not generated. This includes the C++ convenience APIs
  and features from separate SDK libraries. Public C enum values are
  preserved as numeric constants, not Dart enum indices.
- ABI input is the platform-neutral installed C headers; the raw generator
  uses Dart FFI's ABI-specific C primitive types where applicable and an
  explicit `time_t` map for the supported SDK builds. SDK types reached only
  through a pointer normally remain opaque; several documented public
  structs have portable layouts and are emitted as structs. No host layout is
  assumed for libc's opaque `FILE`, mutex, or SDK object pointers.
- The FFI layer does not change reference ownership or synchronization.
  Consult the tagged SDK documentation before using pointers, callbacks or
  functions that affect the SDK's internal worker threads. A C function
  declaration or export is not proof that its feature is compiled in or works.
- Native binaries can omit SDK-declared symbols. Each binding resolves lazily
  so one absent symbol never makes the whole library unloadable. Consult
  `export_audit_5_5_49.json` for the artifacts checked, and test the build you
  distribute. Each audited Android ABI, Windows x64 binary, five Apple
  device/simulator/desktop slices and Ubuntu JNI binary exposes 3,841 of the
  3,858 generated symbols; the same 17 declarations are absent from each.
  The Ubuntu JNI artifact is useful for symbol comparison, **not** as a
  standalone Linux runtime.

To compare real platform exports, put one exact name per line in a text file
(e.g. `nm -D --defined-only` for ELF, Mach-O exports or the PE export table)
and use:

```sh
python3 tool/verify_public_api.py --exports target=/path/to/exports.txt
```

Combine Liblinphone and BCToolbox symbol lists when they are separate libraries.
Exports are not a substitute for a device call or a 5-platform release gate.
