part of 'phone_use_service.dart';

/// Post-action observation bundling and parameter/target helpers for
/// [PhoneUseService].
extension _PhoneUseServiceObservations on PhoneUseService {
  Future<Map<String, Object?>> _attachPostActionObservations({
    required Map<String, Object?> payload,
    required String tool,
    required bool returnUiTree,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    String? waitForPackage,
    String? waitForChangeFrom,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
    int maxDepth = 18,
    int defaultSettleMs = PhoneUseService.defaultActionSettleMs,
    bool skipIfPayloadFailed = true,
  }) async {
    if (skipIfPayloadFailed && payload['ok'] != true) {
      return payload;
    }

    final wantsObservation = returnUiTree || returnScreenshot;
    final normalizedWaitPkg = waitForPackage?.trim();
    final hasWaitPkg = normalizedWaitPkg != null && normalizedWaitPkg.isNotEmpty;
    final hasChangeFrom =
        waitForChangeFrom != null && waitForChangeFrom.trim().isNotEmpty;
    final effectiveSettleMs =
        (settleMs ?? (wantsObservation ? defaultSettleMs : 0)).clamp(
          0,
          PhoneUseService.maxWaitDurationMs,
        );
    final shouldWait =
        wantsObservation || hasWaitPkg || hasChangeFrom || effectiveSettleMs > 0;

    final result = Map<String, Object?>.of(payload);

    void markBlocked(String reason) {
      if (returnUiTree) {
        result['uiTreeBlocked'] = true;
        result['uiTreeError'] = reason;
      }
      if (returnScreenshot) {
        result['screenshotBlocked'] = true;
        result['screenshotError'] = reason;
      }
    }

    if (shouldWait) {
      if (isEmergencyStopped) {
        markBlocked('Phone Use is halted by Emergency Kill-Switch.');
        return result;
      }
      final waitRes = await _backend.waitForWindow(
        targetPackage: hasWaitPkg ? normalizedWaitPkg : null,
        waitForChangeFrom: hasChangeFrom ? waitForChangeFrom : null,
        timeoutMs: waitTimeoutMs.clamp(100, 15000),
        settleMs: effectiveSettleMs,
      );
      if (hasWaitPkg) {
        result['windowMatched'] = waitRes['matched'] == true;
        if (waitRes['elapsedMs'] != null) {
          result['waitElapsedMs'] = waitRes['elapsedMs'];
        }
      }
    }

    if (!wantsObservation) {
      return result;
    }

    final status = await refreshStatus();
    if (isEmergencyStopped || status.emergencyStopped) {
      markBlocked('Phone Use is halted by Emergency Kill-Switch.');
      return result;
    }
    if (!status.isReady) {
      markBlocked(
        'Android AccessibilityService is not active; unable to capture screen state.',
      );
      return result;
    }
    final lockBlock = _lockBlockError(status);
    if (lockBlock != null) {
      markBlocked(lockBlock.message);
      return result;
    }

    final preBlock = PhoneUseService.sensitiveBlockReason(
      packageName: status.foregroundPackage,
      className: status.foregroundClass,
    );
    if (preBlock != null) {
      _recordAudit(
        tool: '$tool:observe',
        summary: preBlock,
        allowed: false,
        foregroundPackage: status.foregroundPackage,
      );
      markBlocked(preBlock);
      return result;
    }

    if (returnUiTree) {
      final tree = await _backend.inspectUiTree(
        maxNodes: maxNodes,
        maxDepth: maxDepth,
      );
      final fgPkg = (tree['foregroundPackage'] as String?)?.trim() ?? '';
      final fgCls = (tree['foregroundClass'] as String?)?.trim() ?? '';
      final postBlock = PhoneUseService.sensitiveBlockReason(
        packageName: fgPkg,
        className: fgCls,
      );
      if (postBlock != null) {
        _recordAudit(
          tool: '$tool:ui_tree',
          summary: postBlock,
          allowed: false,
          foregroundPackage: fgPkg,
        );
        result['uiTreeBlocked'] = true;
        result['uiTreeError'] = postBlock;
        if (returnScreenshot) {
          result['screenshotBlocked'] = true;
          result['screenshotError'] = postBlock;
        }
        return result;
      }

      final treeOk = tree['ok'] == true;
      final treeNodes = _readInt(tree, 'nodeCount') ?? 0;
      final treeDiag = _readString(tree, 'diagnosticsHint') ??
          _readString(tree, 'windowsSummary');
      if (!treeOk || treeNodes == 0) {
        PdaDiagnosticsLog.instance.warn(
          'pu',
          '[$tool:ui_tree] ($fgPkg) nodeCount=$treeNodes rootChildren=${tree['rootChildCount']} '
          'windows=${tree['windowCount']} elapsed=${tree['elapsedMs']}ms',
          detail: treeDiag ?? tree['error']?.toString(),
        );
      } else {
        PdaDiagnosticsLog.instance.debug(
          'pu',
          '[$tool:ui_tree] ($fgPkg) nodeCount=$treeNodes src=${tree['selectedWindowSource']} '
          'elapsed=${tree['elapsedMs']}ms',
        );
      }

      result['uiTree'] = tree;
      result['xpiaWarning'] = PhoneUseService.xpiaWarningBanner;
    }

    if (returnScreenshot) {
      final shot = await _backend.takeScreenshot(
        maxWidth: screenshotMaxWidth,
        quality: screenshotQuality,
      );
      final fgPkg = (shot['foregroundPackage'] as String?)?.trim() ?? '';
      final fgCls = (shot['foregroundClass'] as String?)?.trim() ?? '';
      final postBlock = PhoneUseService.sensitiveBlockReason(
        packageName: fgPkg,
        className: fgCls,
      );
      if (postBlock != null) {
        _recordAudit(
          tool: '$tool:screenshot',
          summary: postBlock,
          allowed: false,
          foregroundPackage: fgPkg,
        );
        result['screenshotBlocked'] = true;
        result['screenshotError'] = postBlock;
        return result;
      }

      final shotOk = shot['ok'] == true;
      if (!shotOk) {
        final err = shot['error']?.toString() ?? 'screenshot failed';
        PdaDiagnosticsLog.instance.warn(
          'pu',
          '[$tool:screenshot] ($fgPkg) FAILED: $err',
        );
        result['screenshotError'] = err;
        return result;
      }

      final base64 = shot['base64'] as String? ?? '';
      final mimeType = shot['mimeType'] as String? ?? 'image/jpeg';
      final savedPath = base64.isNotEmpty
          ? await _persistScreenshotToCache(base64)
          : null;

      final shotMeta = Map<String, Object?>.from(shot)..remove('base64');
      if (savedPath != null) {
        shotMeta['screenshotPath'] = savedPath;
        result['screenshotPath'] = savedPath;
      }
      result['screenshot'] = shotMeta;
      result['xpiaWarning'] = PhoneUseService.xpiaWarningBanner;

      // For action tools with returnScreenshot:true, prefer screenshotPath over
      // inline base64 by default (avoids MCP image offloading round trips in
      // local agy), while still emitting inline base64 when explicitly
      // requested (`inlineImage: true`, e.g. remote Relay calls) or when no
      // disk cache directory is configured.
      final emitInline =
          inlineImage == true || (inlineImage == null && savedPath == null);
      if (emitInline && base64.isNotEmpty) {
        result[PhoneUseService.imageBase64Key] = base64;
        result[PhoneUseService.imageMimeTypeKey] = mimeType;
      }

      PdaDiagnosticsLog.instance.debug(
        'pu',
        '[$tool:screenshot] ($fgPkg) ${shot['width']}x${shot['height']} '
        '(${shot['bytes']} B, ${shot['elapsedMs']}ms, inline=$emitInline)',
        detail: savedPath,
      );
    }

    return result;
  }

