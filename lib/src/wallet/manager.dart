import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:hex/hex.dart';
import 'package:path/path.dart' as path;
import 'package:znn_sdk_dart/src/argon2/argon2.dart';
import 'package:znn_sdk_dart/src/global.dart';
import 'package:znn_sdk_dart/src/wallet/constants.dart';
import 'package:znn_sdk_dart/src/wallet/exceptions.dart';
import 'package:znn_sdk_dart/src/wallet/keystore.dart';
import 'package:znn_sdk_dart/src/wallet/interfaces.dart';
import 'package:znn_sdk_dart/src/wallet/encryptedfile.dart';

class KeyStoreOptions implements WalletOptions {
  final String decryptionPassword;
  KeyStoreOptions(this.decryptionPassword);
}

class SaveKeyStoreArguments {
  final KeyStore store;
  final String password;
  final String name;
  final SendPort port;
  final String? argon2LibraryPath;
  final Argon2LibraryLoader? argon2LibraryLoader;

  SaveKeyStoreArguments(
    this.store,
    this.password,
    this.name,
    this.port, {
    this.argon2LibraryPath,
    this.argon2LibraryLoader,
  });
}

class _SaveKeyStoreSuccess {
  final String encoded;

  const _SaveKeyStoreSuccess(this.encoded);
}

class _SaveKeyStoreFailure {
  final Object error;
  final String stackTrace;

  const _SaveKeyStoreFailure(this.error, this.stackTrace);
}

Future<void> saveKeyStoreFunction(SaveKeyStoreArguments args) async {
  try {
    if (args.argon2LibraryPath != null) {
      configureArgon2LibraryLoader(null, libraryPath: args.argon2LibraryPath);
    } else if (args.argon2LibraryLoader != null) {
      configureArgon2LibraryLoader(args.argon2LibraryLoader);
    }
    final baseAddress = await (await args.store.getAccount()).getAddress();
    final encrypted = await EncryptedFile.encrypt(
      HEX.decode(args.store.entropy),
      args.password,
      metadata: {
        baseAddressKey: baseAddress.toString(),
        walletTypeKey: keyStoreWalletType,
      },
    );
    args.port.send(_SaveKeyStoreSuccess(json.encode(encrypted)));
  } catch (error, stackTrace) {
    final stackString = stackTrace.toString();
    try {
      args.port.send(_SaveKeyStoreFailure(error, stackString));
    } catch (_) {
      args.port.send(
        _SaveKeyStoreFailure(ZnnSdkException(error.toString()), stackString),
      );
    }
  }
}

class KeyStoreManager implements WalletManager {
  final Directory walletPath;

  KeyStoreManager({required this.walletPath});

  Future<KeyStoreDefinition> saveKeyStore(
    KeyStore store,
    String password, {
    String? name,
  }) async {
    name ??= (await store.getKeyPair(0).address).toString();

    final port = ReceivePort();
    final completer = Completer<String>();
    StreamSubscription<dynamic>? sub;
    Isolate? isolate;

    final String encoded;
    try {
      sub = port.listen((Object? message) {
        if (completer.isCompleted) {
          return;
        }
        if (message is _SaveKeyStoreSuccess) {
          completer.complete(message.encoded);
        } else if (message is _SaveKeyStoreFailure) {
          completer.completeError(
            message.error,
            message.stackTrace.isNotEmpty
                ? StackTrace.fromString(message.stackTrace)
                : StackTrace.current,
          );
        } else if (message is List && message.length == 2) {
          final errorDescription =
              message[0]?.toString() ?? 'Unknown KeyStore save isolate error';
          final stackDescription = message[1]?.toString() ?? '';
          completer.completeError(
            RemoteError(errorDescription, stackDescription),
            stackDescription.isNotEmpty
                ? StackTrace.fromString(stackDescription)
                : StackTrace.current,
          );
        } else if (message == null) {
          completer.completeError(
            StateError(
              'KeyStore save isolate exited without returning a result',
            ),
          );
        } else {
          completer.completeError(
            StateError(
              'Unexpected message from KeyStore save isolate: $message',
            ),
          );
        }
      });

      final isolateLibraryPath = configuredArgon2LibraryPath;
      final isolateLibraryLoader =
          isolateLibraryPath == null ? configuredArgon2LibraryLoader : null;
      final args = SaveKeyStoreArguments(
        store,
        password,
        name,
        port.sendPort,
        argon2LibraryPath: isolateLibraryPath,
        argon2LibraryLoader: isolateLibraryLoader,
      );
      try {
        isolate = await Isolate.spawn<SaveKeyStoreArguments>(
          saveKeyStoreFunction,
          args,
          onError: port.sendPort,
          onExit: port.sendPort,
          errorsAreFatal: true,
        );
      } on ArgumentError catch (e) {
        if (isolateLibraryLoader != null) {
          throw StateError(
            'Configured Argon2LibraryLoader cannot be sent to the KeyStore '
            'save worker isolate ($e). Pass a sendable loader or provide '
            'libraryPath to configureArgon2LibraryLoader(loader, '
            'libraryPath: ...).',
          );
        }
        rethrow;
      }

      encoded = await completer.future;
    } finally {
      await sub?.cancel();
      port.close();
      isolate?.kill(priority: Isolate.immediate);
    }

    final location = File(path.join(walletPath.path, name));
    await location.writeAsString(encoded);
    logger.fine('Saved keystore ${path.basename(location.path)}');
    return KeyStoreDefinition(file: location);
  }

