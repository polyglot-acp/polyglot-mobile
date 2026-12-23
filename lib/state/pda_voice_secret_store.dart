import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_secret_store.dart';

/// Persistence contract for the BYOK voice STT API key (ADR 0013).
///
/// Kept strictly separate from `pda_settings.json` and encrypted via Android
/// Keystore (`SecretStoreHelper`) so plaintext keys never touch settings JSON
/// or logs.
abstract interface class PdaVoiceSecretStore {
  Future<String> loadApiKey();
  Future<void> saveApiKey(String apiKey);
  Future<void> clearApiKey();
}

/// Hardware-Keystore-backed [PdaVoiceSecretStore] storing an encrypted envelope
/// (`enc:v1:...`) inside `<appSupportDir>/pda_voice_secrets.json`.
final class KeystorePdaVoiceSecretStore implements PdaVoiceSecretStore {
  KeystorePdaVoiceSecretStore({
    Future<Directory> Function()? directoryProvider,
    PdaSecretCipher? secretCipher,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationSupportDirectory,
       _secretCipher = secretCipher ?? AndroidKeystoreSecretCipher();

  static const String _fileName = 'pda_voice_secrets.json';
  final Future<Directory> Function() _directoryProvider;
  final PdaSecretCipher _secretCipher;
  Future<void> _writeQueue = Future<void>.value();
  int _writeSeq = 0;

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, _fileName));
  }

  @override
  Future<String> loadApiKey() async {
    try {
      final file = await _resolveFile();
      if (!file.existsSync()) return '';
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return '';
      final encrypted = (decoded['dashscopeApiKey'] as String?)?.trim() ?? '';
      if (encrypted.isEmpty) return '';
      if (!_secretCipher.isEncrypted(encrypted)) {
        // Refuse to trust plaintext secrets on disk; clear cleanly.
        return '';
      }
      return await _secretCipher.decrypt(encrypted);
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> saveApiKey(String apiKey) {
    final clean = apiKey.trim();
    if (clean.isEmpty) return clearApiKey();
    final next = _writeQueue.then((_) => _writeEncrypted(clean));
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeEncrypted(String cleanKey) async {
    if (!await _secretCipher.isAvailable()) {
      throw StateError(
        'Android Keystore encryption is unavailable; refusing to persist plaintext API key.',
      );
    }
    final ciphertext = await _secretCipher.encrypt(cleanKey);
    if (!_secretCipher.isEncrypted(ciphertext)) {
      throw StateError('Secret cipher failed to produce encrypted payload.');
    }
    final file = await _resolveFile();
    final tmp = File('${file.path}.${++_writeSeq}.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'version': 1,
      'dashscopeApiKey': ciphertext,
    });
    await tmp.writeAsString(encoded, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (file.existsSync()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    }
  }

  @override
  Future<void> clearApiKey() {
    final next = _writeQueue.then((_) async {
      final file = await _resolveFile();
      if (file.existsSync()) {
        await file.delete();
      }
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }
}

/// In-memory [PdaVoiceSecretStore] for deterministic unit and widget tests.
final class MemoryPdaVoiceSecretStore implements PdaVoiceSecretStore {
  MemoryPdaVoiceSecretStore([this._apiKey = '']);

  String _apiKey;

  String get current => _apiKey;

  @override
  Future<String> loadApiKey() async => _apiKey;

  @override
  Future<void> saveApiKey(String apiKey) async {
    _apiKey = apiKey.trim();
  }

  @override
  Future<void> clearApiKey() async {
    _apiKey = '';
  }
}

/// Returns a safe masked preview of an API key for UI display (never logs or
/// exposes the full secret).
String maskVoiceApiKey(String rawKey) {
  final clean = rawKey.trim();
  if (clean.isEmpty) return '';
  if (clean.length <= 2) return '••••';
  if (clean.length <= 8) return '••••${clean.substring(clean.length - 2)}';
  return '${clean.substring(0, 3)}••••${clean.substring(clean.length - 4)}';
}
