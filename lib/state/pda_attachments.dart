import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:meta/meta.dart';

/// Maximum number of attachments queued in a single composer message.
const int kMaxPendingAttachments = 8;

/// Upload lifecycle state for a composer attachment (client-only; never
/// serialized to `prompt.send`).
enum PdaAttachmentUploadStatus {
  /// Ready to send (either staged locally for an on-device session or
  /// committed on the remote node via `node.file.transfer.commit`).
  ready,

  /// Currently uploading binary chunks to a remote node via
  /// `PUT /v1/nodes/{nodeId}/transfers/{transferId}/chunks`.
  uploading,

  /// Remote chunked transfer failed; user can tap to retry or remove.
  failed,
}

/// Formats a byte count into a compact human-readable label (e.g. `184 KB`).
String formatAttachmentSize(int? bytes) {
  if (bytes == null || bytes < 0) return '';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024.0;
  if (kb < 1024.0) return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
  final mb = kb / 1024.0;
  return '${mb.toStringAsFixed(1)} MB';
}

bool _hasAudioExtension(String? pathOrName) {
  final raw = pathOrName?.trim().toLowerCase() ?? '';
  if (raw.isEmpty) return false;
  return raw.endsWith('.m4a') ||
      raw.endsWith('.wav') ||
      raw.endsWith('.mp3') ||
      raw.endsWith('.aac') ||
      raw.endsWith('.ogg') ||
      raw.endsWith('.opus') ||
      raw.endsWith('.flac');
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
    this.durationMs,
    this.voiceId,
  });

  factory PdaEntryAttachmentSummary.fromJson(Map<String, Object?> json) {
    final byteSizeRaw = json['byteSize'];
    final byteSize = byteSizeRaw is num ? byteSizeRaw.toInt() : null;
    final durationRaw = json['durationMs'];
    final durationMs = durationRaw is num ? durationRaw.toInt() : null;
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
      durationMs: durationMs,
      voiceId: (json['voiceId'] as String?)?.trim(),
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
  final int? durationMs;
  final String? voiceId;

  bool get isImage =>
      kind == 'image' || (mimeType?.toLowerCase().startsWith('image/') ?? false);

  bool get isAudio =>
      kind == 'audio' ||
      (mimeType?.toLowerCase().startsWith('audio/') ?? false) ||
      _hasAudioExtension(path) ||
      _hasAudioExtension(relativePath) ||
      _hasAudioExtension(displayName);
}

/// Staged attachment waiting inside the mobile composer before dispatch.
///
/// Mirrors Desktop `ComposerAttachment` and `polyglot-web`: files always stay
/// on disk locally (no inline Base64), and remote sessions stream binary chunks
/// via `HubClientTransport.uploadFileToRemoteNode` to obtain [remotePath].
@immutable
final class PdaPendingAttachment {
  const PdaPendingAttachment({
    required this.id,
    required this.kind,
    required this.displayName,
    required this.mimeType,
    required this.byteSize,
    required this.localPath,
    this.remotePath,
    this.transferId,
    this.uploadStatus = PdaAttachmentUploadStatus.ready,
    this.uploadProgress = 100,
    this.uploadError,
    this.durationMs,
    this.voiceId,
  });

  factory PdaPendingAttachment.fromPlatformMap(
    Map<Object?, Object?> raw, {
    required String id,
  }) {
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final rawKind = (map['kind'] as String?)?.trim().toLowerCase() ?? 'file';
    final kind = switch (rawKind) {
      'image' => 'image',
      'audio' => 'audio',
      _ => 'file',
    };
    final displayName =
        ((map['displayName'] as String?)?.trim().isNotEmpty ?? false)
        ? (map['displayName']! as String).trim()
        : 'attachment';
    final mimeType =
        ((map['mimeType'] as String?)?.trim().isNotEmpty ?? false)
        ? (map['mimeType']! as String).trim()
        : (kind == 'image'
              ? 'image/jpeg'
              : kind == 'audio'
              ? 'audio/mp4'
              : 'application/octet-stream');
    final byteSizeRaw = map['byteSize'];
    final byteSize = byteSizeRaw is num ? byteSizeRaw.toInt() : 0;
    final durationRaw = map['durationMs'];
    final durationMs = durationRaw is num ? durationRaw.toInt() : null;
    final localPath = (map['localPath'] as String?)?.trim() ?? '';
    return PdaPendingAttachment(
      id: id,
      kind: kind,
      displayName: displayName,
      mimeType: mimeType,
      byteSize: byteSize,
      localPath: localPath,
      durationMs: durationMs,
      voiceId: (map['voiceId'] as String?)?.trim(),
    );
  }

