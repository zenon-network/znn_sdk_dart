import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:hex/hex.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:znn_sdk_dart/src/pow/pow.dart'
    show resolveDefaultPoWLibraryForTesting, runPoWIsolateForTesting;
import 'package:znn_sdk_dart/znn_sdk_dart.dart';

void _crashingIsolate(SendPort _) {
  throw StateError('simulated uncaught isolate error');
}

void _silentExitIsolate(SendPort _) {
  // Exits immediately without sending any result.
}

void _bogusListMessageIsolate(SendPort sendPort) {
  sendPort.send(<Object?>['simulated error', 'stack trace']);
}

void _unexpectedMessageIsolate(SendPort sendPort) {
  sendPort.send('unwrapped string');
}

PowLibraryLoader _makeSendableLoader(String libPath) {
  return () => DynamicLibrary.open(libPath);
}

bool _allowMainIsolateLoaderOpen = false;

PowLibraryLoader _makeWorkerArgumentErrorLoader(String mainIsolateDylibPath) {
  return () {
    if (_allowMainIsolateLoaderOpen) {
      return DynamicLibrary.open(mainIsolateDylibPath);
    }
    throw ArgumentError('worker loader argument failure');
  };
}

String _hostPowLibraryPath() {
  final fileName =
      Platform.isMacOS
          ? 'libpow_links.dylib'
          : Platform.isWindows
          ? 'libpow_links.dll'
          : 'libpow_links.so';
  return path.join(
    Directory.current.path,
    'lib',
    'src',
    'pow',
    'blobs',
    fileName,
  );
}

String _hostNonPowLibraryPath() {
  final fileName =
      Platform.isMacOS
          ? 'libargon2_ffi.dylib'
          : Platform.isWindows
          ? 'argon2_ffi_plugin.dll'
          : 'libargon2_ffi_plugin.so';
  return path.join(
    Directory.current.path,
    'lib',
    'src',
    'argon2',
    'blobs',
    fileName,
  );
}

