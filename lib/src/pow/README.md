# PoW package

This module provides `dart:ffi` wrappers for the native PoW links library from
[`zenon-network/znn-pow-links-cpp`](https://github.com/zenon-network/znn-pow-links-cpp).

These wrappers export 2 primary calls:

- `generatePoW(hash, difficulty)` runs in a background `Isolate` and selects a
  random `nonce` until it finds one satisfying `difficulty`.
- `benchmarkPoW(difficulty)` searches nonces deterministically from zero to
  benchmark PoW performance across platforms.

## Library resolution

- **Android:** Loads `libpow_links.so` directly via
  `DynamicLibrary.open('libpow_links.so')` (resolved by Android's dynamic linker
  from `jniLibs/<abi>/`; Android 15+ requires 16 KB ELF page alignment).
- **iOS:** Probes `DynamicLibrary.open('pow_links.framework/pow_links')`, then
  `DynamicLibrary.process()`, then `DynamicLibrary.executable()` until both
  `generatePoW` and `benchmark` are resolved (supporting both dynamic
  `.xcframework` embedding and static linking).
- **Desktop (macOS, Linux, Windows):** Searches local application/bundle paths
  (working directory, executable directory, `<exeDir>/lib`, macOS `Resources`,
  and SDK `blobs/`) before falling back to a guarded pub-cache scan
  (`libpow_links.dylib` on macOS, `libpow_links.so` on Linux,
  `libpow_links.dll` on Windows).
- **Custom override:** Call `configurePoWLibraryLoader(loader, libraryPath: ...)`
  to override library loading and reset cached FFI bindings. Because
  `generatePoW` spawns a worker `Isolate`, pass either a sendable `loader`
  closure or an explicit `libraryPath`.

Prebuilt desktop binaries are bundled under `blobs/`. For mobile (16 KB-aligned
Android `.so` files and iOS `.xcframework`), obtain release artifacts or build
from source at
[`zenon-network/znn-pow-links-cpp`](https://github.com/zenon-network/znn-pow-links-cpp).
