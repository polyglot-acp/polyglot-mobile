import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_secret_store.dart';

/// Domain-separation prefix for Ed25519 Proof-of-Possession signatures
/// submitted during `POST /v1/pair`.
///
/// Matches `polyglot-server/internal/auth/peer_key.go` (`PairKeyProofPrefix`).
const String kPairKeyProofPrefix = 'polyglot-pair-key-v1:';

/// Domain-separation prefix for Ed25519 Proof-of-Possession signatures
/// submitted during `PUT /v1/devices/me/peer-key`.
///
/// Matches `polyglot-server/internal/auth/peer_key.go` (`PeerKeyProofPrefix`).
const String kPeerKeyProofPrefix = 'polyglot-peer-key-v1:';

const int _kEd25519SeedBytes = 32;
const int _kEd25519PublicKeyBytes = 32;
const int _kEd25519PublicKeyHexLength = _kEd25519PublicKeyBytes * 2;
const int _kEd25519SignatureBytes = 64;
const int _kEd25519SignatureHexLength = _kEd25519SignatureBytes * 2;

/// All 5 distinct 255-bit little-endian y-coordinates covering the 8-element
/// Ed25519 torsion subgroup `E[8]`, matching `polyglot-server`'s
/// `ed25519SmallOrderYCoords` rejection guard.
final List<Uint8List> _kEd25519SmallOrderYCoords = <Uint8List>[
  // Order 1: y = 1
  Uint8List.fromList(<int>[0x01, ...List<int>.filled(31, 0x00)]),
  // Order 2: y = p - 1 = 2^255 - 20
  Uint8List.fromList(<int>[0xec, ...List<int>.filled(30, 0xff), 0x7f]),
  // Order 4 (both sign bits): y = 0
  Uint8List(32),
  // Order 8 (both sign bits): y = y8_a
  Uint8List.fromList(<int>[
    0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0,
    0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0,
    0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39,
    0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05,
  ]),
  // Order 8 (both sign bits): y = y8_b
  Uint8List.fromList(<int>[
    0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f,
    0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f,
    0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6,
    0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a,
  ]),
];

