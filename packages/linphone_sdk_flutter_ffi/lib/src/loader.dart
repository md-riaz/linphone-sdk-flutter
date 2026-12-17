import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'generated/liblinphone_bindings.dart';

/// ABI version used to generate these bindings. A version match is not a
/// guarantee that the binary exports all optional features of the SDK.
const linphonePinnedVersion = '5.5.49';

/// Result of the native library version probe.
final class LinphoneRuntimeInfo {
  const LinphoneRuntimeInfo({
    required this.version,
    required this.origin,
    required this.hasJniEntrypoint,
  });

  /// Actual return value of the loaded library's `linphone_core_get_version`.
  final String version;

  /// Absolute library path, loader soname, or the linked Apple process.
  final String origin;

  /// This binary exports `JNI_OnLoad` and may require a host JVM/JNI setup.
  final bool hasJniEntrypoint;
}

/// Failure to find, open, or validate a trusted native Liblinphone binary.
final class LinphoneLoadException implements Exception {
  LinphoneLoadException(this.message, [Iterable<String> attempts = const []])
    : attempts = List.unmodifiable(attempts);

  final String message;
  final List<String> attempts;

  @override
  String toString() {
    final details = attempts.isEmpty ? '' : '\n  ${attempts.join('\n  ')}';
    return 'LinphoneLoadException: $message$details';
  }
}

typedef _LoadedLinphone = ({
  LinphoneRuntimeInfo info,
  _LinphoneSymbolResolver resolver,
});

final _loaded = Expando<_LoadedLinphone>('Liblinphone runtime');

/// Open the native SDK without starting or configuring a Liblinphone core.
///
/// [libraryPath], when supplied, is the only file tried and must be absolute.
/// [assetRoot] is an optional trusted absolute SDK or app-bundle directory;
/// when supplied no process/system search is used. Do not supply both.
///
/// On Android, the host still needs the matching upstream AAR and the SDK's JNI
/// and application-context bootstrap. Calling this function does not perform
/// that bootstrap. Flutter callers should use the plugin's native preparation
/// entry point before using APIs that depend on application context.
///
/// The chosen library is kept alive by the returned bindings. This does not
/// check symbol availability for optional SDK features. Pointers and callbacks
/// are subject to the SDK's native ownership and thread rules.
LiblinphoneBindings openLinphoneBindings({
  String? libraryPath,
  String? assetRoot,
}) {
  final platform = _currentPlatform();
  if (platform == LinphoneLoaderPlatform.windows &&
      ffi.Abi.current() != ffi.Abi.windowsX64) {
    throw LinphoneLoadException(
      'The pinned Windows SDK is x64. Run an x64 Flutter app.',
    );
  }

  final candidates = linphoneLibraryCandidates(
    platform: platform,
    executable: Platform.resolvedExecutable,
    libraryPath: libraryPath,
    assetRoot: assetRoot,
  );
  final attempts = <String>[];
  for (final candidate in candidates) {
    final ffi.DynamicLibrary library;
    try {
      if (candidate.kind == LinphoneLibraryKind.file &&
          !File(candidate.origin).existsSync()) {
        attempts.add('${candidate.origin}: not found.');
        continue;
      }
      library = switch (candidate.kind) {
        LinphoneLibraryKind.process => ffi.DynamicLibrary.process(),
        LinphoneLibraryKind.file
            when platform == LinphoneLoaderPlatform.windows =>
          _openWindowsLibrary(candidate.origin),
        _ => ffi.DynamicLibrary.open(candidate.origin),
      };
    } on Exception catch (error) {
      attempts.add('${candidate.origin}: $error');
      continue;
    } on ArgumentError catch (error) {
      attempts.add('${candidate.origin}: $error');
      continue;
    } on UnsupportedError catch (error) {
      attempts.add('${candidate.origin}: $error');
      continue;
    }

    if (!library.providesSymbol('linphone_core_get_version')) {
      attempts.add('${candidate.origin}: no linphone_core_get_version export.');
      if (candidate.kind == LinphoneLibraryKind.process) {
        // A framework may be linked privately instead of exported globally.
        continue;
      }
      library.close();
      throw LinphoneLoadException(
        'The selected native file is not a usable Liblinphone SDK.',
        attempts,
      );
    }

    final String version;
    try {
      version = _readVersion(library);
      checkLinphoneRuntimeVersion(version, candidate.origin);
    } on LinphoneLoadException {
      if (candidate.kind != LinphoneLibraryKind.process) library.close();
      // Never load a second SDK to compensate for an incompatible loaded one.
      rethrow;
    }

    final resolver = _LinphoneSymbolResolver(
      library: library,
      candidate: candidate,
      platform: platform,
      executable: Platform.resolvedExecutable,
    );
    final bindings = LiblinphoneBindings.fromLookup(resolver.lookup);
    _loaded[bindings] = (
      info: LinphoneRuntimeInfo(
        version: version,
        origin: candidate.origin,
        hasJniEntrypoint: library.providesSymbol('JNI_OnLoad'),
      ),
      resolver: resolver,
    );
    return bindings;
  }

  throw LinphoneLoadException(
    'Could not open Liblinphone $linphonePinnedVersion. Install the pinned '
    'native SDK as documented for ${platform.name}, or provide an absolute '
    'libraryPath to a trusted installation.',
    attempts,
  );
}