  final String id;
  final String kind;
  final String displayName;
  final String mimeType;
  final int byteSize;
  final String localPath;
  final String? remotePath;
  final String? transferId;
  final PdaAttachmentUploadStatus uploadStatus;
  final int uploadProgress;
  final String? uploadError;
  final int? durationMs;
  final String? voiceId;

  bool get isImage => kind == 'image';
  bool get isAudio =>
      kind == 'audio' || mimeType.toLowerCase().startsWith('audio/');
  bool get isUploading => uploadStatus == PdaAttachmentUploadStatus.uploading;
  bool get isFailed => uploadStatus == PdaAttachmentUploadStatus.failed;
  bool get isReady => uploadStatus == PdaAttachmentUploadStatus.ready;
  String get sizeLabel => formatAttachmentSize(byteSize);

  PdaPendingAttachment copyWith({
    String? kind,
    String? displayName,
    String? mimeType,
    int? byteSize,
    String? remotePath,
    String? transferId,
    PdaAttachmentUploadStatus? uploadStatus,
    int? uploadProgress,
    String? uploadError,
    bool clearUploadError = false,
    int? durationMs,
    String? voiceId,
  }) => PdaPendingAttachment(
    id: id,
    kind: kind ?? this.kind,
    displayName: displayName ?? this.displayName,
    mimeType: mimeType ?? this.mimeType,
    byteSize: byteSize ?? this.byteSize,
    localPath: localPath,
    remotePath: remotePath ?? this.remotePath,
    transferId: transferId ?? this.transferId,
    uploadStatus: uploadStatus ?? this.uploadStatus,
    uploadProgress: uploadProgress ?? this.uploadProgress,
    uploadError: clearUploadError ? null : (uploadError ?? this.uploadError),
    durationMs: durationMs ?? this.durationMs,
    voiceId: voiceId ?? this.voiceId,
  );

  /// Target filesystem path on the executing node (on-device path for local
  /// sessions; committed staging `resolvedPath` for remote nodes).
  String? targetPath({required bool isLocal}) {
    final raw = isLocal ? localPath : remotePath;
    if (raw == null || raw.trim().isEmpty) return null;
    return raw.trim();
  }

  /// Serializes this attachment into the canonical Hub / `acpd-core`
  /// `PromptAttachmentInput` wire shape (pure path metadata, zero Base64).
  ///
  /// `acpd-core`'s Rust `ComposerAttachmentKind` enum only accepts
  /// `file | folder | image | session | quote`, so local `'audio'` attachments
  /// map to `'file'` on the wire while keeping their `audio/*` [mimeType] and
  /// `.m4a`/`.wav` path/displayName for native audio bubble detection.
  ///
  /// Returns `null` if the attachment is not yet ready or has no target path.
  Map<String, Object?>? toWireJson({required bool isLocal}) {
    if (!isReady) return null;
    final path = targetPath(isLocal: isLocal);
    if (path == null) return null;
    final label = sizeLabel;
    return <String, Object?>{
      'id': id,
      'kind': isImage ? 'image' : 'file',
      'displayName': displayName,
      'path': path,
      'mimeType': mimeType,
      'byteSize': byteSize,
      if (label.isNotEmpty) 'sizeLabel': label,
      if (durationMs != null && durationMs! > 0) 'durationMs': durationMs,
      if (voiceId != null && voiceId!.isNotEmpty) 'voiceId': voiceId,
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
    this.uploadingCount = 0,
    this.failedCount = 0,
  });

  final List<Map<String, Object?>> wireAttachments;
  final int uploadingCount;
  final int failedCount;

  bool get isBlocked => uploadingCount > 0 || failedCount > 0;
}

/// Converts [pending] attachments into canonical path-only `prompt.send` wire
/// payloads and surfaces whether any remote chunked uploads are still in flight
/// or failed.
PdaPreparedAttachments prepareAttachmentsForWire(
  List<PdaPendingAttachment> pending, {
  required bool isLocal,
}) {
  final wire = <Map<String, Object?>>[];
  var uploading = 0;
  var failed = 0;

  for (final item in pending) {
    if (item.isUploading) {
      uploading++;
      continue;
    }
    if (item.isFailed) {
      failed++;
      continue;
    }
    final json = item.toWireJson(isLocal: isLocal);
    if (json != null) {
      wire.add(json);
    } else {
      failed++;
    }
  }

  return PdaPreparedAttachments(
    wireAttachments: List<Map<String, Object?>>.unmodifiable(wire),
    uploadingCount: uploading,
    failedCount: failed,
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
