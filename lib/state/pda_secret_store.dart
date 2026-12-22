import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Ciphertext envelope prefix emitted by `SecretStoreHelper` (`AES-256-GCM`).
const String kSecretPayloadPrefix = 'enc:v1:';

/// Contract for encrypting and decrypting persisted secrets on disk.
abstract interface class PdaSecretCipher {
  bool isEncrypted(String value);
  Future<bool> isAvailable();
  Future<String> encrypt(String plaintext);
  Future<String> decrypt(String ciphertext);
}

/// Platform-channel bridge to Android's native `AndroidKeyStore` AES-256-GCM
/// cipher (`SecretStoreHelper.kt`). Falls back to passthrough on non-Android
/// platforms or when the channel is absent in tests.
final class AndroidKeystoreSecretCipher implements PdaSecretCipher {
  AndroidKeystoreSecretCipher({
    this.channel = const MethodChannel('dev.polyglot.polyglot_mobile/secrets'),
    this.forceAndroidPlatform,
  });

  final MethodChannel channel;
  final bool? forceAndroidPlatform;
  bool? _cachedAvailable;

  bool get _isAndroid => forceAndroidPlatform ?? (!kIsWeb && Platform.isAndroid);

  @override
  bool isEncrypted(String value) => value.startsWith(kSecretPayloadPrefix);

  @override
  Future<bool> isAvailable() async {
    if (!_isAndroid) return false;
    final cached = _cachedAvailable;
    if (cached != null) return cached;
    try {
      return _cachedAvailable =
          await channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return _cachedAvailable = false;
    } on PlatformException {
      return _cachedAvailable = false;
    }
  }

  @override
  Future<String> encrypt(String plaintext) async {
    if (plaintext.isEmpty || isEncrypted(plaintext) || !await isAvailable()) {
      return plaintext;
    }
    final encrypted = await channel.invokeMethod<String>(
      'encrypt',
      <String, Object?>{'plaintext': plaintext},
    );
    if (encrypted == null || !isEncrypted(encrypted)) {
      throw StateError('AndroidKeyStore encrypt returned invalid payload');
    }
    return encrypted;
  }

  @override
  Future<String> decrypt(String ciphertext) async {
    if (!isEncrypted(ciphertext) || !await isAvailable()) return ciphertext;
    final plaintext = await channel.invokeMethod<String>(
      'decrypt',
      <String, Object?>{'payload': ciphertext},
    );
    if (plaintext == null) {
      throw StateError('AndroidKeyStore decrypt returned null');
    }
    return plaintext;
  }
}

/// Deterministic reversible [PdaSecretCipher] for unit tests.
@visibleForTesting
final class InMemoryTestSecretCipher implements PdaSecretCipher {
  InMemoryTestSecretCipher({this.available = true, this.xorKey = 0x5A});

  final bool available;
  final int xorKey;

  @override
  bool isEncrypted(String value) => value.startsWith(kSecretPayloadPrefix);

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String> encrypt(String plaintext) async {
    if (!available || plaintext.isEmpty || isEncrypted(plaintext)) {
      return plaintext;
    }
    final masked = <int>[for (final b in utf8.encode(plaintext)) b ^ xorKey];
    return '$kSecretPayloadPrefix${base64Encode(masked)}';
  }

  @override
  Future<String> decrypt(String ciphertext) async {
    if (!isEncrypted(ciphertext) || !available) return ciphertext;
    final masked = base64Decode(ciphertext.substring(kSecretPayloadPrefix.length));
    return utf8.decode(<int>[for (final b in masked) b ^ xorKey]);
  }
}

/// Returns `true` when an environment variable key likely stores a secret.
bool isSensitiveEnvKey(String key) {
  final upper = key.trim().toUpperCase();
  if (upper.isEmpty) return false;
  return upper.contains('API_KEY') ||
      upper.contains('TOKEN') ||
      upper.contains('SECRET') ||
      upper.contains('PASSWORD') ||
      upper.contains('AUTH') ||
      upper.contains('PRIVATE_KEY');
}

