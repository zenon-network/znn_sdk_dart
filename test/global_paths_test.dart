import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:znn_sdk_dart/src/global.dart' show resetZnnPathsForTesting;
import 'package:znn_sdk_dart/znn_sdk_dart.dart';

DynamicLibrary _throwingSendableArgon2Loader() {
  throw StateError('sentinel error from sendable argon2 loader');
}

DynamicLibrary _argumentErrorSendableArgon2Loader() {
  throw ArgumentError('sentinel argument error from sendable argon2 loader');
}

class _FakeWalletManager implements WalletManager {
  @override
  Future<Iterable<WalletDefinition>> getWalletDefinitions() async => const [];

  @override
  Future<Wallet> getWallet(
    WalletDefinition walletDefinition, [
    WalletOptions? options,
  ]) {
    throw UnimplementedError();
  }

  @override
  Future<bool> supportsWallet(WalletDefinition walletDefinition) async => false;
}

void main() {
  setUp(() {
    resetZnnPathsForTesting();
  });

  tearDown(() {
    configureArgon2LibraryLoader(null);
    Zenon().resetKeyStoreManager();
    resetZnnPathsForTesting();
  });

  group('Zenon lazy initialization on mobile', () {
    test('Zenon() does not eagerly resolve paths on unconfigured Android', () {
      resetZnnPathsForTesting(
        operatingSystem: 'android',
        environment: const {},
      );

      final zenon = Zenon();
      expect(zenon, same(Zenon()));

      expect(
        () => zenon.keyStoreManager,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('android'), contains('configureZnnPaths')),
          ),
        ),
      );

      final tempDir = Directory.systemTemp.createTempSync('znn_mobile_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final walletDir = Directory(path.join(tempDir.path, 'wallet'));
      configureZnnPaths(
        ZnnPaths(
          main: Directory(path.join(tempDir.path, 'main')),
          wallet: walletDir,
          cache: Directory(path.join(tempDir.path, 'cache')),
        ),
      );

      final manager = zenon.keyStoreManager;
      expect(manager, isA<KeyStoreManager>());
      expect((manager as KeyStoreManager).walletPath.path, walletDir.path);
    });
  });

  group('configureZnnPaths and ensureDirectoriesExist', () {
    test(
      'configureZnnPaths copies input, overrides all four getters, and ensureDirectoriesExist creates them',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_paths_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        // Use sibling directories so main is not an implicit ancestor of
        // wallet or cache.
        final mainDir = Directory(path.join(tempDir.path, 'main'));
        final walletDir = Directory(path.join(tempDir.path, 'wallet'));
        final cacheDir = Directory(path.join(tempDir.path, 'cache'));
        final configured = ZnnPaths(
          main: mainDir,
          wallet: walletDir,
          cache: cacheDir,
        );

        configureZnnPaths(configured);

        expect(znnDefaultPaths, isNot(same(configured)));
        expect(znnDefaultPaths.main.path, mainDir.path);
        expect(znnDefaultPaths.wallet.path, walletDir.path);
        expect(znnDefaultPaths.cache.path, cacheDir.path);
        expect(znnDefaultDirectory.path, mainDir.path);
        expect(znnDefaultWalletDirectory.path, walletDir.path);
        expect(znnDefaultCacheDirectory.path, cacheDir.path);

        // Mutating caller's ZnnPaths object must not alias internal SDK state.
        configured.main = Directory(path.join(tempDir.path, 'mutated_main'));
        configured.wallet = Directory(
          path.join(tempDir.path, 'mutated_wallet'),
        );
        configured.cache = Directory(path.join(tempDir.path, 'mutated_cache'));

        expect(znnDefaultDirectory.path, mainDir.path);
        expect(znnDefaultWalletDirectory.path, walletDir.path);
        expect(znnDefaultCacheDirectory.path, cacheDir.path);

        expect(mainDir.existsSync(), isFalse);
        expect(walletDir.existsSync(), isFalse);
        expect(cacheDir.existsSync(), isFalse);

        ensureDirectoriesExist();

        expect(mainDir.existsSync(), isTrue);
        expect(walletDir.existsSync(), isTrue);
        expect(cacheDir.existsSync(), isTrue);

        // Idempotent on repeat calls.
        expect(ensureDirectoriesExist, returnsNormally);
      },
    );

    test(
      'znnDefaultPaths returns a defensive copy so mutating it cannot alter SDK state',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_def_copy_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final paths = ZnnPaths(
          main: Directory(path.join(tempDir.path, 'main')),
          wallet: Directory(path.join(tempDir.path, 'wallet')),
          cache: Directory(path.join(tempDir.path, 'cache')),
        );
        configureZnnPaths(paths);

        final snapshot = znnDefaultPaths;
        snapshot.main = Directory(path.join(tempDir.path, 'elsewhere_main'));
        snapshot.wallet = Directory('/elsewhere');
        snapshot.cache = Directory(path.join(tempDir.path, 'elsewhere_cache'));

        expect(znnDefaultDirectory.path, paths.main.path);
        expect(znnDefaultWalletDirectory.path, paths.wallet.path);
        expect(znnDefaultCacheDirectory.path, paths.cache.path);
        expect(znnDefaultPaths.wallet.path, paths.wallet.path);
      },
    );

    test(
      'ensureDirectoriesExist creates wallet and cache on Android when only those overrides are set',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_android_wc_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        resetZnnPathsForTesting(
          operatingSystem: 'android',
          environment: const {},
        );

        final walletDir = Directory(path.join(tempDir.path, 'wallet'));
        final cacheDir = Directory(path.join(tempDir.path, 'cache'));
        znnDefaultWalletDirectory = walletDir;
        znnDefaultCacheDirectory = cacheDir;

        expect(ensureDirectoriesExist, returnsNormally);
        expect(walletDir.existsSync(), isTrue);
        expect(cacheDir.existsSync(), isTrue);
        // Unconfigured main still requires explicit configuration if read.
        expect(() => znnDefaultDirectory, throwsA(isA<StateError>()));
      },
    );
  });

  group('Individual path setters and Syrius compatibility', () {
    test(
      'matches Syrius desktop _configureZnnDataDirectories() mutation pattern',
      () {
        final tempHome = Directory.systemTemp.createTempSync('znn_syrius_');
        addTearDown(() => tempHome.deleteSync(recursive: true));

        resetZnnPathsForTesting(
          operatingSystem: 'macos',
          environment: {'HOME': tempHome.path},
        );

        final customRoot = Directory(
          path.join(znnDefaultDirectory.parent.path, 'znn-custom'),
        );
        znnDefaultPaths = ZnnPaths(
          main: customRoot,
          wallet: Directory(path.join(customRoot.path, 'wallet')),
          cache: Directory(path.join(customRoot.path, 'syrius')),
        );
        znnDefaultDirectory = znnDefaultPaths.main;
        znnDefaultWalletDirectory = znnDefaultPaths.wallet;
        znnDefaultCacheDirectory = znnDefaultPaths.cache;

        expect(znnDefaultPaths.main.path, customRoot.path);
        expect(znnDefaultDirectory.path, customRoot.path);
        expect(
          znnDefaultWalletDirectory.path,
          path.join(customRoot.path, 'wallet'),
        );
        expect(
          znnDefaultCacheDirectory.path,
          path.join(customRoot.path, 'syrius'),
        );

        ensureDirectoriesExist();
        expect(znnDefaultDirectory.existsSync(), isTrue);
        expect(znnDefaultWalletDirectory.existsSync(), isTrue);
        expect(znnDefaultCacheDirectory.existsSync(), isTrue);
      },
    );

    test(
      'mutating individual setters keeps znnDefaultPaths and getters in sync',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_setters_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        resetZnnPathsForTesting(
          operatingSystem: 'linux',
          environment: {'HOME': tempDir.path},
        );

        final customMain = Directory(path.join(tempDir.path, 'custom_main'));
        final customWallet = Directory(
          path.join(tempDir.path, 'custom_wallet'),
        );
        final customCache = Directory(path.join(tempDir.path, 'custom_cache'));

        znnDefaultDirectory = customMain;
        expect(znnDefaultDirectory.path, customMain.path);
        expect(znnDefaultPaths.main.path, customMain.path);
        expect(
          znnDefaultWalletDirectory.path,
          path.join(tempDir.path, '.znn', 'wallet'),
        );
        expect(
          znnDefaultCacheDirectory.path,
          path.join(tempDir.path, '.znn', 'syrius'),
        );

        znnDefaultWalletDirectory = customWallet;
        expect(znnDefaultWalletDirectory.path, customWallet.path);
        expect(znnDefaultPaths.wallet.path, customWallet.path);

        znnDefaultCacheDirectory = customCache;
        expect(znnDefaultCacheDirectory.path, customCache.path);
        expect(znnDefaultPaths.cache.path, customCache.path);
      },
    );

    for (final mobileOs in ['android', 'ios']) {
      test(
        'setting znnDefaultWalletDirectory on unconfigured $mobileOs works without configureZnnPaths',
        () {
          final tempDir = Directory.systemTemp.createTempSync(
            'znn_setter_$mobileOs',
          );
          addTearDown(() => tempDir.deleteSync(recursive: true));

          resetZnnPathsForTesting(
            operatingSystem: mobileOs,
            environment: const {},
          );

          final walletDir = Directory(path.join(tempDir.path, 'wallet'));
          znnDefaultWalletDirectory = walletDir;

          expect(znnDefaultWalletDirectory.path, walletDir.path);
          final manager = Zenon().keyStoreManager;
          expect(manager, isA<KeyStoreManager>());
          expect((manager as KeyStoreManager).walletPath.path, walletDir.path);

          // Unset fields still require explicit configuration.
          expect(() => znnDefaultDirectory, throwsA(isA<StateError>()));
          expect(() => znnDefaultCacheDirectory, throwsA(isA<StateError>()));
          expect(() => znnDefaultPaths, throwsA(isA<StateError>()));

          // Setting all three individually allows full ZnnPaths resolution.
          final mainDir = Directory(path.join(tempDir.path, 'main'));
          final cacheDir = Directory(path.join(tempDir.path, 'cache'));
          znnDefaultDirectory = mainDir;
          znnDefaultCacheDirectory = cacheDir;

          expect(znnDefaultPaths.main.path, mainDir.path);
          expect(znnDefaultPaths.wallet.path, walletDir.path);
          expect(znnDefaultPaths.cache.path, cacheDir.path);

          // Subsequent configureZnnPaths replaces any prior per-field overrides.
          final replacementWallet = Directory(
            path.join(tempDir.path, 'replacement_wallet'),
          );
          configureZnnPaths(
            ZnnPaths(main: mainDir, wallet: replacementWallet, cache: cacheDir),
          );
          expect(znnDefaultWalletDirectory.path, replacementWallet.path);
        },
      );
    }

    test(
      'setting znnDefaultWalletDirectory works on desktop without HOME/AppData',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_no_home_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        resetZnnPathsForTesting(
          operatingSystem: 'linux',
          environment: const {},
        );

        final walletDir = Directory(path.join(tempDir.path, 'wallet'));
        znnDefaultWalletDirectory = walletDir;
        expect(znnDefaultWalletDirectory.path, walletDir.path);
        expect(
          (Zenon().keyStoreManager as KeyStoreManager).walletPath.path,
          walletDir.path,
        );
      },
    );
  });

  group('Platform default path resolution', () {
    test('resolves Linux default paths (~/.znn)', () {
      resetZnnPathsForTesting(
        operatingSystem: 'linux',
        environment: const {'HOME': '/home/alice'},
      );

      final expectedMain = path.join('/home/alice', '.znn');
      expect(znnDefaultDirectory.path, expectedMain);
      expect(znnDefaultWalletDirectory.path, path.join(expectedMain, 'wallet'));
      expect(znnDefaultCacheDirectory.path, path.join(expectedMain, 'syrius'));
    });

    test('resolves macOS default paths (~/Library/znn)', () {
      resetZnnPathsForTesting(
        operatingSystem: 'macos',
        environment: const {'HOME': '/Users/alice'},
      );

      final expectedMain = path.join('/Users/alice', 'Library', 'znn');
      expect(znnDefaultDirectory.path, expectedMain);
      expect(znnDefaultWalletDirectory.path, path.join(expectedMain, 'wallet'));
      expect(znnDefaultCacheDirectory.path, path.join(expectedMain, 'syrius'));
    });

    test('resolves Windows default paths (%AppData%/znn)', () {
      const appData = r'C:\Users\alice\AppData\Roaming';
      resetZnnPathsForTesting(
        operatingSystem: 'windows',
        environment: const {'AppData': appData},
      );

      final expectedMain = path.join(appData, 'znn');
      expect(znnDefaultDirectory.path, expectedMain);
      expect(znnDefaultWalletDirectory.path, path.join(expectedMain, 'wallet'));
      expect(znnDefaultCacheDirectory.path, path.join(expectedMain, 'syrius'));
    });

    test(
      'throws descriptive StateError when desktop HOME/AppData is unset',
      () {
        resetZnnPathsForTesting(
          operatingSystem: 'linux',
          environment: const {},
        );
        expect(
          () => znnDefaultPaths,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(contains('HOME'), contains('configureZnnPaths')),
            ),
          ),
        );

        resetZnnPathsForTesting(
          operatingSystem: 'windows',
          environment: const {},
        );
        expect(
          () => znnDefaultDirectory,
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(contains('AppData'), contains('configureZnnPaths')),
            ),
          ),
        );
      },
    );

    for (final mobileOs in ['android', 'ios']) {
      test(
        'throws descriptive StateError on unconfigured $mobileOs and succeeds once configured',
        () {
          // Even if HOME is populated in the sandbox environment, mobile
          // must still require explicit configuration.
          resetZnnPathsForTesting(
            operatingSystem: mobileOs,
            environment: const {'HOME': '/sandbox/home'},
          );

          final matcher = throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(contains(mobileOs), contains('configureZnnPaths')),
            ),
          );

          expect(() => znnDefaultPaths, matcher);
          expect(() => znnDefaultDirectory, matcher);
          expect(() => znnDefaultWalletDirectory, matcher);
          expect(() => znnDefaultCacheDirectory, matcher);
          expect(ensureDirectoriesExist, matcher);

          final tempDir = Directory.systemTemp.createTempSync('znn_$mobileOs');
          addTearDown(() => tempDir.deleteSync(recursive: true));

          final paths = ZnnPaths(
            main: Directory(path.join(tempDir.path, 'znn')),
            wallet: Directory(path.join(tempDir.path, 'znn', 'wallet')),
            cache: Directory(path.join(tempDir.path, 'znn', 'syrius')),
          );
          configureZnnPaths(paths);

          expect(znnDefaultPaths.main.path, paths.main.path);
          expect(znnDefaultDirectory.path, paths.main.path);
          expect(znnDefaultWalletDirectory.path, paths.wallet.path);
          expect(znnDefaultCacheDirectory.path, paths.cache.path);

          ensureDirectoriesExist();
          expect(paths.main.existsSync(), isTrue);
          expect(paths.wallet.existsSync(), isTrue);
          expect(paths.cache.existsSync(), isTrue);
        },
      );
    }
  });

  group('getPubCachePath', () {
    test('uses PUB_CACHE when set and non-empty', () {
      resetZnnPathsForTesting(
        operatingSystem: 'android',
        environment: const {'PUB_CACHE': '/custom/pub-cache'},
      );
      expect(getPubCachePath(), Directory('/custom/pub-cache').path);
    });

    test('returns empty string safely when HOME is missing on desktop', () {
      resetZnnPathsForTesting(operatingSystem: 'linux', environment: const {});
      final pubCachePath = getPubCachePath();
      expect(pubCachePath, isEmpty);
      expect(Directory(pubCachePath).existsSync(), isFalse);
    });

    test(
      'returns empty string safely on Android and iOS without PUB_CACHE',
      () {
        for (final mobileOs in ['android', 'ios']) {
          resetZnnPathsForTesting(
            operatingSystem: mobileOs,
            environment: const {'HOME': '/sandbox/home'},
          );
          final pubCachePath = getPubCachePath();
          expect(pubCachePath, isEmpty);
          expect(Directory(pubCachePath).existsSync(), isFalse);
        }
      },
    );

    test('returns HOME/.pub-cache on macOS and Linux when HOME is set', () {
      resetZnnPathsForTesting(
        operatingSystem: 'macos',
        environment: const {'HOME': '/Users/alice'},
      );
      expect(
        getPubCachePath(),
        Directory(path.join('/Users/alice', '.pub-cache')).path,
      );
    });

    test(
      'handles Windows APPDATA/LOCALAPPDATA safely including missing env',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_win_pub_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final existingAppDataCache = Directory(
          path.join(tempDir.path, 'Pub', 'Cache'),
        )..createSync(recursive: true);

        resetZnnPathsForTesting(
          operatingSystem: 'windows',
          environment: {
            'APPDATA': tempDir.path,
            'LOCALAPPDATA': '/local/appdata',
          },
        );
        expect(getPubCachePath(), existingAppDataCache.path);

        resetZnnPathsForTesting(
          operatingSystem: 'windows',
          environment: {
            'APPDATA': path.join(tempDir.path, 'missing'),
            'LOCALAPPDATA': '/local/appdata',
          },
        );
        expect(
          getPubCachePath(),
          Directory(path.join('/local/appdata', 'Pub', 'Cache')).path,
        );

        resetZnnPathsForTesting(
          operatingSystem: 'windows',
          environment: const {},
        );
        expect(getPubCachePath(), isEmpty);
        expect(Directory(getPubCachePath()).existsSync(), isFalse);
      },
    );
  });

  group('Zenon().keyStoreManager', () {
    test(
      'reflects configured walletPath, caches across equal paths, and refreshes on path changes',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_ksm_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final walletA = Directory(path.join(tempDir.path, 'wallet_a'));
        final walletB = Directory(path.join(tempDir.path, 'wallet_b'));
        final walletC = Directory(path.join(tempDir.path, 'wallet_c'));

        configureZnnPaths(
          ZnnPaths(
            main: tempDir,
            wallet: walletA,
            cache: Directory(path.join(tempDir.path, 'cache')),
          ),
        );

        final first = Zenon().keyStoreManager;
        final second = Zenon().keyStoreManager;
        expect(first, isA<KeyStoreManager>());
        expect(second, same(first));
        expect((first as KeyStoreManager).walletPath.path, walletA.path);

        // Reconfiguring with a different Directory instance for the same path
        // must not unnecessarily recreate the default KeyStoreManager.
        configureZnnPaths(
          ZnnPaths(
            main: tempDir,
            wallet: Directory(walletA.path),
            cache: Directory(path.join(tempDir.path, 'cache')),
          ),
        );
        expect(Zenon().keyStoreManager, same(first));

        configureZnnPaths(
          ZnnPaths(
            main: tempDir,
            wallet: walletB,
            cache: Directory(path.join(tempDir.path, 'cache')),
          ),
        );

        final refreshed = Zenon().keyStoreManager;
        expect(refreshed, isA<KeyStoreManager>());
        expect(refreshed, isNot(same(first)));
        expect((refreshed as KeyStoreManager).walletPath.path, walletB.path);

        znnDefaultWalletDirectory = walletC;

        final afterSetter = Zenon().keyStoreManager;
        expect(afterSetter, isA<KeyStoreManager>());
        expect(afterSetter, isNot(same(refreshed)));
        expect((afterSetter as KeyStoreManager).walletPath.path, walletC.path);
      },
    );

    test(
      'supports custom WalletManager override without being clobbered by configureZnnPaths',
      () {
        final tempDir = Directory.systemTemp.createTempSync('znn_custom_wm_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        resetZnnPathsForTesting(operatingSystem: 'ios', environment: const {});

        final customManager = _FakeWalletManager();
        Zenon().keyStoreManager = customManager;

        // Custom override works even when mobile paths are unconfigured.
        expect(Zenon().keyStoreManager, same(customManager));

        final walletDir = Directory(path.join(tempDir.path, 'wallet'));
        configureZnnPaths(
          ZnnPaths(
            main: tempDir,
            wallet: walletDir,
            cache: Directory(path.join(tempDir.path, 'cache')),
          ),
        );

        // configureZnnPaths must not overwrite an explicit custom WalletManager.
        expect(Zenon().keyStoreManager, same(customManager));

        // Resetting restores the default lazy KeyStoreManager.
        Zenon().resetKeyStoreManager();
        final restored = Zenon().keyStoreManager;
        expect(restored, isA<KeyStoreManager>());
        expect((restored as KeyStoreManager).walletPath.path, walletDir.path);
      },
    );
  });

  group('KeyStoreManager.saveKeyStore isolate handling', () {
    String? hostArgon2BlobPath() {
      final blobsDir = path.join(
        Directory.current.path,
        'lib',
        'src',
        'argon2',
        'blobs',
      );
      final fileName =
          Platform.isMacOS
              ? 'libargon2_ffi.dylib'
              : Platform.isWindows
              ? 'argon2_ffi_plugin.dll'
              : Platform.isLinux
              ? 'libargon2_ffi_plugin.so'
              : null;
      if (fileName == null) {
        return null;
      }
      final candidate = path.join(blobsDir, fileName);
      return File(candidate).existsSync() ? candidate : null;
    }

    test(
      'rejects cleanly instead of hanging when Argon2 fails in worker isolate',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('znn_save_fail_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final missingLibPath = path.join(
          tempDir.path,
          'does_not_exist_argon2.so',
        );
        configureArgon2LibraryLoader(null, libraryPath: missingLibPath);

        final store = await KeyStore.newRandom();
        final manager = KeyStoreManager(walletPath: tempDir);

        await expectLater(
          manager
              .saveKeyStore(store, 'test-password', name: 'broken-wallet')
              .timeout(const Duration(seconds: 10)),
          throwsA(isA<ZnnSdkException>()),
        );
        expect(
          File(path.join(tempDir.path, 'broken-wallet')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'forwards configured Argon2 libraryPath to worker isolate and round-trips keystore',
      () async {
        final blobPath = hostArgon2BlobPath();
        if (blobPath == null) {
          markTestSkipped(
            'Host desktop Argon2 library blob is not available on '
            '${Platform.operatingSystem}',
          );
          return;
        }

        final tempDir = Directory.systemTemp.createTempSync('znn_save_ok_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        // On Windows, loading a copied DLL keeps an OS file lock for the
        // lifetime of the process, so pass the existing blob path directly
        // there while still copying to a non-default temp path on POSIX.
        late final String configuredLibPath;
        if (Platform.isWindows) {
          configuredLibPath = blobPath;
        } else {
          final libTempDir = Directory.systemTemp.createTempSync(
            'znn_argon2_lib_',
          );
          addTearDown(() => libTempDir.deleteSync(recursive: true));
          configuredLibPath = path.join(
            libTempDir.path,
            path.basename(blobPath),
          );
          File(blobPath).copySync(configuredLibPath);
        }

        configureArgon2LibraryLoader(null, libraryPath: configuredLibPath);

        final store = await KeyStore.newRandom();
        final manager = KeyStoreManager(walletPath: tempDir);

        final previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final loggedRecords = <LogRecord>[];
        final logSub = logger.onRecord.listen(loggedRecords.add);
        addTearDown(() async {
          await logSub.cancel();
          Logger.root.level = previousLevel;
        });

        final saved = await manager
            .saveKeyStore(store, 'test-password', name: 'wallet-a')
            .timeout(const Duration(seconds: 15));
        expect(saved.file.existsSync(), isTrue);

        // Must not leak encrypted keystore JSON at INFO; logs only filename at FINE.
        expect(
          loggedRecords.any((r) => r.message.contains('cipherData')),
          isFalse,
        );
        expect(
          loggedRecords.any(
            (r) =>
                r.level == Level.FINE &&
                r.message.contains('Saved keystore wallet-a'),
          ),
          isTrue,
        );

        final restored = await manager.readKeyStore(
          'test-password',
          saved.file,
        );
        expect(restored.entropy, store.entropy);
      },
    );

    test(
      'forwards sendable Argon2LibraryLoader into worker isolate when libraryPath is omitted',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'znn_save_sendable_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        configureArgon2LibraryLoader(_throwingSendableArgon2Loader);

        final store = await KeyStore.newRandom();
        final manager = KeyStoreManager(walletPath: tempDir);

        await expectLater(
          manager
              .saveKeyStore(store, 'test-password', name: 'wallet-sendable')
              .timeout(const Duration(seconds: 10)),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('sentinel error from sendable argon2 loader'),
            ),
          ),
        );
      },
    );

    test(
      'surfaces ArgumentError thrown inside worker isolate by a sendable Argon2LibraryLoader',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'znn_save_arg_err_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        configureArgon2LibraryLoader(_argumentErrorSendableArgon2Loader);

        final store = await KeyStore.newRandom();
        final manager = KeyStoreManager(walletPath: tempDir);

        await expectLater(
          manager
              .saveKeyStore(store, 'test-password', name: 'wallet-arg-err')
              .timeout(const Duration(seconds: 10)),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('sentinel argument error from sendable argon2 loader'),
            ),
          ),
        );
      },
    );

    test(
      'throws descriptive StateError when non-sendable Argon2LibraryLoader is configured without libraryPath',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'znn_save_nonsendable_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final unsendablePort = ReceivePort();
        addTearDown(unsendablePort.close);

        configureArgon2LibraryLoader(() {
          // Capturing a ReceivePort makes this closure non-sendable across
          // Isolate.spawn boundaries.
          unsendablePort.hashCode;
          return DynamicLibrary.executable();
        });

        final store = await KeyStore.newRandom();
        final manager = KeyStoreManager(walletPath: tempDir);

        await expectLater(
          manager
              .saveKeyStore(store, 'test-password', name: 'wallet-nonsendable')
              .timeout(const Duration(seconds: 10)),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('Argon2LibraryLoader'),
                contains('cannot be sent'),
                contains('libraryPath'),
              ),
            ),
          ),
        );
      },
    );
  });
}