/// Inspect a library opened by [openLinphoneBindings].
///
/// Bindings built directly from a caller-provided [ffi.DynamicLibrary] are not
/// probed by this loader and do not have this metadata.
LinphoneRuntimeInfo linphoneRuntimeInfo(LiblinphoneBindings bindings) =>
    _lookupLoaded(bindings).info;

/// Check whether the loaded SDK provides an optional native symbol.
///
/// This does not call the symbol or validate argument types. A BCToolbox probe
/// may open its matching companion image, but never another Liblinphone SDK.
bool linphoneHasSymbol(LiblinphoneBindings bindings, String name) =>
    _lookupLoaded(bindings).resolver.providesSymbol(name);

_LoadedLinphone _lookupLoaded(LiblinphoneBindings bindings) =>
    _loaded[bindings] ??
    (throw ArgumentError(
      'This binding was not created by openLinphoneBindings.',
    ));

String _readVersion(ffi.DynamicLibrary library) {
  final getVersion = library
      .lookupFunction<
        ffi.Pointer<ffi.Uint8> Function(),
        ffi.Pointer<ffi.Uint8> Function()
      >('linphone_core_get_version');
  final bytes = getVersion();
  if (bytes == ffi.nullptr) {
    throw LinphoneLoadException('Liblinphone returned a null SDK version.');
  }
  final version = <int>[];
  for (var i = 0; i < 96; i++) {
    final byte = bytes[i];
    if (byte == 0) return ascii.decode(version);
    if (byte < 0x20 || byte > 0x7e) break;
    version.add(byte);
  }
  throw LinphoneLoadException('Liblinphone returned an invalid SDK version.');
}

void checkLinphoneRuntimeVersion(String version, String origin) {
  if (version != linphonePinnedVersion) {
    throw LinphoneLoadException(
      'Liblinphone at $origin reports "$version"; this binding is pinned to '
      '$linphonePinnedVersion.',
    );
  }
}

// Make the path policy testable without constructing a native library handle.
enum LinphoneLoaderPlatform { windows, linux, android, ios, macos }

enum LinphoneLibraryKind { file, soname, process }

typedef LinphoneLibraryCandidate = ({LinphoneLibraryKind kind, String origin});

