import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:argon2_ffi_base/argon2_ffi_base.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;
import 'package:znn_sdk_dart/src/global.dart';

const _argon2dSymbolName = 'argon2d_hash_raw';
const _argon2iSymbolName = 'argon2i_hash_raw';
const _argon2idSymbolName = 'argon2id_hash_raw';
const _argon2ErrorMessageSymbolName = 'argon2_error_message';
const _androidLibraryName = 'libargon2_ffi.so';
const _iosFrameworkPath = 'argon2_ffi.framework/argon2_ffi';
const _argon2MaxLanes = 0xFFFFFF;
const _argon2MaxUint32 = 0xFFFFFFFF;

var invalidArgon2LibPathException = ZnnSdkException(
  'Library libargon2 could not be found',
);

typedef Argon2LibraryLoader = DynamicLibrary Function();

typedef _Argon2HashRawNative =
    Int Function(
      Uint32 tCost,
      Uint32 mCost,
      Uint32 parallelism,
      Pointer<Uint8> pwd,
      Size pwdLen,
      Pointer<Uint8> salt,
      Size saltLen,
      Pointer<Uint8> hash,
      Size hashLen,
    );

typedef _Argon2HashRaw =
    int Function(
      int tCost,
      int mCost,
      int parallelism,
      Pointer<Uint8> pwd,
      int pwdLen,
      Pointer<Uint8> salt,
      int saltLen,
      Pointer<Uint8> hash,
      int hashLen,
    );

typedef _Argon2ErrorMessageNative = Pointer<Utf8> Function(Int errorCode);
typedef _Argon2ErrorMessage = Pointer<Utf8> Function(int errorCode);

class _Argon2Bindings {
  const _Argon2Bindings({
    required this.argon2dHashRaw,
    required this.argon2iHashRaw,
    required this.argon2idHashRaw,
    this.formatErrorMessage,
  });

  final _Argon2HashRaw argon2dHashRaw;
  final _Argon2HashRaw argon2iHashRaw;
  final _Argon2HashRaw argon2idHashRaw;
  final String? Function(int errorCode)? formatErrorMessage;
}

Argon2LibraryLoader? _customArgon2LibraryLoader;
String? _customArgon2LibraryPath;
String? _resolvedDesktopArgon2LibraryPath;
Argon2? _cachedArgon2;

/// Returns the currently configured custom [Argon2LibraryLoader], if any, so
/// spawned isolates (such as `KeyStoreManager.saveKeyStore`) can forward
/// sendable loaders when no explicit [configuredArgon2LibraryPath] is set.
Argon2LibraryLoader? get configuredArgon2LibraryLoader =>
    _customArgon2LibraryLoader;

/// Returns the currently configured or desktop-resolved native Argon2 library
/// path, if any, so spawned isolates (such as `KeyStoreManager.saveKeyStore`)
/// can load from the same file path.
String? get configuredArgon2LibraryPath =>
    _customArgon2LibraryPath ?? _resolvedDesktopArgon2LibraryPath;

/// Configures an optional custom [loader] and/or explicit [libraryPath] for
/// loading the native Argon2 library, and clears any cached [Argon2] instance.
///
/// Pass `null` for both [loader] and [libraryPath] to restore default platform
/// library resolution.
///
/// Note: spawned isolates (such as `KeyStoreManager.saveKeyStore`) can forward
/// sendable [loader] callbacks or an explicit [libraryPath]. Provide
/// [libraryPath] if [loader] captures non-sendable state.
void configureArgon2LibraryLoader(
  Argon2LibraryLoader? loader, {
  String? libraryPath,
}) {
  _customArgon2LibraryLoader = loader;
  _customArgon2LibraryPath = libraryPath;
  _resolvedDesktopArgon2LibraryPath = null;
  _cachedArgon2 = null;
}