  Future<KeyStore> readKeyStore(String password, File keyStoreFile) async {
    if (!keyStoreFile.existsSync()) {
      throw WalletException('Given keyStore does not exist ($keyStoreFile)');
    }
    var content = await keyStoreFile.readAsString();
    var file = EncryptedFile.fromJson(json.decode(content));
    if (file.metadata != null &&
        file.metadata![walletTypeKey] != null &&
        file.metadata![walletTypeKey] != keyStoreWalletType) {
      throw WalletException(
        'Wallet type (${file.metadata![walletTypeKey]}) is not supported',
      );
    }
    var seed = await file.decrypt(password);
    return KeyStore.fromEntropy(HEX.encode(seed));
  }

  Future<KeyStoreDefinition?> findKeyStore(String name) async {
    for (var file in walletPath.listSync()) {
      if (path.basename(file.path) == name) {
        if (file is File) {
          return KeyStoreDefinition(file: file);
        } else {
          throw WalletException('Given keyStore is not a file ($name)');
        }
      }
    }
    return null;
  }

  Future<List<KeyStoreDefinition>> listAllKeyStores() async {
    var keyStoreList = <KeyStoreDefinition>[];
    for (var keyStore in walletPath.listSync()) {
      if (keyStore is File) {
        keyStoreList.add(KeyStoreDefinition(file: keyStore));
      }
    }
    return keyStoreList;
  }

  Future<KeyStoreDefinition> createNew(String passphrase, String? name) async {
    var store = await KeyStore.newRandom();
    var keyStore = await saveKeyStore(store, passphrase, name: name);
    return keyStore;
  }

  Future<KeyStoreDefinition> createFromMnemonic(
    String mnemonic,
    String passphrase,
    String? name,
  ) async {
    var store = KeyStore.fromMnemonic(mnemonic);
    return await saveKeyStore(store, passphrase, name: name);
  }

  Future<Iterable<WalletDefinition>> getWalletDefinitions() async {
    return listAllKeyStores();
  }

  Future<Wallet> getWallet(
    WalletDefinition walletDefinition, [
    WalletOptions? walletOptions,
  ]) async {
    if (!(walletDefinition is KeyStoreDefinition)) {
      throw Exception(
        "Unsupported wallet definition ${walletDefinition.runtimeType}.",
      );
    }
    if (!(walletOptions is KeyStoreOptions)) {
      throw Exception(
        "Unsupported wallet options ${walletOptions.runtimeType}.",
      );
    }
    return await readKeyStore(
      walletOptions.decryptionPassword,
      walletDefinition.file,
    );
  }

  Future<bool> supportsWallet(WalletDefinition walletDefinition) async {
    if (walletDefinition is KeyStoreDefinition) {
      for (var definition in await getWalletDefinitions()) {
        if (definition.walletId == walletDefinition.walletId) return true;
      }
    }
    return false;
  }
}
