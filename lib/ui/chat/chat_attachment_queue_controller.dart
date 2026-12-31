import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier, VoidCallback;
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_controller.dart';
import '../widgets/composer_attachments.dart';

/// Manages staged composer attachments and remote relay upload lifecycle
/// (pick, progress, retry, remove, and dispose-time abort).
final class ChatAttachmentQueueController extends ChangeNotifier {
  ChatAttachmentQueueController({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
  });

  PdaController _controller;
  String _nodeId;
  String _sessionId;

  final List<PdaPendingAttachment> _pendingAttachments =
      <PdaPendingAttachment>[];
  final Map<String, HubRelayCancellationToken> _uploadCancelTokens =
      <String, HubRelayCancellationToken>{};
  bool _pickingAttachment = false;
  bool _disposed = false;

  List<PdaPendingAttachment> get pendingAttachments => _pendingAttachments;
  bool get hasPendingAttachments => _pendingAttachments.isNotEmpty;
  bool get pickingAttachment => _pickingAttachment;

  PdaPreparedAttachments prepareForWire({required bool isLocal}) =>
      prepareAttachmentsForWire(_pendingAttachments, isLocal: isLocal);

  Future<void> pickFromSource(
    PdaAttachmentSource source, {
    required bool isLocal,
    required bool isSending,
    required VoidCallback onSwallowPulse,
    required void Function(String message) onShowMessage,
  }) async {
    if (_pickingAttachment || isSending) return;
    if (_pendingAttachments.length >= kMaxPendingAttachments) {
      onShowMessage('Up to $kMaxPendingAttachments attachments per message.');
      return;
    }

    _pickingAttachment = true;
    notifyListeners();
    try {
      final stagingDir = _controller.attachmentStagingDirFor(
        _nodeId,
        _sessionId,
      );
      final picker = _controller.attachmentPicker;
      final result = switch (source) {
        PdaAttachmentSource.photos => await picker.pickImages(
          stagingDir: stagingDir,
        ),
        PdaAttachmentSource.camera => await picker.capturePhoto(
          stagingDir: stagingDir,
        ),
        PdaAttachmentSource.files => await picker.pickFiles(
          stagingDir: stagingDir,
        ),
      };
      if (_disposed) return;

      final warnings = <String>[...result.skipped];
      final accepted = <PdaPendingAttachment>[];
      final remainingSlots =
          kMaxPendingAttachments - _pendingAttachments.length;

      for (final item in result.items) {
        if (accepted.length >= remainingSlots) {
          warnings.add(
            'Kept first $kMaxPendingAttachments attachments for this message.',
          );
          break;
        }
        if (isLocal) {
          accepted.add(item);
        } else {
          accepted.add(
            item.copyWith(
              transferId: generateHubTransferId(),
              uploadStatus: PdaAttachmentUploadStatus.uploading,
              uploadProgress: 0,
              clearUploadError: true,
            ),
          );
        }
      }

      if (accepted.isNotEmpty) {
        _pendingAttachments.addAll(accepted);
        onSwallowPulse();
        notifyListeners();
        if (!isLocal) {
          for (final item in accepted) {
            unawaited(
              _uploadPendingAttachment(item, onShowMessage: onShowMessage),
            );
          }
        }
      }
      if (warnings.isNotEmpty) {
        onShowMessage(warnings.join('\n'));
      }
    } catch (err) {
      if (!_disposed) {
        onShowMessage('Attachment failed: $err');
      }
    } finally {
      if (!_disposed) {
        _pickingAttachment = false;
        notifyListeners();
      }
    }
  }

