import 'dart:convert';

final RegExp _svgRootPrefixRe = RegExp(
  r'^<svg(?:\s|>|/)',
  caseSensitive: false,
);
final RegExp _xmlPrologRe = RegExp(r'^<\?xml[\s\S]*?\?>\s*');
final RegExp _xmlCommentRe = RegExp(r'^<!--[\s\S]*?-->\s*');
final RegExp _svgDoctypeRe = RegExp(
  r'^<!DOCTYPE\s+svg\b[^>]*>\s*',
  caseSensitive: false,
);

/// Returns true when [path] ends with a `.gif` suffix.
bool hasGifPathSuffix(String path) =>
    path.trim().toLowerCase().endsWith('.gif');

/// Validates [declaredMime] and [bytes] magic headers, returning the verified
/// image MIME type or throwing a [FormatException] for non-image payloads.
String validateRemoteImagePayload({
  required String declaredMime,
  required List<int> bytes,
}) {
  final cleanDeclared = declaredMime.split(';').first.trim().toLowerCase();
  if (!cleanDeclared.startsWith('image/')) {
    throw FormatException(
      'Remote payload rejected: non-image MIME type "$cleanDeclared".',
    );
  }
  final sniffed = sniffValidatedImageMimeType(bytes);
  if (sniffed == null) {
    throw FormatException(
      'Remote payload rejected: unrecognized image magic bytes (declared "$cleanDeclared").',
    );
  }
  if (sniffed == 'image/svg+xml' && cleanDeclared != 'image/svg+xml') {
    throw FormatException(
      'Remote payload rejected: SVG content with non-SVG MIME "$cleanDeclared".',
    );
  }
  return sniffed;
}

/// Validates and returns the real image MIME type from [bytes] magic headers
/// (PNG, JPEG, GIF, WebP, BMP, ICO, AVIF/HEIF, or SVG root tag), or `null`
/// when the payload is not a recognized image format.
String? sniffValidatedImageMimeType(List<int> bytes) {
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'image/gif';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return 'image/bmp';
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x00 &&
      bytes[2] == 0x01 &&
      bytes[3] == 0x00) {
    return 'image/x-icon';
  }
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    final ftypMime = _sniffIsoBmffImageBrand(bytes);
    if (ftypMime != null) return ftypMime;
  }
  if (_looksLikeSvgRoot(bytes)) {
    return 'image/svg+xml';
  }
  return null;
}

/// Sniffs common image MIME types from magic header bytes, falling back to
/// optional [fallbackPath] GIF suffix or `application/octet-stream`.
String sniffImageMimeType(List<int> bytes, {String? fallbackPath}) {
  final validated = sniffValidatedImageMimeType(bytes);
  if (validated != null) return validated;
  if (fallbackPath != null && hasGifPathSuffix(fallbackPath)) {
    return 'image/gif';
  }
  return 'application/octet-stream';
}

/// Returns true when the asset represents a GIF image by MIME, magic bytes,
/// or path suffix.
bool isGifMimeOrBytes(String mimeType, List<int> bytes, {String? path}) {
  if (mimeType.toLowerCase() == 'image/gif') return true;
  if (sniffValidatedImageMimeType(bytes) == 'image/gif') return true;
  return path != null && hasGifPathSuffix(path);
}

String? _sniffIsoBmffImageBrand(List<int> bytes) {
  final boxSize =
      (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  final scanEnd = <int>[
    bytes.length,
    boxSize >= 12 ? boxSize : 12,
    64,
  ].reduce((a, b) => a < b ? a : b);

  String brandAt(int offset) => String.fromCharCodes(<int>[
    bytes[offset],
    bytes[offset + 1],
    bytes[offset + 2],
    bytes[offset + 3],
  ]);

  String? classify(String brand) {
    if (brand == 'avif' || brand == 'avis') return 'image/avif';
    if (brand == 'heic' ||
        brand == 'heix' ||
        brand == 'hevc' ||
        brand == 'hevx' ||
        brand == 'mif1' ||
        brand == 'msf1') {
      return 'image/heif';
    }
    return null;
  }

  final major = classify(brandAt(8));
  if (major != null) return major;
  for (var offset = 16; offset + 4 <= scanEnd; offset += 4) {
    final compat = classify(brandAt(offset));
    if (compat != null) return compat;
  }
  return null;
}

bool _looksLikeSvgRoot(List<int> bytes) {
  if (bytes.length < 4) return false;
  final sampleLen = bytes.length > 512 ? 512 : bytes.length;
  final slice = bytes.sublist(0, sampleLen);
  if (slice.contains(0)) return false;
  var text = utf8.decode(slice, allowMalformed: true);
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  text = text.trimLeft();
  while (true) {
    final xmlMatch = _xmlPrologRe.firstMatch(text);
    if (xmlMatch != null) {
      text = text.substring(xmlMatch.end).trimLeft();
      continue;
    }
    final commentMatch = _xmlCommentRe.firstMatch(text);
    if (commentMatch != null) {
      text = text.substring(commentMatch.end).trimLeft();
      continue;
    }
    final doctypeMatch = _svgDoctypeRe.firstMatch(text);
    if (doctypeMatch != null) {
      text = text.substring(doctypeMatch.end).trimLeft();
      continue;
    }
    break;
  }
  return _svgRootPrefixRe.hasMatch(text);
}
