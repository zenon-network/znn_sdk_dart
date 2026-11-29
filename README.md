# Zenon Dart SDK 

[![Tests for znn_sdk_dart](https://github.com/alienc0der/znn_sdk_dart/actions/workflows/znn_sdk_tests.yml/badge.svg?branch=cicd)](https://github.com/alienc0der/znn_sdk_dart/actions/workflows/znn_sdk_tests.yml)

Reference implementation for the Zenon SDK for Dart and Flutter apps compatible with the Zenon Alphanet - Network of Momentum Phase 0. It provides a simple integration with any Dart or Flutter based projects.

## Setup

To start using this library, edit the `pubspec.yaml` by adding the following lines:

```yaml
dependencies:
  znn_sdk_dart: ^latest_version
```

> Notice: `znn_sdk_dart` requires Dart version `>=3.7.0`

You can also use a specific GitHub tag or branch:

```yaml
dependencies:
  znn_sdk_dart:
    git:
      url: git://github.com/zenon-network/znn_sdk_dart.git
      ref: <tag_or_branch>
```

## Mobile Support (Android & iOS)

`znn_sdk_dart` remains 100% pure Dart (no Flutter or `path_provider` dependency). When integrating into an Android or iOS app:

### 1. Configure Storage Paths

Desktop platforms lazily resolve default paths (`~/.znn` on Linux, `~/Library/znn` on macOS, `%AppData%/znn` on Windows). On Android and iOS, accessing default paths or `Zenon().keyStoreManager` before configuring throws a `StateError`. Call `configureZnnPaths(...)` during app startup using a persistent app support directory (for example, `getApplicationSupportDirectory()` from `path_provider` in a Flutter app):

```dart
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:znn_sdk_dart/znn_sdk_dart.dart';

void initMobilePaths(Directory appSupportDir) {
  final mainDir = Directory(path.join(appSupportDir.path, 'znn'));
  configureZnnPaths(
    ZnnPaths(
      main: mainDir,
      wallet: Directory(path.join(mainDir.path, 'wallet')),
      cache: Directory(path.join(mainDir.path, 'syrius')),
    ),
  );
  ensureDirectoriesExist();
}
```

> Warning: Place `cache` under a persistent directory such as `getApplicationSupportDirectory()`, **not** an OS temporary or cache directory (`getTemporaryDirectory()` / `getApplicationCacheDirectory()`). Wallets such as Syrius store durable Hive/SQLite databases under `znnDefaultCacheDirectory` that the OS may evict under storage pressure.

`znnDefaultPaths` returns a defensive copy so mutating the returned object cannot alter internal SDK state; update paths via `configureZnnPaths(...)` or the individual directory setters. When only individual `znnDefaultWalletDirectory` and `znnDefaultCacheDirectory` overrides are set on mobile, `ensureDirectoriesExist()` creates `wallet` and `cache` and skips unconfigured `main`.

`Zenon().keyStoreManager` resolves lazily from `znnDefaultWalletDirectory` and automatically stays in sync when `configureZnnPaths(...)` is called (while preserving explicit custom `WalletManager` overrides).

### 2. Native Libraries (PoW & Argon2)

Obtain 16 KB ELF page-aligned Android `.so` binaries (`arm64-v8a`, `x86_64`, `armeabi-v7a`) and fat-simulator iOS `.xcframework` bundles from updated [`zenon-network/znn-pow-links-cpp`](https://github.com/zenon-network/znn-pow-links-cpp) and [`zenon-network/argon2_ffi`](https://github.com/zenon-network/argon2_ffi) releases (`> v0.0.1-alpha`, not yet published; build from source until then — do not use the legacy 2023 `v0.0.1-alpha` release; the binaries committed under `lib/src/{pow,argon2}/blobs/` are for desktop platforms plus legacy 4 KB-aligned Android `arm64-v8a` only). Mobile FFI loading (Argon2id keystore encryption/decryption and PoW generation) has been verified end-to-end on iOS Simulator (Syrius Draft PR #269) using the updated `znn-pow-links-cpp#4` and `argon2_ffi#4` binaries.

- **Android:** Package ABI-matched `libpow_links.so` and `libargon2_ffi.so` under `android/app/src/main/jniLibs/<abi>/` (e.g. `arm64-v8a`, `x86_64`, `armeabi-v7a`). The SDK opens `libpow_links.so` and `libargon2_ffi.so` directly via Android's dynamic linker. For Android 15+ and Google Play compliance, native `.so` binaries must be built with **16 KB ELF page alignment** (NDK r27+ / `-Wl,-z,max-page-size=16384`).
- **iOS:** Embed dynamic frameworks (`pow_links.xcframework` / `argon2_ffi.xcframework`) or link the libraries statically into the app binary. On iOS, the SDK resolves symbols in order: embedded framework (`pow_links.framework/pow_links` or `argon2_ffi.framework/argon2_ffi`), then `DynamicLibrary.process()`, then `DynamicLibrary.executable()`. When statically linking on iOS, ensure the linker preserves the exported FFI symbols from dead-stripping: `generatePoW` and `benchmark` (PoW), plus required `argon2d_hash_raw`, `argon2i_hash_raw`, `argon2id_hash_raw` and optional `argon2_error_message` (Argon2).
- **Argon2 return type:** `initArgon2()` returns `Argon2` (from `argon2_ffi_base`) backed by the SDK's direct FFI loader rather than `Argon2FfiFlutter`, avoiding `argon2_ffi_base`'s iOS `DynamicLibrary.executable()`-only limitation while remaining compatible with `EncryptedFile` and `Argon2.argon2(...)` callers.
- **Custom Loaders & Isolates:** If your app loads native libraries from custom locations or hooks, configure:
  - `configurePoWLibraryLoader(PowLibraryLoader? loader, {String? libraryPath})`
  - `configureArgon2LibraryLoader(Argon2LibraryLoader? loader, {String? libraryPath})`
  - **Isolate caveat:** Spawned worker isolates (`generatePoW(...)` and `KeyStoreManager.saveKeyStore(...)`) do not inherit top-level main-isolate state. Pass `libraryPath` whenever worker isolates must load from a non-default path; when `libraryPath` is omitted, both `generatePoW(...)` and `KeyStoreManager.saveKeyStore(...)` forward sendable `loader` functions (such as top-level or static functions) to the worker isolate and throw a descriptive `StateError` if a non-sendable closure is configured. Pass `null` for both arguments to restore default platform resolution.

## Contributing

Please check CONTRIBUTING for more details.

## License

The MIT License (MIT). Please check LICENSE for more information.