  void _updatePendingAttachment(
    String id,
    PdaPendingAttachment Function(PdaPendingAttachment current) transform,
  ) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0 || _disposed) return;
    _pendingAttachments[idx] = transform(_pendingAttachments[idx]);
    notifyListeners();
  }

  Future<void> _uploadPendingAttachment(
    PdaPendingAttachment item, {
    required void Function(String message) onShowMessage,
  }) async {
    final transferId = item.transferId ?? generateHubTransferId();
    final cancelToken = HubRelayCancellationToken();
    _uploadCancelTokens[item.id]?.cancel();
    _uploadCancelTokens[item.id] = cancelToken;

    try {
      final uploaded = await _controller.uploadAttachmentToRemoteNode(
        nodeId: _nodeId,
        sessionId: _sessionId,
        localPath: item.localPath,
        filename: item.displayName,
        mimeType: item.mimeType,
        transferId: transferId,
        cancelToken: cancelToken,
        onProgress: (percent) {
          if (cancelToken.isCancelled || _disposed) return;
          _updatePendingAttachment(
            item.id,
            (cur) => cur.copyWith(uploadProgress: percent.clamp(0, 100)),
          );
        },
      );
      if (cancelToken.isCancelled || _disposed) return;

      _updatePendingAttachment(
        item.id,
        (cur) => cur.copyWith(
          kind: uploaded.isImage ? 'image' : cur.kind,
          displayName: uploaded.displayName.isNotEmpty
              ? uploaded.displayName
              : cur.displayName,
          mimeType: (uploaded.mimeType != null && uploaded.mimeType!.isNotEmpty)
              ? uploaded.mimeType
              : cur.mimeType,
          byteSize: uploaded.byteSize > 0 ? uploaded.byteSize : cur.byteSize,
          remotePath: uploaded.resolvedPath,
          uploadStatus: PdaAttachmentUploadStatus.ready,
          uploadProgress: 100,
          clearUploadError: true,
        ),
      );
    } on HubRelayCancelledException {
      // User removed the attachment or left the screen.
    } catch (err) {
      if (cancelToken.isCancelled || _disposed) return;
      _updatePendingAttachment(
        item.id,
        (cur) => cur.copyWith(
          uploadStatus: PdaAttachmentUploadStatus.failed,
          uploadError: err.toString(),
        ),
      );
      onShowMessage('Upload failed (${item.displayName}): $err');
    } finally {
      if (identical(_uploadCancelTokens[item.id], cancelToken)) {
        _uploadCancelTokens.remove(item.id);
      }
    }
  }

  void retryAttachment(
    String id, {
    required void Function(String message) onShowMessage,
  }) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0) return;
    final next = _pendingAttachments[idx].copyWith(
      transferId: generateHubTransferId(),
      uploadStatus: PdaAttachmentUploadStatus.uploading,
      uploadProgress: 0,
      clearUploadError: true,
    );
    _pendingAttachments[idx] = next;
    notifyListeners();
    unawaited(_uploadPendingAttachment(next, onShowMessage: onShowMessage));
  }

  void removeAttachment(String id) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0) return;
    final removed = _pendingAttachments.removeAt(idx);
    _uploadCancelTokens.remove(id)?.cancel();
    notifyListeners();
    final transferId = removed.transferId;
    if (removed.isUploading && transferId != null && transferId.isNotEmpty) {
      unawaited(
        _controller.abortRemoteAttachmentUpload(
          nodeId: _nodeId,
          transferId: transferId,
          reason: 'user_removed_attachment',
        ),
      );
    }
  }

  void clearPendingAttachments() {
    if (_pendingAttachments.isEmpty) return;
    _pendingAttachments.clear();
    notifyListeners();
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
  }) {
    if (controller != null) {
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
  }

  @override
  void dispose() {
    for (final token in _uploadCancelTokens.values) {
      token.cancel();
    }
    _uploadCancelTokens.clear();
    for (final item in _pendingAttachments) {
      final transferId = item.transferId;
      if (item.isUploading && transferId != null && transferId.isNotEmpty) {
        unawaited(
          _controller.abortRemoteAttachmentUpload(
            nodeId: _nodeId,
            transferId: transferId,
            reason: 'chat_screen_disposed',
          ),
        );
      }
    }
    _disposed = true;
    super.dispose();
  }
}