Argon2 initArgon2() {
  final cached = _cachedArgon2;
  if (cached != null) {
    return cached;
  }

  final customLoader = _customArgon2LibraryLoader;
  if (customLoader != null) {
    final library = customLoader();
    final argon2 = _FfiArgon2(_lookupArgon2Bindings(library));
    _cachedArgon2 = argon2;
    return argon2;
  }

  final customPath = _customArgon2LibraryPath;
  if (customPath != null) {
    final DynamicLibrary library;
    try {
      library = DynamicLibrary.open(customPath);
    } catch (e) {
      throw ZnnSdkException(
        'Library libargon2 could not be opened from $customPath: $e',
      );
    }
    final argon2 = _FfiArgon2(_lookupArgon2Bindings(library));
    _cachedArgon2 = argon2;
    return argon2;
  }

  String? resolvedDesktopPath;
  final bindings = _resolveArgon2Symbol<DynamicLibrary, _Argon2Bindings>(
    operatingSystem: Platform.operatingSystem,
    openLibrary: DynamicLibrary.open,
    openProcess: DynamicLibrary.process,
    openExecutable: DynamicLibrary.executable,
    lookupSymbol: _lookupArgon2Bindings,
    currentDirectoryPath: Directory.current.path,
    resolvedExecutablePath: Platform.resolvedExecutable,
    pubCachePathProvider: getPubCachePath,
    fileExists: (candidate) => File(candidate).existsSync(),
    findPubCacheLibDirs: _findPubCacheArgon2LibDirs,
    onDesktopPathResolved: (resolvedPath) {
      resolvedDesktopPath = resolvedPath;
    },
  );
  _resolvedDesktopArgon2LibraryPath = resolvedDesktopPath;
  final argon2 = _FfiArgon2(bindings);
  _cachedArgon2 = argon2;
  return argon2;
}

/// Resolves the native Argon2 bindings using injectable platform and loader
/// callbacks. Intended for unit testing platform-specific resolution paths.
S resolveArgon2SymbolForTesting<L, S>({
  required String operatingSystem,
  required L Function(String path) openLibrary,
  required L Function() openProcess,
  required L Function() openExecutable,
  required S Function(L library) lookupSymbol,
  String? currentDirectoryPath,
  String? resolvedExecutablePath,
  String? Function()? pubCachePathProvider,
  bool Function(String path)? fileExists,
  Iterable<String> Function(String pubCachePath)? findPubCacheLibDirs,
  void Function(String resolvedPath)? onDesktopPathResolved,
}) {
  return _resolveArgon2Symbol<L, S>(
    operatingSystem: operatingSystem,
    openLibrary: openLibrary,
    openProcess: openProcess,
    openExecutable: openExecutable,
    lookupSymbol: lookupSymbol,
    currentDirectoryPath: currentDirectoryPath ?? Directory.current.path,
    resolvedExecutablePath:
        resolvedExecutablePath ?? Platform.resolvedExecutable,
    pubCachePathProvider: pubCachePathProvider ?? getPubCachePath,
    fileExists: fileExists ?? (candidate) => File(candidate).existsSync(),
    findPubCacheLibDirs: findPubCacheLibDirs ?? _findPubCacheArgon2LibDirs,
    onDesktopPathResolved: onDesktopPathResolved,
  );
}

/// Creates an [Argon2] instance backed by an injectable raw-hash callback.
/// Intended for unit testing native return-code error handling.
Argon2 createArgon2ForTesting({
  required int Function(
    int tCost,
    int mCost,
    int parallelism,
    Pointer<Uint8> pwd,
    int pwdLen,
    Pointer<Uint8> salt,
    int saltLen,
    Pointer<Uint8> hash,
    int hashLen,
  )
  hashRaw,
  String? Function(int errorCode)? errorMessage,
}) {
  return _FfiArgon2(
    _Argon2Bindings(
      argon2dHashRaw: hashRaw,
      argon2iHashRaw: hashRaw,
      argon2idHashRaw: hashRaw,
      formatErrorMessage: errorMessage,
    ),
  );
}

