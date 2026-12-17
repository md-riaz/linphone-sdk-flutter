import 'dart:ffi';
import 'dart:io';

import 'package:linphone_sdk_flutter_ffi/src/generated/liblinphone_bindings.dart';
import 'package:linphone_sdk_flutter_ffi/src/loader.dart';
import 'package:test/test.dart';

void main() {
  List<LinphoneLibraryCandidate> candidates(
    LinphoneLoaderPlatform platform,
    String executable, {
    String? libraryPath,
    String? assetRoot,
  }) => linphoneLibraryCandidates(
    platform: platform,
    executable: executable,
    libraryPath: libraryPath,
    assetRoot: assetRoot,
  );

  test('Windows only tries the DLL beside the running executable', () {
    expect(
      candidates(
        LinphoneLoaderPlatform.windows,
        r'C:\Program Files\Softphone\runner.exe',
      ),
      [
        (
          kind: LinphoneLibraryKind.file,
          origin: r'C:\Program Files\Softphone\liblinphone.dll',
        ),
      ],
    );
  });

  test(
    'Windows rejects current-drive, drive-relative, remote and device paths',
    () {
      for (final path in [
        r'liblinphone.dll',
        r'.\liblinphone.dll',
        r'\Downloads\liblinphone.dll',
        r'C:liblinphone.dll',
        r'\\server\share\liblinphone.dll',
        r'\\?\C:\Windows\liblinphone.dll',
      ]) {
        expect(
          () => candidates(
            LinphoneLoaderPlatform.windows,
            r'C:\MyApp\runner.exe',
            libraryPath: path,
          ),
          throwsArgumentError,
          reason: path,
        );
      }
    },
  );

  test('Windows external SDK prefix uses only explicit trusted paths', () {
    final result = candidates(
      LinphoneLoaderPlatform.windows,
      r'C:\MyApp\runner.exe',
      assetRoot: r'D:\My SDK\linphone-sdk\win64',
    );
    expect(
      result.map((value) => value.kind),
      List.filled(2, LinphoneLibraryKind.file),
    );
    expect(result.map((value) => value.origin), [
      r'D:\My SDK\linphone-sdk\win64\liblinphone.dll',
      r'D:\My SDK\linphone-sdk\win64\bin\liblinphone.dll',
    ]);
  });

  test('Linux attempts the bundled versioned library and exact SONAME', () {
    expect(
      candidates(LinphoneLoaderPlatform.linux, '/opt/softphone/softphone'),
      [
        (
          kind: LinphoneLibraryKind.file,
          origin: '/opt/softphone/lib/liblinphone.so.10',
        ),
        (kind: LinphoneLibraryKind.soname, origin: 'liblinphone.so.10'),
      ],
    );
    expect(
      candidates(
        LinphoneLoaderPlatform.linux,
        '/opt/softphone/softphone',
        libraryPath: '/usr/local/linphone/lib/liblinphone.so',
      ),
      [
        (
          kind: LinphoneLibraryKind.file,
          origin: '/usr/local/linphone/lib/liblinphone.so',
        ),
      ],
    );
  });

  test('Android uses the application linker namespace', () {
    expect(candidates(LinphoneLoaderPlatform.android, 'not an asset path'), [
      (kind: LinphoneLibraryKind.soname, origin: 'liblinphone.so'),
    ]);
  });

  test('Apple checks linked process and app-bundled frameworks only', () {
    final ios = candidates(
      LinphoneLoaderPlatform.ios,
      '/var/mobile/Containers/Bundle/Application/123/Runner.app/Runner',
    );
    expect(ios.first.kind, LinphoneLibraryKind.process);
    expect(
      ios.last.origin,
      '/var/mobile/Containers/Bundle/Application/123/Runner.app/Frameworks/linphone.framework/linphone',
    );

    final mac = candidates(
      LinphoneLoaderPlatform.macos,
      '/Applications/Runner.app/Contents/MacOS/Runner',
    );
    expect(mac.first.kind, LinphoneLibraryKind.process);
    expect(
      mac.last.origin,
      '/Applications/Runner.app/Contents/Frameworks/linphone.framework/Versions/A/linphone',
    );
  });

  test('Apple explicit path does not fall back to a linked image', () {
    final mac = candidates(
      LinphoneLoaderPlatform.macos,
      '/Applications/Runner.app/Contents/MacOS/Runner',
      libraryPath: '/custom/linphone.dylib',
    );
    expect(mac, [
      (kind: LinphoneLibraryKind.file, origin: '/custom/linphone.dylib'),
    ]);
  });

  test('BCToolbox companion follows the matching native SDK image', () {
    expect(
      linphoneCompanionCandidates(
        platform: LinphoneLoaderPlatform.windows,
        primary: (
          kind: LinphoneLibraryKind.file,
          origin: r'D:\win64\bin\liblinphone.dll',
        ),
        executable: r'C:\MyApp\runner.exe',
      ),
      [(kind: LinphoneLibraryKind.file, origin: r'D:\win64\bin\bctoolbox.dll')],
    );
    expect(
      linphoneCompanionCandidates(
        platform: LinphoneLoaderPlatform.macos,
        primary: (
          kind: LinphoneLibraryKind.file,
          origin: '/App.app/Contents/Frameworks/linphone.framework/Versions/A/linphone',
        ),
        executable: '/App.app/Contents/MacOS/app',
      ).first.origin,
      '/App.app/Contents/Frameworks/bctoolbox.framework/bctoolbox',
    );
  });

  test(
    'calls out exact version mismatch rather than silently falling back',
    () {
      checkLinphoneRuntimeVersion('5.5.49', 'SDK');
      for (final version in ['5.5.0', '5.5.50', '5.5.49-pre', '6.0.0']) {
        expect(
          () => checkLinphoneRuntimeVersion(version, 'SDK'),
          throwsA(
            isA<LinphoneLoadException>().having(
              (error) => error.message,
              'message',
              contains('reports "$version"'),
            ),
          ),
        );
      }
    },
  );

  test('caller-constructed bindings are not treated as validated', () {
    final raw = LiblinphoneBindings.fromLookup(
      <T extends NativeType>(String symbol) => throw StateError(symbol),
    );
    expect(() => linphoneRuntimeInfo(raw), throwsArgumentError);
    expect(
      () => linphoneHasSymbol(raw, 'linphone_core_get_version'),
      throwsArgumentError,
    );
  });

  test(
    'missing explicit file reports only that candidate without loading it',
    () {
      final temp = Directory.systemTemp.createTempSync('linphone-loader-test');
      addTearDown(() => temp.deleteSync());
      final file = File.fromUri(temp.uri.resolve('not-provided'));
      expect(
        () => openLinphoneBindings(libraryPath: file.path),
        throwsA(
          isA<LinphoneLoadException>().having(
            (error) => error.attempts,
            'attempts',
            ['${file.path}: not found.'],
          ),
        ),
      );
    },
  );

  // Only the official, audited 5.5.49 SDK distribution should be supplied.
  // A custom 5.5.49 build may provide a different export set. The fixture
  // path is explicit: the test never discovers and loads an installed DLL.
  final sdkFixture = Platform.environment['LINPHONE_TEST_SDK_LIBRARY'];
  test(
    'pinned native SDK probes real optional exports without creating a core',
    () {
      final sdk = openLinphoneBindings(libraryPath: sdkFixture!);
      expect(linphoneRuntimeInfo(sdk).version, linphonePinnedVersion);

      for (final present in [
        'linphone_core_get_version',
        'linphone_factory_get',
        'bctbx_free',
        'bctbx_list_get_data',
        'bctbx_list_next',
      ]) {
        expect(linphoneHasSymbol(sdk, present), isTrue, reason: present);
      }
      expect(linphoneHasSymbol(sdk, 'linphone_factory_get\u0000junk'), isFalse);

      // This C function is declared in the SDK header but is not exported by
      // the audited binary. Assert absence first; never invoke a function with
      // a null SDK argument if a different fixture actually exports it.
      const missing = 'linphone_core_cbs_get_publish_state_changed';
      expect(linphoneHasSymbol(sdk, missing), isFalse);
      expect(
        () => sdk.linphone_core_cbs_get_publish_state_changed(nullptr),
        throwsA(
          isA<LinphoneLoadException>().having(
            (error) => error.message,
            'message',
            contains('does not export $missing'),
          ),
        ),
      );
    },
    skip: sdkFixture == null || sdkFixture.isEmpty
        ? 'Set LINPHONE_TEST_SDK_LIBRARY to an absolute official audited SDK path.'
        : false,
  );
}
