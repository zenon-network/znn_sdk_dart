# Argon2 package

This module provides a direct `dart:ffi` loader and `Argon2` implementation
(compatible with `package:argon2_ffi_base`) backed by the native
`argon2d_hash_raw`, `argon2i_hash_raw`, and `argon2id_hash_raw` symbols
(required) plus `argon2_error_message` (optional) from
[`zenon-network/argon2_ffi`](https://github.com/zenon-network/argon2_ffi).

## Library resolution

- **Android:** Loads `libargon2_ffi.so` directly via `DynamicLibrary.open('libargon2_ffi.so')`
  (resolved by Android's dynamic linker from `jniLibs/<abi>/`; Android 15+ requires 16 KB ELF page alignment).
- **iOS:** Probes `DynamicLibrary.open('argon2_ffi.framework/argon2_ffi')`, then
  `DynamicLibrary.process()`, then `DynamicLibrary.executable()` until
  `argon2d_hash_raw`, `argon2i_hash_raw`, and `argon2id_hash_raw` are resolved
  (plus optional `argon2_error_message`; supports both dynamic `.xcframework`
  embedding and static linking).
- **Desktop (macOS, Linux, Windows):** Searches local application/bundle paths and SDK `blobs/`
  before falling back to a guarded pub-cache scan (`libargon2_ffi.dylib` on macOS,
  `libargon2_ffi_plugin.so` / `libargon2_ffi.so` on Linux, `argon2_ffi_plugin.dll` on Windows).
- **Custom override:** Call `configureArgon2LibraryLoader(loader, libraryPath: ...)` to override
  library loading (pass `libraryPath` when spawned isolates such as `KeyStoreManager.saveKeyStore`
  need to load from a non-default path).

Prebuilt desktop binaries are bundled under `blobs/`. For mobile (16 KB-aligned Android `.so`
files and iOS `.xcframework`), obtain release artifacts or build from source at
[`zenon-network/argon2_ffi`](https://github.com/zenon-network/argon2_ffi).