  static String _describeTarget({
    String? elementId,
    String? viewId,
    String? text,
    String? desc,
    String? contains,
    int? x,
    int? y,
    double? normX,
    double? normY,
  }) {
    String clip(String value) =>
        value.length <= 32 ? value : '${value.substring(0, 32)}...';

    if (elementId != null && elementId.trim().isNotEmpty) {
      return elementId.trim();
    }
    final parts = <String>[];
    if (viewId != null && viewId.trim().isNotEmpty) {
      parts.add('viewId=${clip(viewId.trim())}');
    }
    if (text != null && text.trim().isNotEmpty) {
      parts.add('text="${clip(text.trim())}"');
    }
    if (desc != null && desc.trim().isNotEmpty) {
      parts.add('desc="${clip(desc.trim())}"');
    }
    if (contains != null && contains.trim().isNotEmpty) {
      parts.add('contains="${clip(contains.trim())}"');
    }
    if (parts.isNotEmpty) return parts.join(',');
    if (normX != null && normY != null) {
      return 'norm(${normX.toStringAsFixed(3)}, ${normY.toStringAsFixed(3)})';
    }
    if (x != null && y != null) return '($x, $y)';
    return '';
  }

  static double? _readDouble(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is double) return v;
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  static String? _readString(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is String) {
      final t = v.trim();
      return t.isEmpty ? null : t;
    }
    return null;
  }

  static int? _readInt(Map<String, Object?> map, String key) {
    final v = map[key];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  static ({String code, String message})? _lockBlockError(
    PhoneUseStatus status,
  ) {
    if (!status.screenOn && status.deviceLocked) {
      return (
        code: 'device_locked',
        message:
            'Device screen is off and locked. Ask the user to wake and unlock the phone before running Phone Use actions.',
      );
    }
    if (status.deviceLocked) {
      return (
        code: 'device_locked',
        message:
            'Device is locked (keyguard active). Ask the user to unlock the phone before running Phone Use actions.',
      );
    }
    if (!status.screenOn) {
      return (
        code: 'screen_off',
        message:
            'Device screen is off. Ask the user to wake the phone before running Phone Use actions.',
      );
    }
    return null;
  }

}
