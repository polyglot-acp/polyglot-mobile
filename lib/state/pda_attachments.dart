import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:meta/meta.dart';

/// Maximum number of attachments queued in a single composer message.
const int kMaxPendingAttachments = 8;

/// Safety cap for combined encoded payload bytes in one remote `prompt.send`
/// message so it remains comfortably under the Relay Hub 16 MiB frame limit.
const int kMaxTotalRemoteAttachmentBytes = 10 * 1024 * 1024;

/// Formats a byte count into a compact human-readable label (e.g. `184 KB`).
String formatAttachmentSize(int? bytes) {
  if (bytes == null || bytes < 0) return '';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024.0;
  if (kb < 1024.0) return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
  final mb = kb / 1024.0;
  return '${mb.toStringAsFixed(1)} MB';
}

/// Lightweight attachment summary parsed from `session.snapshot` /
/// `session.delta` / `session.entries.page` `user_prompt` entries.
@immutable
final class PdaEntryAttachmentSummary {
  const PdaEntryAttachmentSummary({
    required this.kind,
    required this.displayName,
    this.path,
    this.relativePath,
    this.sizeLabel,
    this.mimeType,
    this.byteSize,
  });

  factory PdaEntryAttachmentSummary.fromJson(Map<String, Object?> json) {
    final byteSizeRaw = json['byteSize'];
    final byteSize = byteSizeRaw is num ? byteSizeRaw.toInt() : null;
    final rawSizeLabel = (json['sizeLabel'] as String?)?.trim();
    return PdaEntryAttachmentSummary(
      kind: ((json['kind'] as String?)?.trim().toLowerCase() ?? 'file'),
      displayName:
          ((json['displayName'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['displayName']! as String).trim()
          : ((json['relativePath'] as String?)?.trim() ??
                (json['path'] as String?)?.trim() ??
                'Attachment'),
      path: (json['path'] as String?)?.trim(),
      relativePath: (json['relativePath'] as String?)?.trim(),
      sizeLabel: (rawSizeLabel != null && rawSizeLabel.isNotEmpty)
          ? rawSizeLabel
          : (byteSize != null ? formatAttachmentSize(byteSize) : null),
      mimeType: (json['mimeType'] as String?)?.trim(),
      byteSize: byteSize,
    );
  }

  static List<PdaEntryAttachmentSummary> listFromJson(Object? raw) {
    if (raw is! List) return const <PdaEntryAttachmentSummary>[];
    final items = <PdaEntryAttachmentSummary>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.map((k, v) => MapEntry(k.toString(), v));
      items.add(PdaEntryAttachmentSummary.fromJson(map));
    }
    return List<PdaEntryAttachmentSummary>.unmodifiable(items);
  }

  final String kind;
  final String displayName;
  final String? path;
  final String? relativePath;
  final String? sizeLabel;
  final String? mimeType;
  final int? byteSize;

  bool get isImage =>
      kind == 'image' || (mimeType?.toLowerCase().startsWith('image/') ?? false);
}

/// Staged attachment waiting inside the mobile composer before dispatch.
final class PdaPendingAttachment {
  PdaPendingAttachment({
    required this.id,
    required this.kind,
    required this.displayName,
    required this.mimeType,
    required this.byteSize,
    required this.localPath,
    this.bytesBase64,
    this.textContent,
  });

  factory PdaPendingAttachment.fromPlatformMap(
    Map<Object?, Object?> raw, {
    required String id,
  }) {
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final kind = ((map['kind'] as String?)?.trim().toLowerCase() == 'image')
        ? 'image'
        : 'file';
    final displayName =
        ((map['displayName'] as String?)?.trim().isNotEmpty ?? false)
        ? (map['displayName']! as String).trim()
        : 'attachment';
    final mimeType =
        ((map['mimeType'] as String?)?.trim().isNotEmpty ?? false)
        ? (map['mimeType']! as String).trim()
        : (kind == 'image' ? 'image/jpeg' : 'application/octet-stream');
    final byteSizeRaw = map['byteSize'];
    final byteSize = byteSizeRaw is num ? byteSizeRaw.toInt() : 0;
    final localPath = (map['localPath'] as String?)?.trim() ?? '';
    final bytesBase64 = (map['bytesBase64'] as String?)?.trim();
    final textContent = map['textContent'] as String?;
    return PdaPendingAttachment(
      id: id,
      kind: kind,
      displayName: displayName,
      mimeType: mimeType,
      byteSize: byteSize,
      localPath: localPath,
      bytesBase64: (bytesBase64 != null && bytesBase64.isNotEmpty)
          ? bytesBase64
          : null,
      textContent: (textContent != null && textContent.isNotEmpty)
          ? textContent
          : null,
    );
  }