BigInt _decodeLittleEndianUint64(List<int> bytes) {
  var value = BigInt.zero;
  for (var i = 7; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}

/// Verifies a PoW nonce against the exact target calculation in
/// `znn-pow-links-cpp/src/pow_links.cpp`:
/// - hashes the 40-byte buffer `nonce (8 bytes) || hash (32 bytes)` with
///   SHA3-256 (`Crypto.digest`)
/// - interprets the first 8 digest bytes as an unsigned 64-bit little-endian
///   integer
/// - compares against `2^64 - floor(2^64 / difficulty)` (0 for
///   `difficulty <= 0`) using `>=`.
bool _meetsPoWTarget(Hash hash, String nonceHex, int difficulty) {
  final nonceBytes = HEX.decode(nonceHex);
  if (nonceBytes.length != 8) {
    return false;
  }
  final hashBytes = hash.getBytes();
  if (hashBytes == null || hashBytes.length != Hash.length) {
    return false;
  }

  final target =
      difficulty <= 0
          ? BigInt.zero
          : (BigInt.one << 64) -
              ((BigInt.one << 64) ~/ BigInt.from(difficulty));

  final digest = Crypto.digest(<int>[...nonceBytes, ...hashBytes]);
  final digestValue = _decodeLittleEndianUint64(digest.sublist(0, 8));
  return digestValue >= target;
}

void main() {
  final realDylibPath = _hostPowLibraryPath();
  final hasRealDylib = File(realDylibPath).existsSync();
  late final DynamicLibrary realDylib;

  setUpAll(() {
    if (hasRealDylib) {
      realDylib = DynamicLibrary.open(realDylibPath);
    }
  });

  tearDown(() {
    configurePoWLibraryLoader(null);
  });

  group('Platform dynamic library resolution', () {
    test('Android opens libpow_links.so directly without filesystem scans', () {
      final openedPaths = <String>[];
      var fileExistsCalled = false;
      var pubCacheResolved = false;
      var pubCacheListed = false;

      final loaded = resolveDefaultPoWLibraryForTesting(
        isAndroid: true,
        openLibrary: (libPath) {
          openedPaths.add(libPath);
          return realDylib;
        },
        openProcess: () => fail('Android must not call DynamicLibrary.process'),
        openExecutable:
            () => fail('Android must not call DynamicLibrary.executable'),
        fileExists: (_) {
          fileExistsCalled = true;
          return false;
        },
        resolvePubCachePath: () {
          pubCacheResolved = true;
          return '';
        },
        listPubCacheFiles: (_) {
          pubCacheListed = true;
          return const <String>[];
        },
        hasRequiredSymbols: (_) => true,
      );

      expect(loaded, same(realDylib));
      expect(openedPaths, equals(<String>['libpow_links.so']));
      expect(fileExistsCalled, isFalse);
      expect(pubCacheResolved, isFalse);
      expect(pubCacheListed, isFalse);
    }, skip: !hasRealDylib ? 'Host native libpow_links not available' : null);

    test(
      'Android throws ZnnSdkException when libpow_links.so cannot be opened',
      () {
        var openProcessCalled = false;
        var openExecutableCalled = false;
        var fileExistsCalled = false;
        var pubCacheResolved = false;
        var pubCacheListed = false;

        expect(
          () => resolveDefaultPoWLibraryForTesting(
            isAndroid: true,
            openLibrary:
                (libPath) => throw ArgumentError('Failed to load $libPath'),
            openProcess: () {
              openProcessCalled = true;
              return DynamicLibrary.executable();
            },
            openExecutable: () {
              openExecutableCalled = true;
              return DynamicLibrary.executable();
            },
            fileExists: (_) {
              fileExistsCalled = true;
              return false;
            },
            resolvePubCachePath: () {
              pubCacheResolved = true;
              return '';
            },
            listPubCacheFiles: (_) {
              pubCacheListed = true;
              return const <String>[];
            },
          ),
          throwsA(
            isA<ZnnSdkException>().having(
              (e) => e.message,
              'message',
              allOf(contains('Android'), contains('libpow_links.so')),
            ),
          ),
        );
        expect(openProcessCalled, isFalse);
        expect(openExecutableCalled, isFalse);
        expect(fileExistsCalled, isFalse);
        expect(pubCacheResolved, isFalse);
        expect(pubCacheListed, isFalse);
      },
    );

    test(
      'Android throws ZnnSdkException when required symbols are missing',
      () {
        var fileExistsCalled = false;
        var pubCacheResolved = false;
        var pubCacheListed = false;

        expect(
          () => resolveDefaultPoWLibraryForTesting(
            isAndroid: true,
            openLibrary: (_) => DynamicLibrary.executable(),
            openProcess:
                () => fail('Android must not call DynamicLibrary.process'),
            openExecutable:
                () => fail('Android must not call DynamicLibrary.executable'),
            fileExists: (_) {
              fileExistsCalled = true;
              return false;
            },
            resolvePubCachePath: () {
              pubCacheResolved = true;
              return '';
            },
            listPubCacheFiles: (_) {
              pubCacheListed = true;
              return const <String>[];
            },
            hasRequiredSymbols: (_) => false,
          ),
          throwsA(
            isA<ZnnSdkException>().having(
              (e) => e.message,
              'message',
              contains('missing required symbols'),
            ),
          ),
        );
        expect(fileExistsCalled, isFalse);
        expect(pubCacheResolved, isFalse);
        expect(pubCacheListed, isFalse);
      },
    );

    test(
      'iOS prefers pow_links.framework/pow_links without File.existsSync',
      () {
        final attempts = <String>[];
        var fileExistsCalled = false;
        var pubCacheResolved = false;
        var pubCacheListed = false;

        final loaded = resolveDefaultPoWLibraryForTesting(
          isIOS: true,
          openLibrary: (libPath) {
            attempts.add('open:$libPath');
            return realDylib;
          },
          openProcess: () {
            attempts.add('process');
            return DynamicLibrary.executable();
          },
          openExecutable: () {
            attempts.add('executable');
            return DynamicLibrary.executable();
          },
          fileExists: (_) {
            fileExistsCalled = true;
            return false;
          },
          resolvePubCachePath: () {
            pubCacheResolved = true;
            return '';
          },
          listPubCacheFiles: (_) {
            pubCacheListed = true;
            return const <String>[];
          },
        );

        expect(loaded, same(realDylib));
        expect(
          attempts,
          equals(<String>['open:pow_links.framework/pow_links']),
        );
        expect(fileExistsCalled, isFalse);
        expect(pubCacheResolved, isFalse);
        expect(pubCacheListed, isFalse);
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'iOS falls back from framework to process when framework is absent',
      () {
        final attempts = <String>[];
        var fileExistsCalled = false;
        var pubCacheResolved = false;
        var pubCacheListed = false;

        final loaded = resolveDefaultPoWLibraryForTesting(
          isIOS: true,
          openLibrary: (libPath) {
            attempts.add('open:$libPath');
            throw ArgumentError('framework not found');
          },
          openProcess: () {
            attempts.add('process');
            return realDylib;
          },
          openExecutable: () {
            attempts.add('executable');
            return DynamicLibrary.executable();
          },
          fileExists: (_) {
            fileExistsCalled = true;
            return false;
          },
          resolvePubCachePath: () {
            pubCacheResolved = true;
            return '';
          },
          listPubCacheFiles: (_) {
            pubCacheListed = true;
            return const <String>[];
          },
        );

        expect(loaded, same(realDylib));
        expect(
          attempts,
          equals(<String>['open:pow_links.framework/pow_links', 'process']),
        );
        expect(fileExistsCalled, isFalse);
        expect(pubCacheResolved, isFalse);
        expect(pubCacheListed, isFalse);
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test('iOS falls back from framework -> process -> executable when earlier '
        'handles lack symbols', () {
      final attempts = <String>[];
      final processWithoutSymbols = DynamicLibrary.executable();
      var fileExistsCalled = false;
      var pubCacheResolved = false;
      var pubCacheListed = false;

      final loaded = resolveDefaultPoWLibraryForTesting(
        isIOS: true,
        openLibrary: (libPath) {
          attempts.add('open:$libPath');
          throw ArgumentError('framework not found');
        },
        openProcess: () {
          attempts.add('process');
          return processWithoutSymbols;
        },
        openExecutable: () {
          attempts.add('executable');
          return realDylib;
        },
        fileExists: (_) {
          fileExistsCalled = true;
          return false;
        },
        resolvePubCachePath: () {
          pubCacheResolved = true;
          return '';
        },
        listPubCacheFiles: (_) {
          pubCacheListed = true;
          return const <String>[];
        },
        hasRequiredSymbols: (dylib) => identical(dylib, realDylib),
      );

      expect(loaded, same(realDylib));
      expect(
        attempts,
        equals(<String>[
          'open:pow_links.framework/pow_links',
          'process',
          'executable',
        ]),
      );
      expect(fileExistsCalled, isFalse);
      expect(pubCacheResolved, isFalse);
      expect(pubCacheListed, isFalse);
    }, skip: !hasRealDylib ? 'Host native libpow_links not available' : null);

    test('iOS throws ZnnSdkException only after framework, process, and '
        'executable all lack required symbols', () {
      final attempts = <String>[];
      var fileExistsCalled = false;
      var pubCacheResolved = false;
      var pubCacheListed = false;

      expect(
        () => resolveDefaultPoWLibraryForTesting(
          isIOS: true,
          openLibrary: (libPath) {
            attempts.add('open:$libPath');
            throw ArgumentError('framework not found');
          },
          openProcess: () {
            attempts.add('process');
            return DynamicLibrary.executable();
          },
          openExecutable: () {
            attempts.add('executable');
            return DynamicLibrary.executable();
          },
          fileExists: (_) {
            fileExistsCalled = true;
            return false;
          },
          resolvePubCachePath: () {
            pubCacheResolved = true;
            return '';
          },
          listPubCacheFiles: (_) {
            pubCacheListed = true;
            return const <String>[];
          },
          hasRequiredSymbols: (_) => false,
        ),
        throwsA(
          isA<ZnnSdkException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('iOS'),
              contains('pow_links.framework/pow_links'),
              contains('DynamicLibrary.process()'),
              contains('DynamicLibrary.executable()'),
            ),
          ),
        ),
      );

      expect(
        attempts,
        equals(<String>[
          'open:pow_links.framework/pow_links',
          'process',
          'executable',
        ]),
      );
      expect(fileExistsCalled, isFalse);
      expect(pubCacheResolved, isFalse);
      expect(pubCacheListed, isFalse);
    });

    test(
      'Desktop resolves macOS Resources path without scanning pub cache',
      () {
        final checkedFiles = <String>[];
        final openedPaths = <String>[];
        var pubCacheResolved = false;
        var pubCacheListed = false;
        final contentsDir = path.join('Applications', 'Syrius.app', 'Contents');
        final resourcesLib = path.join(
          contentsDir,
          'Resources',
          'libpow_links.dylib',
        );

        final loaded = resolveDefaultPoWLibraryForTesting(
          isMacOS: true,
          currentDirectoryPath: path.join('workspace', 'app'),
          resolvedExecutablePath: path.join(contentsDir, 'MacOS', 'syrius'),
          fileExists: (candidate) {
            checkedFiles.add(candidate);
            return candidate == resourcesLib;
          },
          openLibrary: (libPath) {
            openedPaths.add(libPath);
            return realDylib;
          },
          openProcess: () => fail('macOS must not call process'),
          openExecutable: () => fail('macOS must not call executable'),
          resolvePubCachePath: () {
            pubCacheResolved = true;
            return '';
          },
          listPubCacheFiles: (_) {
            pubCacheListed = true;
            return const <String>[];
          },
        );

        expect(loaded, same(realDylib));
        expect(openedPaths, equals(<String>[resourcesLib]));
        expect(checkedFiles, contains(resourcesLib));
        expect(pubCacheResolved, isFalse);
        expect(pubCacheListed, isFalse);
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'Desktop resolves Linux exeDir/lib bundle path without scanning pub cache',
      () {
        final openedPaths = <String>[];
        var pubCacheResolved = false;
        final bundleDir = path.join('opt', 'syrius', 'bundle');
        final bundleLib = path.join(bundleDir, 'lib', 'libpow_links.so');

        final loaded = resolveDefaultPoWLibraryForTesting(
          currentDirectoryPath: path.join('workspace', 'app'),
          resolvedExecutablePath: path.join(bundleDir, 'syrius'),
          fileExists: (candidate) => candidate == bundleLib,
          openLibrary: (libPath) {
            openedPaths.add(libPath);
            return realDylib;
          },
          openProcess: () => fail('Linux must not call process'),
          openExecutable: () => fail('Linux must not call executable'),
          resolvePubCachePath: () {
            pubCacheResolved = true;
            return '';
          },
          listPubCacheFiles: (_) => const <String>[],
        );

        expect(loaded, same(realDylib));
        expect(openedPaths, equals(<String>[bundleLib]));
        expect(pubCacheResolved, isFalse);
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test('Desktop falls back to pub cache and guards empty/inaccessible '
        'pubCacheDir safely', () {
      // Empty pub cache path should not throw a path/FS error; throws standard exception.
      var listedEmptyPubCache = false;
      expect(
        () => resolveDefaultPoWLibraryForTesting(
          isMacOS: true,
          currentDirectoryPath: path.join('workspace', 'app'),
          resolvedExecutablePath: path.join('usr', 'local', 'bin', 'dart'),
          fileExists: (_) => false,
          openLibrary: (_) => fail('should not open missing library'),
          openProcess: () => fail('should not call process'),
          openExecutable: () => fail('should not call executable'),
          resolvePubCachePath: () => '',
          listPubCacheFiles: (_) {
            listedEmptyPubCache = true;
            return const <String>[];
          },
        ),
        throwsA(equals(invalidPowLinksLibPathException)),
      );
      expect(listedEmptyPubCache, isFalse);

      // Throwing pubCachePath resolver / inaccessible directory is guarded safely.
      expect(
        () => resolveDefaultPoWLibraryForTesting(
          isMacOS: false,
          isWindows: false,
          currentDirectoryPath: path.join('workspace', 'app'),
          resolvedExecutablePath: path.join('usr', 'local', 'bin', 'dart'),
          fileExists: (_) => false,
          openLibrary: (_) => fail('should not open missing library'),
          openProcess: () => fail('should not call process'),
          openExecutable: () => fail('should not call executable'),
          resolvePubCachePath: () => path.join('unreadable', 'pub-cache'),
          listPubCacheFiles:
              (_) => throw const FileSystemException('Permission denied'),
        ),
        throwsA(equals(invalidPowLinksLibPathException)),
      );

      // Windows resolves .dll from pub cache when local paths miss.
      if (hasRealDylib) {
        final pubCacheRoot = path.join('cache');
        final pubCacheDll = path.join(
          pubCacheRoot,
          'hosted',
          'znn_sdk_dart',
          'lib',
          'src',
          'pow',
          'blobs',
          'libpow_links.dll',
        );
        final openedPaths = <String>[];
        final loaded = resolveDefaultPoWLibraryForTesting(
          isWindows: true,
          currentDirectoryPath: path.join('workspace', 'app'),
          resolvedExecutablePath: path.join('dart', 'bin', 'dart.exe'),
          fileExists: (candidate) => candidate == pubCacheDll,
          openLibrary: (libPath) {
            openedPaths.add(libPath);
            return realDylib;
          },
          openProcess: () => fail('should not call process'),
          openExecutable: () => fail('should not call executable'),
          resolvePubCachePath: () => pubCacheRoot,
          listPubCacheFiles: (_) => <String>[pubCacheDll],
        );

        expect(loaded, same(realDylib));
        expect(openedPaths, equals(<String>[pubCacheDll]));
      }
    });
  });

  group('configurePoWLibraryLoader hook', () {
    test(
      'overrides library loading and resets cached functions on reconfigure',
      () {
        var firstLoaderCalls = 0;
        var secondLoaderCalls = 0;

        configurePoWLibraryLoader(() {
          firstLoaderCalls++;
          return realDylib;
        });

        initializePoWLinks();
        expect(firstLoaderCalls, 1);

        // Reconfiguring must clear cached bindings so the next call uses the new loader.
        configurePoWLibraryLoader(() {
          secondLoaderCalls++;
          return realDylib;
        });

        final nonce = benchmarkPoW(100000);
        expect(secondLoaderCalls, 1);
        expect(nonce, isNotEmpty);

        // Resetting with null clears the custom loader and restores default resolution.
        configurePoWLibraryLoader(null);
        initializePoWLinks();
        expect(firstLoaderCalls, 1);
        expect(secondLoaderCalls, 1);
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );
    test(
      'supports explicit libraryPath across main and worker isolates',
      () async {
        configurePoWLibraryLoader(null, libraryPath: realDylibPath);

        final nonce = await generatePoW(emptyHash, 100000);
        expect(nonce, matches(RegExp(r'^[0-9a-fA-F]{16}$')));
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'forwards sendable loader closure to generatePoW worker isolate without libraryPath',
      () async {
        configurePoWLibraryLoader(_makeSendableLoader(realDylibPath));

        final nonce = await generatePoW(emptyHash, 100000);
        expect(nonce, matches(RegExp(r'^[0-9a-fA-F]{16}$')));
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'rejects non-sendable loader closure in generatePoW with clear StateError when libraryPath is omitted',
      () async {
        configurePoWLibraryLoader(() => realDylib);

        await expectLater(
          generatePoW(emptyHash, 100000),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('cannot be sent to the PoW worker isolate'),
                contains('libraryPath'),
              ),
            ),
          ),
        );
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'surfaces real worker ArgumentError from sendable loader instead of misreporting as unsendable',
      () async {
        _allowMainIsolateLoaderOpen = true;
        addTearDown(() {
          _allowMainIsolateLoaderOpen = false;
        });
        configurePoWLibraryLoader(
          _makeWorkerArgumentErrorLoader(realDylibPath),
        );

        await expectLater(
          generatePoW(emptyHash, 100000),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              'worker loader argument failure',
            ),
          ),
        );
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'wraps missing-symbol error from custom loader and libraryPath in ZnnSdkException',
      () {
        final nonPowPath = _hostNonPowLibraryPath();
        final nonPowDylib = DynamicLibrary.open(nonPowPath);

        configurePoWLibraryLoader(() => nonPowDylib);
        expect(
          initializePoWLinks,
          throwsA(
            isA<ZnnSdkException>().having(
              (e) => e.message,
              'message',
              contains('missing required symbols'),
            ),
          ),
        );

        configurePoWLibraryLoader(null, libraryPath: nonPowPath);
        expect(
          initializePoWLinks,
          throwsA(
            isA<ZnnSdkException>().having(
              (e) => e.message,
              'message',
              contains('missing required symbols'),
            ),
          ),
        );
      },
      skip:
          !File(_hostNonPowLibraryPath()).existsSync()
              ? 'Host non-PoW native library not available'
              : null,
    );
  });

  group('Desktop native FFI execution', () {
    test('SHA3-256 target helper accepts known benchmark nonce and rejects '
        'dummy nonces', () {
      expect(_meetsPoWTarget(emptyHash, '2ffd000000000000', 100000), isTrue);
      expect(_meetsPoWTarget(emptyHash, '0000000000000000', 100000), isFalse);
      expect(_meetsPoWTarget(emptyHash, 'deadbeefcafebabe', 100000), isFalse);
    });

    test(
      'generatePoW returns a valid hex nonce satisfying the SHA3-256 target',
      () async {
        const difficulty = 100000;
        final nonce = await generatePoW(emptyHash, difficulty);

        expect(nonce, matches(RegExp(r'^[0-9a-fA-F]{16}$')));
        expect(nonce, isNot(equals('0000000000000000')));
        expect(_meetsPoWTarget(emptyHash, nonce, difficulty), isTrue);

        // Ensure the verifier rejects an unmined dummy/zero nonce.
        expect(
          _meetsPoWTarget(emptyHash, '0000000000000000', difficulty),
          isFalse,
        );
        expect(
          _meetsPoWTarget(emptyHash, 'deadbeefcafebabe', difficulty),
          isFalse,
        );

        // Also verify against a non-empty hash.
        final nonEmptyHash = Hash.digest(<int>[1, 2, 3, 4]);
        final nonEmptyNonce = await generatePoW(nonEmptyHash, difficulty);
        expect(nonEmptyNonce, matches(RegExp(r'^[0-9a-fA-F]{16}$')));
        expect(
          _meetsPoWTarget(nonEmptyHash, nonEmptyNonce, difficulty),
          isTrue,
        );
        expect(
          _meetsPoWTarget(nonEmptyHash, '0000000000000000', difficulty),
          isFalse,
        );
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );

    test(
      'benchmarkPoW returns the deterministic valid hex nonce for 100000',
      () {
        const difficulty = 100000;
        const expectedNonce = '2ffd000000000000';
        final first = benchmarkPoW(difficulty);
        final second = benchmarkPoW(difficulty);

        expect(first, equals(expectedNonce));
        expect(second, equals(expectedNonce));
        expect(_meetsPoWTarget(emptyHash, first, difficulty), isTrue);
        expect(
          _meetsPoWTarget(emptyHash, '0000000000000000', difficulty),
          isFalse,
        );
      },
      skip: !hasRealDylib ? 'Host native libpow_links not available' : null,
    );
  });

  group('Isolate and loader error handling', () {
    test('generatePoW rejects Future when configured loader throws', () async {
      configurePoWLibraryLoader(
        () => throw ZnnSdkException('custom loader failed'),
      );

      await expectLater(
        generatePoW(emptyHash, 100000),
        throwsA(
          isA<ZnnSdkException>().having(
            (e) => e.message,
            'message',
            'custom loader failed',
          ),
        ),
      );
    });

    test('generatePoW rejects Future when worker isolate fails to open '
        'configured libraryPath', () async {
      configurePoWLibraryLoader(
        () => realDylib,
        libraryPath: '/nonexistent/path/to/libpow_links.dylib',
      );

      await expectLater(
        generatePoW(emptyHash, 100000),
        throwsA(
          isA<ZnnSdkException>().having(
            (e) => e.message,
            'message',
            contains('/nonexistent/path/to/libpow_links.dylib'),
          ),
        ),
      );
    }, skip: !hasRealDylib ? 'Host native libpow_links not available' : null);

    test('isolate runner rejects Future on uncaught isolate crash instead of '
        'stringifying error list', () async {
      await expectLater(
        runPoWIsolateForTesting(_crashingIsolate),
        throwsA(
          isA<RemoteError>().having(
            (e) => e.toString(),
            'toString',
            contains('simulated uncaught isolate error'),
          ),
        ),
      );
    });

    test(
      'isolate runner rejects Future on premature isolate exit without result',
      () async {
        await expectLater(
          runPoWIsolateForTesting(_silentExitIsolate),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('exited without returning a result'),
            ),
          ),
        );
      },
    );

    test('isolate runner rejects Future on error-list message instead of '
        'returning it as a nonce', () async {
      await expectLater(
        runPoWIsolateForTesting(_bogusListMessageIsolate),
        throwsA(
          isA<RemoteError>().having(
            (e) => e.toString(),
            'toString',
            contains('simulated error'),
          ),
        ),
      );
    });

    test(
      'isolate runner rejects Future on unexpected untyped message',
      () async {
        await expectLater(
          runPoWIsolateForTesting(_unexpectedMessageIsolate),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('Unexpected message from PoW isolate'),
            ),
          ),
        );
      },
    );
  });
}