List<LinphoneLibraryCandidate> linphoneLibraryCandidates({
  required LinphoneLoaderPlatform platform,
  required String executable,
  String? libraryPath,
  String? assetRoot,
}) {
  if (libraryPath != null && assetRoot != null) {
    throw ArgumentError('Supply libraryPath or assetRoot, not both.');
  }

  final windows = platform == LinphoneLoaderPlatform.windows;
  LinphoneLibraryCandidate file(Uri uri) => (
    kind: LinphoneLibraryKind.file,
    origin: uri.toFilePath(windows: windows),
  );
  LinphoneLibraryCandidate soname(String name) =>
      (kind: LinphoneLibraryKind.soname, origin: name);
  const process = (kind: LinphoneLibraryKind.process, origin: 'Apple process');
  if (libraryPath != null) {
    return [file(_absoluteFileUri(libraryPath, windows: windows))];
  }
  final root = assetRoot == null
      ? null
      : _absoluteFileUri(assetRoot, windows: windows, directory: true);

  // Android's resolved executable may not be useful as a package asset path.
  // In the normal Flutter app the AAR is exposed through its linker namespace.
  if (platform == LinphoneLoaderPlatform.android) {
    return root == null
        ? [soname('liblinphone.so')]
        : [file(root.resolve('liblinphone.so'))];
  }

  final executableDir = root == null
      ? _absoluteFileUri(executable, windows: windows).resolve('.')
      : null;
  return switch (platform) {
    LinphoneLoaderPlatform.windows =>
      root == null
          ? [file(executableDir!.resolve('liblinphone.dll'))]
          : [
              file(root.resolve('liblinphone.dll')),
              file(root.resolve('bin/liblinphone.dll')),
            ],
    LinphoneLoaderPlatform.linux =>
      root == null
          ? [
              file(executableDir!.resolve('lib/liblinphone.so.10')),
              soname('liblinphone.so.10'),
            ]
          : [
              file(root.resolve('liblinphone.so.10')),
              file(root.resolve('lib/liblinphone.so.10')),
              file(root.resolve('lib64/liblinphone.so.10')),
            ],
    LinphoneLoaderPlatform.ios =>
      root == null
          ? [
              process,
              file(
                executableDir!.resolve(
                  'Frameworks/linphone.framework/linphone',
                ),
              ),
            ]
          : [
              file(root.resolve('linphone.framework/linphone')),
              file(root.resolve('Frameworks/linphone.framework/linphone')),
            ],
    LinphoneLoaderPlatform.macos =>
      root == null
          ? [
              process,
              file(
                executableDir!.resolve(
                  '../Frameworks/linphone.framework/linphone',
                ),
              ),
              file(
                executableDir.resolve(
                  '../Frameworks/linphone.framework/Versions/A/linphone',
                ),
              ),
            ]
          : [
              file(root.resolve('linphone.framework/linphone')),
              file(root.resolve('Frameworks/linphone.framework/linphone')),
              file(
                root.resolve('Contents/Frameworks/linphone.framework/linphone'),
              ),
            ],
    LinphoneLoaderPlatform.android => throw StateError('Handled above.'),
  };
}

const _bctoolboxSymbols = {
  'bctbx_free',
  'bctbx_list_get_data',
  'bctbx_list_next',
};

final class _LinphoneSymbolResolver {
  _LinphoneSymbolResolver({
    required this.library,
    required this.candidate,
    required this.platform,
    required this.executable,
  });

  final ffi.DynamicLibrary library;
  final LinphoneLibraryCandidate candidate;
  final LinphoneLoaderPlatform platform;
  final String executable;
  ffi.DynamicLibrary? _companion;
  String? _companionOrigin;

  bool providesSymbol(String symbol) {
    if (symbol.isEmpty || symbol.contains('\u0000')) return false;
    if (library.providesSymbol(symbol)) return true;
    return _bctoolboxSymbols.contains(symbol) &&
        _resolveCompanion(symbol, failIfMissing: false) != null;
  }

  ffi.Pointer<T> lookup<T extends ffi.NativeType>(String symbol) {
    if (library.providesSymbol(symbol)) return library.lookup<T>(symbol);
    if (!_bctoolboxSymbols.contains(symbol)) {
      throw LinphoneLoadException(
        '${candidate.origin} does not export $symbol. Some Liblinphone C '
        'APIs depend on the platform or the SDK build configuration.',
      );
    }
    return _resolveCompanion(symbol, failIfMissing: true)!.lookup<T>(symbol);
  }

