import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

export 'package:logging/logging.dart' show Level;

const znnSdkVersion = '1.2.0';
const znnRootDirectory = 'znn';

class ZnnPaths {
  Directory main;
  Directory wallet;
  Directory cache;

  ZnnPaths({required this.main, required this.wallet, required this.cache});
}

ZnnPaths? _znnPaths;
Directory? _mainOverride;
Directory? _walletOverride;
Directory? _cacheOverride;
String Function() _operatingSystemProvider = () => Platform.operatingSystem;
Map<String, String> Function() _environmentProvider =
    () => Platform.environment;

/// Configures the SDK's active [ZnnPaths] explicitly.
///
/// Copies [paths] and clears any individual directory overrides so subsequent
/// mutations to the caller's [ZnnPaths] instance do not alias SDK state.
///
/// Mobile platforms (Android and iOS) must call this before accessing
/// [znnDefaultPaths], [znnDefaultDirectory], [znnDefaultWalletDirectory],
/// [znnDefaultCacheDirectory], [ensureDirectoriesExist], or
/// `Zenon().keyStoreManager`.
void configureZnnPaths(ZnnPaths paths) {
  _znnPaths = ZnnPaths(
    main: paths.main,
    wallet: paths.wallet,
    cache: paths.cache,
  );
  _mainOverride = null;
  _walletOverride = null;
  _cacheOverride = null;
}

/// Resets cached SDK paths and optionally overrides the platform/environment
/// providers for tests.
///
/// Calling this with no arguments clears configured/cached paths and restores
/// real `Platform.operatingSystem` and `Platform.environment` lookups.
void resetZnnPathsForTesting({
  String? operatingSystem,
  Map<String, String>? environment,
}) {
  _znnPaths = null;
  _mainOverride = null;
  _walletOverride = null;
  _cacheOverride = null;
  _operatingSystemProvider =
      operatingSystem != null
          ? () => operatingSystem
          : () => Platform.operatingSystem;
  _environmentProvider =
      environment != null ? () => environment : () => Platform.environment;
}

ZnnPaths _getDefaultPaths() {
  final os = _operatingSystemProvider();
  final env = _environmentProvider();

  if (os == 'android' || os == 'ios') {
    throw StateError(
      'Default ZNN paths are not available on $os. '
      'Call configureZnnPaths(...) before accessing default paths.',
    );
  }

  late Directory main;
  if (os == 'linux') {
    final home = env['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError(
        'Cannot resolve default ZNN paths on linux because HOME is not set. '
        'Call configureZnnPaths(...) before accessing default paths.',
      );
    }
    main = Directory(path.join(home, '.$znnRootDirectory'));
  } else if (os == 'macos') {
    final home = env['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError(
        'Cannot resolve default ZNN paths on macos because HOME is not set. '
        'Call configureZnnPaths(...) before accessing default paths.',
      );
    }
    main = Directory(path.join(home, 'Library', znnRootDirectory));
  } else if (os == 'windows') {
    final appData = env['AppData'] ?? env['APPDATA'];
    if (appData == null || appData.isEmpty) {
      throw StateError(
        'Cannot resolve default ZNN paths on windows because AppData is not set. '
        'Call configureZnnPaths(...) before accessing default paths.',
      );
    }
    main = Directory(path.join(appData, znnRootDirectory));
  } else {
    final home = env['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError(
        'Cannot resolve default ZNN paths on $os because HOME is not set. '
        'Call configureZnnPaths(...) before accessing default paths.',
      );
    }
    main = Directory(path.join(home, znnRootDirectory));
  }

  return ZnnPaths(
    main: main,
    wallet: Directory(path.join(main.path, 'wallet')),
    cache: Directory(path.join(main.path, 'syrius')),
  );
}

ZnnPaths _resolveZnnPaths() {
  final configured = _znnPaths;
  if (configured != null) {
    return configured;
  }

  if (_mainOverride != null &&
      _walletOverride != null &&
      _cacheOverride != null) {
    _znnPaths = ZnnPaths(
      main: _mainOverride!,
      wallet: _walletOverride!,
      cache: _cacheOverride!,
    );
    _mainOverride = null;
    _walletOverride = null;
    _cacheOverride = null;
    return _znnPaths!;
  }

  final defaults = _getDefaultPaths();
  _znnPaths = ZnnPaths(
    main: _mainOverride ?? defaults.main,
    wallet: _walletOverride ?? defaults.wallet,
    cache: _cacheOverride ?? defaults.cache,
  );
  _mainOverride = null;
  _walletOverride = null;
  _cacheOverride = null;
  return _znnPaths!;
}