String _encodeLowerHex(List<int> bytes) {
  final buf = StringBuffer();
  for (final byte in bytes) {
    buf.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

Uint8List? _tryDecodeStrictLowerHex(String raw, int expectedBytes) {
  if (raw.length != expectedBytes * 2) return null;
  final out = Uint8List(expectedBytes);
  for (var i = 0; i < expectedBytes; i++) {
    final hi = _lowerHexNibble(raw.codeUnitAt(i * 2));
    final lo = _lowerHexNibble(raw.codeUnitAt(i * 2 + 1));
    if (hi < 0 || lo < 0) return null;
    out[i] = (hi << 4) | lo;
  }
  return out;
}

int _lowerHexNibble(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return -1;
}

bool _isNonCanonicalEd25519Y(Uint8List y) {
  if (y[31] != 0x7f) return false;
  for (var i = 1; i <= 30; i++) {
    if (y[i] != 0xff) return false;
  }
  return y[0] >= 0xed;
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

bool _isSmallOrderEd25519Point(Uint8List raw) {
  if (raw.length != _kEd25519PublicKeyBytes) return true;
  final y = Uint8List.fromList(raw);
  y[31] &= 0x7f;
  if (_isNonCanonicalEd25519Y(y)) return true;
  for (final torsionY in _kEd25519SmallOrderYCoords) {
    if (_bytesEqual(y, torsionY)) return true;
  }
  return false;
}

/// Returns `true` iff [publicKeyHex] is strictly 64 lowercase hexadecimal
/// characters representing a canonical, non-small-order 32-byte Ed25519 public
/// key.
bool isValidEd25519PublicKeyHex(String publicKeyHex) {
  if (publicKeyHex.length != _kEd25519PublicKeyHexLength) return false;
  final decoded = _tryDecodeStrictLowerHex(
    publicKeyHex,
    _kEd25519PublicKeyBytes,
  );
  if (decoded == null) return false;
  return !_isSmallOrderEd25519Point(decoded);
}

/// Canonical UTF-8 Proof-of-Possession message signed for `POST /v1/pair`.
///
/// Byte-for-byte identical to `polyglot-server`'s `BuildPairKeyProofMessage`.
String buildPairKeyProofMessage(String pairingCode, String publicKeyHex) =>
    '$kPairKeyProofPrefix${pairingCode.trim()}:$publicKeyHex';

/// Canonical UTF-8 Proof-of-Possession message signed for
/// `PUT /v1/devices/me/peer-key`.
///
/// Byte-for-byte identical to `polyglot-server`'s `BuildPeerKeyProofMessage`.
String buildPeerKeyProofMessage(String deviceId, String publicKeyHex) =>
    '$kPeerKeyProofPrefix${deviceId.trim()}:$publicKeyHex';

/// Verifies a 128-character lowercase hex Ed25519 signature against
/// [publicKeyHex] and [message].
Future<bool> verifyEd25519HexSignature({
  required String publicKeyHex,
  required List<int> message,
  required String signatureHex,
}) async {
  if (!isValidEd25519PublicKeyHex(publicKeyHex)) return false;
  final pubBytes = _tryDecodeStrictLowerHex(
    publicKeyHex,
    _kEd25519PublicKeyBytes,
  );
  final sigBytes = _tryDecodeStrictLowerHex(
    signatureHex.trim(),
    _kEd25519SignatureBytes,
  );
  if (pubBytes == null || sigBytes == null) return false;
  final algorithm = Ed25519();
  return algorithm.verify(
    message,
    signature: Signature(
      sigBytes,
      publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
    ),
  );
}

/// Generates a cryptographically strong 32-byte Ed25519 private seed.
Uint8List generateEd25519Seed() {
  final rng = Random.secure();
  return Uint8List.fromList(
    List<int>.generate(_kEd25519SeedBytes, (_) => rng.nextInt(256)),
  );
}

/// Persistent on-device Ed25519 peer identity handle (`PLG-41`).
///
/// The private key seed stays encapsulated inside this object and is never
/// exposed through getters, serialization, or [toString].
@immutable
final class PdaPeerIdentity {
  PdaPeerIdentity._(
    this._keyPair, {
    required this.publicKeyHex,
    required Uint8List publicKeyBytes,
    required DateTime createdAt,
  }) : _publicKeyBytes = Uint8List.fromList(publicKeyBytes),
       createdAt = createdAt.toUtc();

  static final Ed25519 _ed25519 = Ed25519();

  /// Derives a [PdaPeerIdentity] from a 32-byte Ed25519 seed.
  static Future<PdaPeerIdentity> fromSeed(
    Uint8List seed, {
    DateTime? createdAt,
  }) async {
    if (seed.length != _kEd25519SeedBytes) {
      throw ArgumentError.value(
        seed.length,
        'seed.length',
        'Ed25519 seed must be exactly $_kEd25519SeedBytes bytes.',
      );
    }
    final keyPair = await _ed25519.newKeyPairFromSeed(Uint8List.fromList(seed));
    final publicKey = await keyPair.extractPublicKey();
    final pubBytes = Uint8List.fromList(publicKey.bytes);
    final pubHex = _encodeLowerHex(pubBytes);
    if (!isValidEd25519PublicKeyHex(pubHex)) {
      throw StateError('Derived Ed25519 public key failed canonical validation.');
    }
    return PdaPeerIdentity._(
      keyPair,
      publicKeyHex: pubHex,
      publicKeyBytes: pubBytes,
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
    );
  }

  final SimpleKeyPair _keyPair;
  final Uint8List _publicKeyBytes;

  /// Canonical 64-character lowercase hexadecimal Ed25519 public key.
  final String publicKeyHex;

  /// UTC timestamp when this device identity keypair was generated.
  final DateTime createdAt;

  /// Returns a defensive copy of the 32-byte raw Ed25519 public key.
  Uint8List get publicKeyBytes => Uint8List.fromList(_publicKeyBytes);

  /// Signs the canonical `POST /v1/pair` Proof-of-Possession challenge
  /// (`"polyglot-pair-key-v1:<pairingCode>:<publicKeyHex>"`) and returns a
  /// 128-character lowercase hex Ed25519 signature.
  Future<String> signPairKeyProof(String pairingCode) async {
    final trimmedCode = pairingCode.trim();
    if (trimmedCode.isEmpty) {
      throw ArgumentError.value(
        pairingCode,
        'pairingCode',
        'Pairing code cannot be empty.',
      );
    }
    final msg = utf8.encode(buildPairKeyProofMessage(trimmedCode, publicKeyHex));
    return _signToHex(msg);
  }

  /// Signs the canonical `PUT /v1/devices/me/peer-key` Proof-of-Possession
  /// challenge (`"polyglot-peer-key-v1:<deviceId>:<publicKeyHex>"`) and
  /// returns a 128-character lowercase hex Ed25519 signature.
  Future<String> signPeerKeyProof(String deviceId) async {
    final trimmedId = deviceId.trim();
    if (trimmedId.isEmpty) {
      throw ArgumentError.value(
        deviceId,
        'deviceId',
        'Device ID cannot be empty.',
      );
    }
    final msg = utf8.encode(buildPeerKeyProofMessage(trimmedId, publicKeyHex));
    return _signToHex(msg);
  }

  /// Signs raw direct-link handshake transcript bytes (e.g.
  /// `DirectAuthTranscript.toClientSigningBytes()` for `PLG-42`) and returns
  /// a 128-character lowercase hex Ed25519 signature.
  Future<String> signDirectTranscript(Uint8List transcript) async {
    if (transcript.isEmpty) {
      throw ArgumentError.value(
        transcript.length,
        'transcript',
        'Transcript bytes cannot be empty.',
      );
    }
    return _signToHex(transcript);
  }

  /// Extracts a freshly allocated 32-byte copy of this device's Ed25519
  /// private seed strictly for binding local QUIC/iroh transport endpoints
  /// (`PLG-43`).
  ///
  /// Callers MUST overwrite the returned [Uint8List] with zeroes inside a
  /// `try/finally` block immediately after passing it to the transport layer.
  Future<Uint8List> extractTransportSeedBytes() async {
    final raw = await _keyPair.extractPrivateKeyBytes();
    try {
      if (raw.length != _kEd25519SeedBytes) {
        throw StateError(
          'Unexpected Ed25519 private seed length (${raw.length}).',
        );
      }
      return Uint8List.fromList(raw);
    } finally {
      try {
        raw.fillRange(0, raw.length, 0);
      } catch (_) {
        // Best-effort zeroization if the backing list is unmodifiable.
      }
    }
  }

  Future<String> _signToHex(List<int> message) async {
    final sig = await _ed25519.sign(message, keyPair: _keyPair);
    final hex = _encodeLowerHex(sig.bytes);
    if (hex.length != _kEd25519SignatureHexLength) {
      throw StateError('Unexpected Ed25519 signature length.');
    }
    return hex;
  }

  @override
  String toString() =>
      'PdaPeerIdentity(publicKeyHex: ${publicKeyHex.substring(0, 8)}...)';
}

/// Persistence contract for the device's long-lived Ed25519 peer identity
/// (`PLG-41`).
abstract interface class PdaPeerIdentityStore {
  /// Synchronously returns the cached identity once loaded, or `null` before
  /// [loadOrCreate] completes.
  PdaPeerIdentity? get cachedIdentity;

  /// Loads the persisted Ed25519 identity or generates and atomically persists
  /// a new hardware-encrypted seed on first launch.
  Future<PdaPeerIdentity> loadOrCreate();

  /// Returns the canonical 64-character lowercase hex Ed25519 public key.
  Future<String> getPublicKeyHex();

  /// Signs the canonical `POST /v1/pair` PoP message for [pairingCode].
  Future<String> signPairKeyProof(String pairingCode);

  /// Signs the canonical `PUT /v1/devices/me/peer-key` PoP message for [deviceId].
  Future<String> signPeerKeyProof(String deviceId);

  /// Signs raw direct-link handshake transcript bytes for `PLG-42`.
  Future<String> signDirectTranscript(Uint8List transcript);

  /// Extracts a freshly allocated 32-byte copy of the device's Ed25519 private
  /// seed for binding local QUIC/iroh transport endpoints (`PLG-43`).
  ///
  /// Callers MUST overwrite the returned [Uint8List] with zeroes in a
  /// `try/finally` block immediately after use.
  Future<Uint8List> extractTransportSeedBytes();

  /// Deletes the stored identity and clears the in-memory cache.
  Future<void> clear();
}

/// Keystore-backed [PdaPeerIdentityStore] persisting the 32-byte Ed25519 seed
/// encrypted via [PdaSecretCipher] (`enc:v1:...`) at
/// `<appSupportDir>/pda_peer_identity.json`.
///
/// Refuses to persist or trust plaintext private key material on disk.
final class FilePdaPeerIdentityStore implements PdaPeerIdentityStore {
  FilePdaPeerIdentityStore({
    Future<Directory> Function()? directoryProvider,
    PdaSecretCipher? secretCipher,
    Uint8List Function()? seedGenerator,
    DateTime Function()? clock,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationSupportDirectory,
       _secretCipher = secretCipher ?? AndroidKeystoreSecretCipher(),
       _seedGenerator = seedGenerator ?? generateEd25519Seed,
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();
  static const String _fileName = 'pda_peer_identity.json';

  final Future<Directory> Function() _directoryProvider;
  final PdaSecretCipher _secretCipher;
  final Uint8List Function() _seedGenerator;
  final DateTime Function() _clock;

  PdaPeerIdentity? _cached;
  Future<PdaPeerIdentity>? _loadInFlight;
  Future<void> _writeQueue = Future<void>.value();
  int _writeSeq = 0;

  @override
  PdaPeerIdentity? get cachedIdentity => _cached;

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, _fileName));
  }

  @override
  Future<PdaPeerIdentity> loadOrCreate() async {
    final cached = _cached;
    if (cached != null) return cached;
    final inflight = _loadInFlight;
    if (inflight != null) return inflight;

    final future = _loadOrCreateInternal();
    _loadInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_loadInFlight, future)) {
        _loadInFlight = null;
      }
    }
  }

  Future<PdaPeerIdentity> _loadOrCreateInternal() async {
    if (!await _secretCipher.isAvailable()) {
      throw StateError(
        'Android Keystore encryption is unavailable; refusing to persist plaintext peer identity seed.',
      );
    }

    final file = await _resolveFile();
    if (file.existsSync()) {
      final loaded = await _tryLoadExisting(file);
      if (loaded != null) {
        _cached = loaded;
        return loaded;
      }
      await backupCorruptJsonFile(file);
    }

    final seed = Uint8List.fromList(_seedGenerator());
    try {
      if (seed.length != _kEd25519SeedBytes) {
        throw StateError(
          'Seed generator returned ${seed.length} bytes; expected $_kEd25519SeedBytes.',
        );
      }
      final createdAt = _clock().toUtc();
      final identity = await PdaPeerIdentity.fromSeed(seed, createdAt: createdAt);
      await _persistSeed(file: file, seed: seed, identity: identity);
      _cached = identity;
      return identity;
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  Future<PdaPeerIdentity?> _tryLoadExisting(File file) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on FormatException {
      return null;
    } catch (_) {
      return null;
    }
    if (decoded is! Map<Object?, Object?>) return null;

    final encryptedSeed = (decoded['encryptedSeed'] as String?)?.trim() ?? '';
    final storedPubHex = (decoded['publicKeyHex'] as String?)?.trim() ?? '';
    if (encryptedSeed.isEmpty || !_secretCipher.isEncrypted(encryptedSeed)) {
      return null;
    }

    try {
      final decryptedBase64 = await _secretCipher.decrypt(encryptedSeed);
      final seedBytes = Uint8List.fromList(base64Decode(decryptedBase64.trim()));
      try {
        if (seedBytes.length != _kEd25519SeedBytes) return null;
        final rawCreatedAt = decoded['createdAt'];
        final createdAt = rawCreatedAt is String
            ? DateTime.tryParse(rawCreatedAt)?.toUtc()
            : null;
        final identity = await PdaPeerIdentity.fromSeed(
          seedBytes,
          createdAt: createdAt ?? _clock().toUtc(),
        );
        if (storedPubHex.isNotEmpty && storedPubHex != identity.publicKeyHex) {
          return null;
        }
        return identity;
      } finally {
        seedBytes.fillRange(0, seedBytes.length, 0);
      }
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistSeed({
    required File file,
    required Uint8List seed,
    required PdaPeerIdentity identity,
  }) {
    final seedCopy = Uint8List.fromList(seed);
    final next = _writeQueue.then((_) async {
      try {
        final ciphertext = await _secretCipher.encrypt(base64Encode(seedCopy));
        if (!_secretCipher.isEncrypted(ciphertext)) {
          throw StateError(
            'Secret cipher failed to produce encrypted peer identity payload.',
          );
        }
        final tmp = File('${file.path}.${++_writeSeq}.tmp');
        final encoded = const JsonEncoder.withIndent('  ').convert(
          <String, Object?>{
            'version': 1,
            'algorithm': 'ed25519',
            'publicKeyHex': identity.publicKeyHex,
            'encryptedSeed': ciphertext,
            'createdAt': identity.createdAt.toUtc().toIso8601String(),
          },
        );
        await tmp.writeAsString(encoded, flush: true);
        try {
          await tmp.rename(file.path);
        } on FileSystemException {
          if (file.existsSync()) {
            await file.delete();
          }
          await tmp.rename(file.path);
        }
      } finally {
        seedCopy.fillRange(0, seedCopy.length, 0);
      }
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<String> getPublicKeyHex() async => (await loadOrCreate()).publicKeyHex;

  @override
  Future<String> signPairKeyProof(String pairingCode) async =>
      (await loadOrCreate()).signPairKeyProof(pairingCode);

  @override
  Future<String> signPeerKeyProof(String deviceId) async =>
      (await loadOrCreate()).signPeerKeyProof(deviceId);

  @override
  Future<String> signDirectTranscript(Uint8List transcript) async =>
      (await loadOrCreate()).signDirectTranscript(transcript);

  @override
  Future<Uint8List> extractTransportSeedBytes() async =>
      (await loadOrCreate()).extractTransportSeedBytes();

  @override
  Future<void> clear() {
    _cached = null;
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

/// Deterministic in-memory [PdaPeerIdentityStore] for unit and widget tests.
final class MemoryPdaPeerIdentityStore implements PdaPeerIdentityStore {
  MemoryPdaPeerIdentityStore({
    Uint8List? initialSeed,
    DateTime Function()? clock,
  }) : _initialSeed = initialSeed == null ? null : Uint8List.fromList(initialSeed),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  final Uint8List? _initialSeed;
  final DateTime Function() _clock;
  PdaPeerIdentity? _cached;

  @override
  PdaPeerIdentity? get cachedIdentity => _cached;

  @override
  Future<PdaPeerIdentity> loadOrCreate() async {
    final existing = _cached;
    if (existing != null) return existing;
    final seed = _initialSeed != null
        ? Uint8List.fromList(_initialSeed)
        : generateEd25519Seed();
    final identity = await PdaPeerIdentity.fromSeed(
      seed,
      createdAt: _clock().toUtc(),
    );
    _cached = identity;
    return identity;
  }

  @override
  Future<String> getPublicKeyHex() async => (await loadOrCreate()).publicKeyHex;

  @override
  Future<String> signPairKeyProof(String pairingCode) async =>
      (await loadOrCreate()).signPairKeyProof(pairingCode);

  @override
  Future<String> signPeerKeyProof(String deviceId) async =>
      (await loadOrCreate()).signPeerKeyProof(deviceId);

  @override
  Future<String> signDirectTranscript(Uint8List transcript) async =>
      (await loadOrCreate()).signDirectTranscript(transcript);

  @override
  Future<Uint8List> extractTransportSeedBytes() async =>
      (await loadOrCreate()).extractTransportSeedBytes();

  @override
  Future<void> clear() async {
    _cached = null;
  }
}