  ffi.DynamicLibrary? _resolveCompanion(
    String symbol, {
    required bool failIfMissing,
  }) {
    final existing = _companion;
    if (existing != null && existing.providesSymbol(symbol)) return existing;

    final attempts = <String>[];
    if (existing != null) {
      attempts.add('$_companionOrigin: missing $symbol.');
    } else {
      for (final candidate in linphoneCompanionCandidates(
        platform: platform,
        primary: this.candidate,
        executable: executable,
      )) {
        try {
          if (candidate.kind == LinphoneLibraryKind.file &&
              !File(candidate.origin).existsSync()) {
            attempts.add('${candidate.origin}: not found.');
            continue;
          }
          final companion = platform == LinphoneLoaderPlatform.windows
              ? _openWindowsLibrary(candidate.origin)
              : ffi.DynamicLibrary.open(candidate.origin);
          if (companion.providesSymbol(symbol)) {
            // Keep the handles alive together for matching allocation/free and
            // list traversal. Do not fall back to a second companion later.
            _companion = companion;
            _companionOrigin = candidate.origin;
            return companion;
          }
          companion.close();
          attempts.add('${candidate.origin}: missing $symbol.');
        } on Exception catch (error) {
          attempts.add('${candidate.origin}: $error');
        } on ArgumentError catch (error) {
          attempts.add('${candidate.origin}: $error');
        } on UnsupportedError catch (error) {
          attempts.add('${candidate.origin}: $error');
        }
      }
    }
    if (!failIfMissing) return null;
    throw LinphoneLoadException(
      'The selected SDK does not expose $symbol. Install the BCToolbox '
      'companion from the same Liblinphone distribution.',
      attempts,
    );
  }
}

List<LinphoneLibraryCandidate> linphoneCompanionCandidates({
  required LinphoneLoaderPlatform platform,
  required LinphoneLibraryCandidate primary,
  required String executable,
}) {
  final windows = platform == LinphoneLoaderPlatform.windows;
  LinphoneLibraryCandidate file(Uri uri) => (
    kind: LinphoneLibraryKind.file,
    origin: uri.toFilePath(windows: windows),
  );
  const apple = {LinphoneLoaderPlatform.ios, LinphoneLoaderPlatform.macos};
  if (primary.kind == LinphoneLibraryKind.process && apple.contains(platform)) {
    final exe = _absoluteFileUri(executable, windows: false);
    final frameworks = platform == LinphoneLoaderPlatform.ios
        ? exe.resolve('Frameworks/')
        : exe.resolve('../Frameworks/');
    return [
      file(frameworks.resolve('bctoolbox.framework/bctoolbox')),
      if (platform == LinphoneLoaderPlatform.macos)
        file(frameworks.resolve('bctoolbox.framework/Versions/A/bctoolbox')),
    ];
  }
  if (primary.kind == LinphoneLibraryKind.soname) {
    if (platform == LinphoneLoaderPlatform.android) {
      return [(kind: LinphoneLibraryKind.soname, origin: 'libbctoolbox.so')];
    }
    if (platform == LinphoneLoaderPlatform.linux) {
      return [(kind: LinphoneLibraryKind.soname, origin: 'libbctoolbox.so.1')];
    }
    return const [];
  }
  if (primary.kind != LinphoneLibraryKind.file) return const [];
  final uri = _absoluteFileUri(primary.origin, windows: windows);
  if (apple.contains(platform)) {
    // Find the framework parent, whether this binary is the framework's
    // top-level symlink or its versioned Mac binary.
    final components = uri.pathSegments;
    final framework = components.indexWhere(
      (part) => part.endsWith('.framework'),
    );
    if (framework < 0) return [file(uri.resolve('libbctoolbox.dylib'))];
    final levels = '../' * (components.length - framework - 1);
    final frameworks = uri.resolve(levels);
    return [
      file(frameworks.resolve('bctoolbox.framework/bctoolbox')),
      if (platform == LinphoneLoaderPlatform.macos)
        file(frameworks.resolve('bctoolbox.framework/Versions/A/bctoolbox')),
    ];
  }
  final name = switch (platform) {
    LinphoneLoaderPlatform.windows => 'bctoolbox.dll',
    LinphoneLoaderPlatform.linux => 'libbctoolbox.so.1',
    LinphoneLoaderPlatform.android => 'libbctoolbox.so',
    _ => throw StateError('Handled above.'),
  };
  return [file(uri.resolve(name))];
}