_Argon2Bindings _lookupArgon2Bindings(DynamicLibrary library) {
  try {
    final argon2d =
        library
            .lookup<NativeFunction<_Argon2HashRawNative>>(_argon2dSymbolName)
            .asFunction<_Argon2HashRaw>();
    final argon2i =
        library
            .lookup<NativeFunction<_Argon2HashRawNative>>(_argon2iSymbolName)
            .asFunction<_Argon2HashRaw>();
    final argon2id =
        library
            .lookup<NativeFunction<_Argon2HashRawNative>>(_argon2idSymbolName)
            .asFunction<_Argon2HashRaw>();
    String? Function(int errorCode)? formatErrorMessage;
    if (library.providesSymbol(_argon2ErrorMessageSymbolName)) {
      final nativeErrorMessage =
          library
              .lookup<NativeFunction<_Argon2ErrorMessageNative>>(
                _argon2ErrorMessageSymbolName,
              )
              .asFunction<_Argon2ErrorMessage>();
      formatErrorMessage = (errorCode) {
        final msgPtr = nativeErrorMessage(errorCode);
        return msgPtr == nullptr ? null : msgPtr.toDartString();
      };
    }
    return _Argon2Bindings(
      argon2dHashRaw: argon2d,
      argon2iHashRaw: argon2i,
      argon2idHashRaw: argon2id,
      formatErrorMessage: formatErrorMessage,
    );
  } on ArgumentError catch (e) {
    throw ZnnSdkException(
      'Library libargon2 is missing required symbols '
      '($_argon2dSymbolName, $_argon2iSymbolName, $_argon2idSymbolName): $e',
    );
  }
}

S _resolveArgon2Symbol<L, S>({
  required String operatingSystem,
  required L Function(String path) openLibrary,
  required L Function() openProcess,
  required L Function() openExecutable,
  required S Function(L library) lookupSymbol,
  required String currentDirectoryPath,
  required String resolvedExecutablePath,
  required String? Function() pubCachePathProvider,
  required bool Function(String path) fileExists,
  required Iterable<String> Function(String pubCachePath) findPubCacheLibDirs,
  void Function(String resolvedPath)? onDesktopPathResolved,
}) {
  if (operatingSystem == 'android') {
    logger.info('Loading $_androidLibraryName on Android');
    try {
      return lookupSymbol(openLibrary(_androidLibraryName));
    } on ZnnSdkException {
      rethrow;
    } catch (e) {
      throw ZnnSdkException(
        'Library libargon2 could not be loaded on Android '
        '(attempted $_androidLibraryName): $e',
      );
    }
  }

  if (operatingSystem == 'ios') {
    final attempts = <String>[];
    final candidates = <({String label, L Function() load})>[
      (label: _iosFrameworkPath, load: () => openLibrary(_iosFrameworkPath)),
      (label: 'DynamicLibrary.process()', load: openProcess),
      (label: 'DynamicLibrary.executable()', load: openExecutable),
    ];

    for (final candidate in candidates) {
      try {
        final library = candidate.load();
        final symbol = lookupSymbol(library);
        logger.info(
          'Loaded Argon2 native symbols on iOS via ${candidate.label}',
        );
        return symbol;
      } catch (e) {
        logger.fine(
          'Unable to load Argon2 native symbols on iOS via ${candidate.label}: $e',
        );
        attempts.add('${candidate.label}: $e');
      }
    }

    throw ZnnSdkException(
      'Library libargon2 could not be found on iOS '
      '(attempted: ${attempts.join('; ')})',
    );
  }

  final libraryNames = _desktopLibraryNames(operatingSystem);
  if (libraryNames == null) {
    throw UnsupportedError(
      'Unsupported operating system for Argon2: $operatingSystem',
    );
  }

  return _loadDesktopLibrary<L, S>(
    libraryNames: libraryNames,
    currentDirectoryPath: currentDirectoryPath,
    resolvedExecutablePath: resolvedExecutablePath,
    pubCachePathProvider: pubCachePathProvider,
    fileExists: fileExists,
    findPubCacheLibDirs: findPubCacheLibDirs,
    openLibrary: openLibrary,
    lookupSymbol: lookupSymbol,
    onDesktopPathResolved: onDesktopPathResolved,
  );
}