/// Encrypts sensitive values in [env] using [cipher] before writing to disk.
Future<Map<String, String>> encryptSensitiveEnvMap(
  Map<String, String> env,
  PdaSecretCipher cipher,
) async {
  if (env.isEmpty || !await cipher.isAvailable()) {
    return Map<String, String>.unmodifiable(env);
  }
  final out = <String, String>{};
  for (final e in env.entries) {
    out[e.key] = (isSensitiveEnvKey(e.key) && e.value.isNotEmpty)
        ? await cipher.encrypt(e.value)
        : e.value;
  }
  return Map<String, String>.unmodifiable(out);
}

/// Decrypts encrypted sensitive values in [env] and flags plaintext migration.
Future<({Map<String, String> env, bool needsMigration})> decryptSensitiveEnvMap(
  Map<String, String> env,
  PdaSecretCipher cipher,
) async {
  if (env.isEmpty) return (env: const <String, String>{}, needsMigration: false);
  final active = await cipher.isAvailable();
  final out = <String, String>{};
  var needsMigration = false;
  for (final e in env.entries) {
    final val = e.value;
    if (isSensitiveEnvKey(e.key) && val.isNotEmpty) {
      if (cipher.isEncrypted(val)) {
        try {
          out[e.key] = await cipher.decrypt(val);
        } catch (err) {
          debugPrint('[PdaSecretStore] Failed decrypting ${e.key}: $err');
        }
      } else {
        out[e.key] = val;
        if (active) needsMigration = true;
      }
    } else {
      out[e.key] = val;
    }
  }
  return (env: Map<String, String>.unmodifiable(out), needsMigration: needsMigration);
}

/// Best-effort backup copy of a corrupt JSON file (`<path>.corrupt.<epochMs>`).
Future<File?> backupCorruptJsonFile(File file) async {
  try {
    if (!file.existsSync()) return null;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return await file.copy('${file.path}.corrupt.$stamp');
  } catch (_) {
    return null;
  }
}

/// Reads a provider JSON list from [file], decrypting sensitive `env` values
/// and transparently rewriting legacy plaintext secrets on disk.
Future<List<Map<String, Object?>>> readEncryptedProvidersFile(
  File file,
  PdaSecretCipher cipher,
) async {
  if (!file.existsSync()) return const <Map<String, Object?>>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException {
    await backupCorruptJsonFile(file);
    return const <Map<String, Object?>>[];
  }
  if (decoded is! List) return const <Map<String, Object?>>[];
  final items = <Map<String, Object?>>[];
  var needsMigration = false;
  for (final raw in decoded) {
    if (raw is! Map<Object?, Object?>) continue;
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final rawEnv = map['env'];
    if (rawEnv is Map<Object?, Object?> && rawEnv.isNotEmpty) {
      final env = <String, String>{
        for (final e in rawEnv.entries)
          if (e.value != null) e.key.toString(): e.value.toString(),
      };
      final dec = await decryptSensitiveEnvMap(env, cipher);
      if (dec.needsMigration) needsMigration = true;
      map['env'] = dec.env;
    }
    items.add(map);
  }
  if (needsMigration) await writeEncryptedProvidersFile(file, items, cipher);
  return items;
}

/// Atomically writes provider JSON maps to [file] with encrypted sensitive env.
Future<void> writeEncryptedProvidersFile(
  File file,
  List<Map<String, Object?>> providersJson,
  PdaSecretCipher cipher,
) async {
  final serialized = <Map<String, Object?>>[];
  for (final item in providersJson) {
    final rawEnv = item['env'];
    if (rawEnv is Map<Object?, Object?> && rawEnv.isNotEmpty) {
      final env = <String, String>{
        for (final e in rawEnv.entries)
          if (e.value != null) e.key.toString(): e.value.toString(),
      };
      serialized.add(<String, Object?>{
        ...item,
        'env': await encryptSensitiveEnvMap(env, cipher),
      });
    } else {
      serialized.add(item);
    }
  }
  final tmp = File('${file.path}.tmp');
  tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(serialized), flush: true);
  try {
    tmp.renameSync(file.path);
  } on FileSystemException {
    if (file.existsSync()) file.deleteSync();
    tmp.renameSync(file.path);
  }
}