/// Returns a defensive copy of the active [ZnnPaths] so mutating the returned
/// object cannot mutate internal SDK state.
ZnnPaths get znnDefaultPaths {
  final resolved = _resolveZnnPaths();
  return ZnnPaths(
    main: resolved.main,
    wallet: resolved.wallet,
    cache: resolved.cache,
  );
}

set znnDefaultPaths(ZnnPaths paths) {
  configureZnnPaths(paths);
}

Directory get znnDefaultDirectory =>
    _znnPaths?.main ?? _mainOverride ?? _resolveZnnPaths().main;

set znnDefaultDirectory(Directory directory) {
  if (_znnPaths != null) {
    _znnPaths!.main = directory;
  } else {
    _mainOverride = directory;
  }
}

Directory get znnDefaultWalletDirectory =>
    _znnPaths?.wallet ?? _walletOverride ?? _resolveZnnPaths().wallet;

set znnDefaultWalletDirectory(Directory directory) {
  if (_znnPaths != null) {
    _znnPaths!.wallet = directory;
  } else {
    _walletOverride = directory;
  }
}

Directory get znnDefaultCacheDirectory =>
    _znnPaths?.cache ?? _cacheOverride ?? _resolveZnnPaths().cache;

set znnDefaultCacheDirectory(Directory directory) {
  if (_znnPaths != null) {
    _znnPaths!.cache = directory;
  } else {
    _cacheOverride = directory;
  }
}

void ensureDirectoriesExist() {
  final os = _operatingSystemProvider();
  final hasExplicitMain = _znnPaths != null || _mainOverride != null;
  final hasWalletAndCacheOverrides =
      _walletOverride != null && _cacheOverride != null;
  final shouldEnsureMain =
      hasExplicitMain ||
      (os != 'android' && os != 'ios' && !hasWalletAndCacheOverrides);

  final Directory? mainDir = shouldEnsureMain ? znnDefaultDirectory : null;
  final Directory walletDir = znnDefaultWalletDirectory;
  final Directory cacheDir = znnDefaultCacheDirectory;

  if (mainDir != null && !mainDir.existsSync()) {
    mainDir.createSync(recursive: true);
  }
  if (!walletDir.existsSync()) {
    walletDir.createSync(recursive: true);
  }
  if (!cacheDir.existsSync()) {
    cacheDir.createSync(recursive: true);
  }
}

/// Returns the Dart pub cache directory path, or an empty string when the
/// required environment variables are unavailable (or on Android/iOS without
/// an explicit `PUB_CACHE`).
///
/// Returning `''` ensures callers such as
/// `Directory(getPubCachePath()).existsSync()` safely evaluate to `false`
/// without throwing.
String getPubCachePath() {
  final os = _operatingSystemProvider();
  final env = _environmentProvider();

  final pubCache = env['PUB_CACHE'];
  if (pubCache != null && pubCache.isNotEmpty) {
    return Directory(pubCache).path;
  }

  if (os == 'android' || os == 'ios') {
    return '';
  }

  if (os == 'windows') {
    final appData = env['APPDATA'] ?? env['AppData'];
    if (appData != null && appData.isNotEmpty) {
      final pubCacheDirectory = Directory(path.join(appData, 'Pub', 'Cache'));
      if (pubCacheDirectory.existsSync()) {
        return pubCacheDirectory.path;
      }
    }
    final localAppData = env['LOCALAPPDATA'] ?? env['LocalAppData'];
    if (localAppData != null && localAppData.isNotEmpty) {
      return Directory(path.join(localAppData, 'Pub', 'Cache')).path;
    }
    return '';
  }

  final home = env['HOME'];
  if (home == null || home.isEmpty) {
    return '';
  }
  return Directory(path.join(home, '.pub-cache')).path;
}

int chainId = 1; // Alphanet

void setChainIdentifier({int chainIdentifier = 1}) {
  chainId = chainIdentifier;
}

int getChainIdentifier() {
  return chainId;
}

final logger = Logger('ZNN-SDK');

class ZnnSdkException implements Exception {
  final String? message;

  ZnnSdkException([this.message]);

  @override
  String toString() {
    Object? message = this.message;
    if (message == null) return 'Zenon SDK Exception';
    return 'Zenon SDK Exception: $message';
  }
}