List<String>? _desktopLibraryNames(String operatingSystem) {
  switch (operatingSystem) {
    case 'macos':
      return const ['libargon2_ffi.dylib'];
    case 'linux':
      return const ['libargon2_ffi_plugin.so', 'libargon2_ffi.so'];
    case 'windows':
      return const ['argon2_ffi_plugin.dll'];
    default:
      return null;
  }
}

S _loadDesktopLibrary<L, S>({
  required List<String> libraryNames,
  required String currentDirectoryPath,
  required String resolvedExecutablePath,
  required String? Function() pubCachePathProvider,
  required bool Function(String path) fileExists,
  required Iterable<String> Function(String pubCachePath) findPubCacheLibDirs,
  required L Function(String path) openLibrary,
  required S Function(L library) lookupSymbol,
  void Function(String resolvedPath)? onDesktopPathResolved,
}) {
  final insideSdk = path.join('znn_sdk_dart', 'lib', 'src', 'argon2', 'blobs');
  final executableDir = path.dirname(resolvedExecutablePath);
  final executableParentDir = path.dirname(executableDir);
  final currentParentDir = path.dirname(currentDirectoryPath);

  final localSearchDirs = <String>{
    currentDirectoryPath,
    executableDir,
    path.join(executableParentDir, 'Resources'),
    path.join(executableDir, 'lib'),
    path.join(currentDirectoryPath, 'lib', 'src', 'argon2', 'blobs'),
    path.join(currentParentDir, insideSdk),
  };

  final seenCandidates = <String>{};
  final attempts = <String>[];

  S? tryDirectories(Iterable<String> searchDirs) {
    for (final dir in searchDirs) {
      if (dir.isEmpty) continue;
      for (final libraryName in libraryNames) {
        final candidate = path.join(dir, libraryName);
        if (!seenCandidates.add(candidate) || !fileExists(candidate)) {
          continue;
        }
        try {
          logger.info('Loading Argon2 library from path $candidate');
          final symbol = lookupSymbol(openLibrary(candidate));
          onDesktopPathResolved?.call(candidate);
          return symbol;
        } catch (e) {
          logger.fine('Unable to load Argon2 library from $candidate: $e');
          attempts.add('$candidate: $e');
        }
      }
    }
    return null;
  }

  final localResult = tryDirectories(localSearchDirs);
  if (localResult != null) {
    return localResult;
  }

  String? pubCachePath;
  try {
    final resolved = pubCachePathProvider();
    if (resolved != null && resolved.isNotEmpty) {
      pubCachePath = resolved;
    }
  } catch (e) {
    logger.fine('Unable to resolve pub cache path: $e');
  }

  if (pubCachePath != null) {
    final pubCacheDirs = <String>{};
    try {
      pubCacheDirs.addAll(findPubCacheLibDirs(pubCachePath));
    } catch (e) {
      logger.fine('Unable to scan pub cache at $pubCachePath: $e');
    }
    final pubCacheResult = tryDirectories(pubCacheDirs);
    if (pubCacheResult != null) {
      return pubCacheResult;
    }
  }

  if (attempts.isNotEmpty) {
    throw ZnnSdkException(
      'Library libargon2 could not be loaded '
      '(attempted: ${attempts.join('; ')})',
    );
  }

  throw invalidArgon2LibPathException;
}

Iterable<String> _findPubCacheArgon2LibDirs(String pubCachePath) {
  final pubCacheDir = Directory(pubCachePath);
  if (!pubCacheDir.existsSync()) {
    return const [];
  }

  final dirs = <String>{};
  try {
    for (final entity in pubCacheDir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final filePath = entity.absolute.path;
      final ext = path.extension(filePath);
      if (filePath.contains('argon2_ffi') &&
          (ext == '.so' || ext == '.dylib' || ext == '.dll')) {
        dirs.add(path.dirname(filePath));
      }
    }
  } on FileSystemException catch (e) {
    logger.fine('Failed to scan pub cache directory $pubCachePath: $e');
  }
  return dirs;
}