  final String id;
  final String kind;
  final String displayName;
  final String mimeType;
  final int byteSize;
  final String localPath;
  final String? bytesBase64;
  final String? textContent;

  Uint8List? _cachedPreviewBytes;
  bool _decodedPreview = false;

  bool get isImage => kind == 'image';
  bool get hasTextContent => textContent != null && textContent!.isNotEmpty;
  String get sizeLabel => formatAttachmentSize(byteSize);

  /// Decoded image bytes cached once for smooth composer thumbnail rendering.
  Uint8List? get previewBytes {
    if (!isImage) return null;
    if (!_decodedPreview) {
      _decodedPreview = true;
      final b64 = bytesBase64;
      if (b64 != null && b64.isNotEmpty) {
        try {
          _cachedPreviewBytes = base64Decode(b64);
        } catch (_) {
          _cachedPreviewBytes = null;
        }
      }
    }
    return _cachedPreviewBytes;
  }

  /// Whether this attachment can be delivered cleanly to the target session.
  ///
  /// - Local sessions (`android-local`) receive images (`bytesBase64` + staged
  ///   `path`) and any local file via `path`.
  /// - Remote Desktop / C2S sessions receive images (`bytesBase64`, cached by
  ///   Desktop `RelayHostHandler`) and UTF-8 text/code files (`<= 256 KB`,
  ///   forwarded as `kind: 'quote'`). Remote binary non-image files cannot be
  ///   resolved via Android's sandbox path.
  bool supportsTarget({required bool isLocal}) {
    if (isLocal) {
      if (isImage) {
        return (bytesBase64 != null && bytesBase64!.isNotEmpty) ||
            localPath.isNotEmpty;
      }
      return localPath.isNotEmpty;
    }
    if (isImage) {
      return bytesBase64 != null && bytesBase64!.isNotEmpty;
    }
    return hasTextContent;
  }

  /// Estimated encoded payload contribution in bytes for remote Hub transfer.
  int get estimatedRemoteWireBytes {
    if (isImage) return bytesBase64?.length ?? 0;
    if (hasTextContent) return utf8.encode(textContent!).length;
    return 0;
  }

  /// Serializes this attachment into the Hub / `acpd-core`
  /// `PromptAttachmentInput` JSON wire shape for either a local or remote turn.
  ///
  /// Returns `null` if the attachment is unsupported for the target node.
  Map<String, Object?>? toWireJson({required bool isLocal}) {
    if (!supportsTarget(isLocal: isLocal)) return null;
    final label = sizeLabel;
    if (isImage) {
      return <String, Object?>{
        'kind': 'image',
        'displayName': displayName,
        'mimeType': mimeType,
        'byteSize': byteSize,
        if (label.isNotEmpty) 'sizeLabel': label,
        if (bytesBase64 != null && bytesBase64!.isNotEmpty)
          'bytesBase64': bytesBase64,
        // Omit Android sandbox path on remote sends so Desktop RelayHostHandler
        // materializes the image into its own clipboard_cache cleanly.
        if (isLocal && localPath.isNotEmpty) 'path': localPath,
      };
    }

    if (isLocal) {
      return <String, Object?>{
        'kind': 'file',
        'displayName': displayName,
        'path': localPath,
        'mimeType': mimeType,
        'byteSize': byteSize,
        if (label.isNotEmpty) 'sizeLabel': label,
      };
    }

    // Remote UTF-8 text/code file: deliver full content as a structured quote
    // block so remote agents receive the file contents without local path IO.
    return <String, Object?>{
      'kind': 'quote',
      'displayName': displayName,
      'quotedText': textContent,
      'comment': label.isNotEmpty
          ? 'Attached file: $displayName ($label)'
          : 'Attached file: $displayName',
      'mimeType': mimeType,
      'byteSize': byteSize,
      if (label.isNotEmpty) 'sizeLabel': label,
    };
  }
}

/// Outcome returned by [PdaAttachmentPicker] actions.
@immutable
final class PdaAttachmentPickResult {
  const PdaAttachmentPickResult({
    this.items = const <PdaPendingAttachment>[],
    this.skipped = const <String>[],
    this.cancelled = false,
  });