Uri _absoluteFileUri(
  String path, {
  required bool windows,
  bool directory = false,
}) {
  // Drive-relative paths, UNC/network paths, device paths, and a current-drive
  // rooted "\\path" are not safe fallback locations for Windows DLL loading.
  final windowsDrive = RegExp(r'^[A-Za-z]:[\\/]');
  final isLocalAbsolute = windows
      ? windowsDrive.hasMatch(path)
      : path.startsWith('/');
  if (!isLocalAbsolute || path.contains('\u0000')) {
    throw ArgumentError('Use a local absolute native SDK path.');
  }
  final uri =
      (directory
              ? Uri.directory(path, windows: windows)
              : Uri.file(path, windows: windows))
          .normalizePath();
  if (windows && !windowsDrive.hasMatch(uri.toFilePath(windows: true))) {
    throw ArgumentError('Use a local absolute native SDK path.');
  }
  return uri;
}

LinphoneLoaderPlatform _currentPlatform() {
  if (Platform.isWindows) return LinphoneLoaderPlatform.windows;
  if (Platform.isLinux) return LinphoneLoaderPlatform.linux;
  if (Platform.isAndroid) return LinphoneLoaderPlatform.android;
  if (Platform.isIOS) return LinphoneLoaderPlatform.ios;
  if (Platform.isMacOS) return LinphoneLoaderPlatform.macos;
  throw LinphoneLoadException(
    'No pinned Liblinphone SDK build for ${Platform.operatingSystem}.',
  );
}

ffi.DynamicLibrary _openWindowsLibrary(String path) {
  final canonical = File(path).resolveSymbolicLinksSync();
  _absoluteFileUri(canonical, windows: true);
  // preload with a restricted transitive-DLL search. Reopening the very same
  // absolute pathname yields the previously loaded module and a Dart-managed
  // handle. No process-global search-path settings are changed.
  final kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
  final load = kernel32
      .lookupFunction<
        ffi.Pointer<ffi.Void> Function(
          ffi.Pointer<Utf16>,
          ffi.Pointer<ffi.Void>,
          ffi.Uint32,
        ),
        ffi.Pointer<ffi.Void> Function(
          ffi.Pointer<Utf16>,
          ffi.Pointer<ffi.Void>,
          int,
        )
      >('LoadLibraryExW');
  final free = kernel32
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)
      >('FreeLibrary');
  final getLastError = kernel32
      .lookupFunction<ffi.Uint32 Function(), int Function()>('GetLastError');
  const loadLibrarySearchDllLoadDir = 0x00000100;
  const loadLibrarySearchSystem32 = 0x00000800;
  final nativePath = canonical.toNativeUtf16();
  try {
    final module = load(
      nativePath,
      ffi.nullptr,
      loadLibrarySearchDllLoadDir | loadLibrarySearchSystem32,
    );
    if (module == ffi.nullptr) {
      final error = getLastError();
      throw LinphoneLoadException(
        'LoadLibraryExW could not load the SDK and its dependencies '
        '(Windows error $error). Check the adjacent runtime DLLs and x64 '
        'Visual C++ Redistributable.',
      );
    }
    try {
      final library = ffi.DynamicLibrary.open(canonical);
      if (library.handle != module) {
        library.close();
        throw LinphoneLoadException(
          'Windows returned a different module than the verified load.',
        );
      }
      return library;
    } finally {
      free(module);
    }
  } finally {
    malloc.free(nativePath);
    kernel32.close();
  }
}