void _validateArgon2Arguments(Argon2Arguments args) {
  if (args.key.length > _argon2MaxUint32) {
    throw ZnnSdkException(
      'Invalid Argon2 key length: expected at most $_argon2MaxUint32 bytes, '
      'got ${args.key.length}',
    );
  }
  if (args.salt.length < 8 || args.salt.length > _argon2MaxUint32) {
    throw ZnnSdkException(
      'Invalid Argon2 salt length: expected 8..$_argon2MaxUint32 bytes, '
      'got ${args.salt.length}',
    );
  }
  if (args.parallelism < 1 || args.parallelism > _argon2MaxLanes) {
    throw ZnnSdkException(
      'Invalid Argon2 parallelism: expected 1..$_argon2MaxLanes, '
      'got ${args.parallelism}',
    );
  }
  final minMemory = 8 * args.parallelism;
  if (args.memory < minMemory || args.memory > _argon2MaxUint32) {
    throw ZnnSdkException(
      'Invalid Argon2 memory cost: expected $minMemory..$_argon2MaxUint32 KiB '
      'for parallelism ${args.parallelism}, got ${args.memory}',
    );
  }
  if (args.iterations < 1 || args.iterations > _argon2MaxUint32) {
    throw ZnnSdkException(
      'Invalid Argon2 iterations: expected 1..$_argon2MaxUint32, '
      'got ${args.iterations}',
    );
  }
  if (args.length < 4 || args.length > _argon2MaxUint32) {
    throw ZnnSdkException(
      'Invalid Argon2 output length: expected 4..$_argon2MaxUint32 bytes, '
      'got ${args.length}',
    );
  }
  if (args.type != 0 && args.type != 1 && args.type != 2) {
    throw ZnnSdkException(
      'Invalid Argon2 type: expected 0 (Argon2d), 1 (Argon2i), '
      'or 2 (Argon2id), got ${args.type}',
    );
  }
}

class _FfiArgon2 extends Argon2 {
  const _FfiArgon2(this._bindings);

  final _Argon2Bindings _bindings;

  @override
  bool get isFfi => true;

  @override
  bool get isImplemented => true;

  @override
  Uint8List argon2(Argon2Arguments args) {
    _validateArgon2Arguments(args);

    final hashFn = switch (args.type) {
      0 => _bindings.argon2dHashRaw,
      1 => _bindings.argon2iHashRaw,
      2 => _bindings.argon2idHashRaw,
      _ => throw ZnnSdkException('Invalid Argon2 type: ${args.type}'),
    };

    Pointer<Uint8>? keyPtr;
    Pointer<Uint8>? saltPtr;
    Pointer<Uint8>? hashPtr;
    try {
      keyPtr = _toNativeBytes(args.key);
      saltPtr = _toNativeBytes(args.salt);
      hashPtr = calloc<Uint8>(args.length);

      final rc = hashFn(
        args.iterations,
        args.memory,
        args.parallelism,
        keyPtr,
        args.key.length,
        saltPtr,
        args.salt.length,
        hashPtr,
        args.length,
      );
      if (rc != 0) {
        final detail =
            _bindings.formatErrorMessage?.call(rc) ??
            'Argon2 failed with error code $rc';
        throw ZnnSdkException('Argon2 hashing failed ($rc): $detail');
      }

      return Uint8List.fromList(hashPtr.asTypedList(args.length));
    } finally {
      if (keyPtr != null) {
        if (args.key.isNotEmpty) {
          keyPtr.asTypedList(args.key.length).fillRange(0, args.key.length, 0);
        }
        calloc.free(keyPtr);
      }
      if (saltPtr != null) {
        if (args.salt.isNotEmpty) {
          saltPtr
              .asTypedList(args.salt.length)
              .fillRange(0, args.salt.length, 0);
        }
        calloc.free(saltPtr);
      }
      if (hashPtr != null) {
        hashPtr.asTypedList(args.length).fillRange(0, args.length, 0);
        calloc.free(hashPtr);
      }
    }
  }

  @override
  Future<Uint8List> argon2Async(Argon2Arguments args) async {
    return argon2(args);
  }
}

Pointer<Uint8> _toNativeBytes(Uint8List bytes) {
  final ptr = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  if (bytes.isNotEmpty) {
    ptr.asTypedList(bytes.length).setAll(0, bytes);
  }
  return ptr;
}