  final List<PdaPendingAttachment> items;
  final List<String> skipped;
  final bool cancelled;
}

/// Result of preparing composer attachments for dispatch to a local or remote
/// session.
@immutable
final class PdaPreparedAttachments {
  const PdaPreparedAttachments({
    required this.wireAttachments,
    this.skippedReasons = const <String>[],
  });

  final List<Map<String, Object?>> wireAttachments;
  final List<String> skippedReasons;
}

/// Converts [pending] attachments into `prompt.send` wire payloads, checking
/// target compatibility and the combined remote frame size ceiling.
PdaPreparedAttachments prepareAttachmentsForWire(
  List<PdaPendingAttachment> pending, {
  required bool isLocal,
  int maxRemoteBytes = kMaxTotalRemoteAttachmentBytes,
}) {
  final wire = <Map<String, Object?>>[];
  final skipped = <String>[];
  var remoteBytes = 0;

  for (final item in pending) {
    final json = item.toWireJson(isLocal: isLocal);
    if (json == null) {
      skipped.add(
        '${item.displayName}: binary files can only be attached to This Phone (Local) sessions (images & UTF-8 text files work remotely).',
      );
      continue;
    }
    if (!isLocal) {
      final itemBytes = item.estimatedRemoteWireBytes;
      if (remoteBytes + itemBytes > maxRemoteBytes) {
        skipped.add(
          '${item.displayName}: skipped to stay within the remote upload size limit.',
        );
        continue;
      }
      remoteBytes += itemBytes;
    }
    wire.add(json);
  }

  return PdaPreparedAttachments(
    wireAttachments: List<Map<String, Object?>>.unmodifiable(wire),
    skippedReasons: List<String>.unmodifiable(skipped),
  );
}

/// Abstract picker interface so tests can inject deterministic fake picks
/// without launching Android system intents.
abstract interface class PdaAttachmentPicker {
  Future<PdaAttachmentPickResult> pickImages({String? stagingDir});
  Future<PdaAttachmentPickResult> capturePhoto({String? stagingDir});
  Future<PdaAttachmentPickResult> pickFiles({String? stagingDir});
}

/// Android native picker backed by `MainActivity` + `AttachmentPickerHelper`
/// over `dev.polyglot.polyglot_mobile/attachments`.
final class AndroidPdaAttachmentPicker implements PdaAttachmentPicker {
  AndroidPdaAttachmentPicker({
    MethodChannel? channel,
  }) : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/attachments',
  );

  final MethodChannel _channel;
  int _seq = 0;

  @override
  Future<PdaAttachmentPickResult> pickImages({String? stagingDir}) =>
      _invoke('pickImages', stagingDir: stagingDir);

  @override
  Future<PdaAttachmentPickResult> capturePhoto({String? stagingDir}) =>
      _invoke('capturePhoto', stagingDir: stagingDir);

  @override
  Future<PdaAttachmentPickResult> pickFiles({String? stagingDir}) =>
      _invoke('pickFiles', stagingDir: stagingDir);

  Future<PdaAttachmentPickResult> _invoke(
    String method, {
    String? stagingDir,
  }) async {
    if (kIsWeb) {
      return const PdaAttachmentPickResult(
        skipped: <String>['Native file picker is Android-only.'],
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        method,
        <String, Object?>{
          if (stagingDir != null && stagingDir.trim().isNotEmpty)
            'stagingDir': stagingDir.trim(),
        },
      );
      if (raw == null) {
        return const PdaAttachmentPickResult(cancelled: true);
      }
      final cancelled = raw['cancelled'] == true;
      final rawItems = raw['items'];
      final items = <PdaPendingAttachment>[];
      if (rawItems is List) {
        for (final entry in rawItems) {
          if (entry is! Map) continue;
          _seq++;
          items.add(
            PdaPendingAttachment.fromPlatformMap(
              entry,
              id: 'att_${DateTime.now().microsecondsSinceEpoch}_$_seq',
            ),
          );
        }
      }
      final rawSkipped = raw['skipped'];
      final skipped = rawSkipped is List
          ? rawSkipped.whereType<String>().toList(growable: false)
          : const <String>[];
      return PdaAttachmentPickResult(
        items: List<PdaPendingAttachment>.unmodifiable(items),
        skipped: skipped,
        cancelled: cancelled,
      );
    } on PlatformException catch (err) {
      return PdaAttachmentPickResult(
        skipped: <String>[err.message ?? err.code],
      );
    }
  }
}
