part of 'phone_use_service.dart';

/// Interactive click, swipe, typing, key, app-launch, and batch MCP
/// actions for [PhoneUseService].
extension PhoneUseServiceActions on PhoneUseService {
  Future<Map<String, Object?>> mcpClick({
    String? elementId,
    String? viewId,
    String? text,
    String? desc,
    String? contains,
    int index = 0,
    int? x,
    int? y,
    double? normX,
    double? normY,
    bool longPress = false,
    bool returnUiTree = false,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    String? waitForPackage,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    final targetSummary = _PhoneUseServiceObservations._describeTarget(
      elementId: elementId,
      viewId: viewId,
      text: text,
      desc: desc,
      contains: contains,
      x: x,
      y: y,
      normX: normX,
      normY: normY,
    );
    final summary = 'click $targetSummary${longPress ? " (long)" : ""}';
    final gate = await _preflightGuard(
      tool: 'pu_click',
      summary: summary,
      requireAccessibility: true,
      overlayLabel: 'PU Tap',
    );
    if (gate != null) return gate;

    final raw = await _backend.click(
      elementId: elementId,
      viewId: viewId,
      text: text,
      desc: desc,
      contains: contains,
      index: index,
      x: x,
      y: y,
      normX: normX,
      normY: normY,
      longPress: longPress,
    );
    final clickOk = raw['ok'] == true;
    final method = _PhoneUseServiceObservations._readString(raw, 'method');
    final rx = _PhoneUseServiceObservations._readInt(raw, 'x');
    final ry = _PhoneUseServiceObservations._readInt(raw, 'y');
    final elapsedMs = _PhoneUseServiceObservations._readInt(raw, 'elapsedMs');
    _recordAudit(
      tool: 'pu_click',
      summary: clickOk
          ? '$summary -> ${method ?? "ok"}'
            '${rx != null && ry != null ? " @($rx,$ry)" : ""}'
            '${elapsedMs != null ? " ${elapsedMs}ms" : ""}'
          : '$summary FAILED: ${raw['error'] ?? "unknown"}',
      allowed: clickOk,
      foregroundPackage: _lastStatus.foregroundPackage,
    );
    return _attachPostActionObservations(
      payload: raw,
      tool: 'pu_click',
      returnUiTree: returnUiTree,
      returnScreenshot: returnScreenshot,
      screenshotMaxWidth: screenshotMaxWidth,
      screenshotQuality: screenshotQuality,
      inlineImage: inlineImage,
      settleMs: settleMs,
      waitForPackage: waitForPackage,
      waitTimeoutMs: waitTimeoutMs,
      maxNodes: maxNodes,
    );
  }

  Future<Map<String, Object?>> mcpSwipe({
    int? fromX,
    int? fromY,
    int? toX,
    int? toY,
    String? direction,
    int durationMs = 320,
    bool returnUiTree = false,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    String? waitForPackage,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    final desc = direction != null && direction.trim().isNotEmpty
        ? 'swipe $direction'
        : 'swipe ($fromX,$fromY)->($toX,$toY)';
    final gate = await _preflightGuard(
      tool: 'pu_swipe',
      summary: desc,
      requireAccessibility: true,
      overlayLabel: 'PU Swipe',
    );
    if (gate != null) return gate;

    final raw = await _backend.swipe(
      fromX: fromX,
      fromY: fromY,
      toX: toX,
      toY: toY,
      direction: direction,
      durationMs: durationMs,
    );
    final swipeOk = raw['ok'] == true;
    final elapsedMs = _PhoneUseServiceObservations._readInt(raw, 'elapsedMs');
    _recordAudit(
      tool: 'pu_swipe',
      summary: swipeOk
          ? '$desc (${raw['fromX']},${raw['fromY']})->(${raw['toX']},${raw['toY']})'
            '${elapsedMs != null ? " ${elapsedMs}ms" : ""}'
          : '$desc FAILED: ${raw['error'] ?? "unknown"}',
      allowed: swipeOk,
      foregroundPackage: _lastStatus.foregroundPackage,
    );
    return _attachPostActionObservations(
      payload: raw,
      tool: 'pu_swipe',
      returnUiTree: returnUiTree,
      returnScreenshot: returnScreenshot,
      screenshotMaxWidth: screenshotMaxWidth,
      screenshotQuality: screenshotQuality,
      inlineImage: inlineImage,
      settleMs: settleMs,
      waitForPackage: waitForPackage,
      waitTimeoutMs: waitTimeoutMs,
      maxNodes: maxNodes,
    );
  }

  Future<Map<String, Object?>> mcpTypeText({
    required String text,
    String? elementId,
    String? viewId,
    String? targetText,
    String? desc,
    String? contains,
    int index = 0,
    bool clearFirst = false,
    bool submit = false,
    bool returnUiTree = false,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    String? waitForPackage,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    // Never log raw user text into audit logs.
    final targetSummary = _PhoneUseServiceObservations._describeTarget(
      elementId: elementId,
      viewId: viewId,
      text: targetText,
      desc: desc,
      contains: contains,
    );
    final summary =
        'type ${text.length} chars'
        '${targetSummary.isNotEmpty ? " into $targetSummary" : ""}'
        '${submit ? " +submit" : ""}';
    final gate = await _preflightGuard(
      tool: 'pu_type',
      summary: summary,
      requireAccessibility: true,
      overlayLabel: 'PU Input',
    );
    if (gate != null) return gate;

    final raw = await _backend.typeText(
      text: text,
      elementId: elementId,
      viewId: viewId,
      targetText: targetText,
      desc: desc,
      contains: contains,
      index: index,
      clearFirst: clearFirst,
      submit: submit,
    );
    final typeOk = raw['ok'] == true;
    final method = _PhoneUseServiceObservations._readString(raw, 'method');
    final beforeLen = _PhoneUseServiceObservations._readInt(raw, 'beforeLength');
    final afterLen = _PhoneUseServiceObservations._readInt(raw, 'afterLength');
    final verified = raw['verified'];
    final pasted = raw['pasted'];
    final targetCls = _PhoneUseServiceObservations._readString(raw, 'targetClass');
    final targetVid = _PhoneUseServiceObservations._readString(raw, 'targetViewId');
    final elapsedMs = _PhoneUseServiceObservations._readInt(raw, 'elapsedMs');
    final verifyWarn =
        _PhoneUseServiceObservations._readString(raw, 'verifyWarning') ??
        _PhoneUseServiceObservations._readString(raw, 'warning') ??
        _PhoneUseServiceObservations._readString(raw, 'l1FallbackReason') ??
        _PhoneUseServiceObservations._readString(raw, 'submitWarning');
    final cleanAllowed = typeOk && verified != false && pasted != false;
    _recordAudit(
      tool: 'pu_type',
      summary: typeOk
          ? '$summary'
            '${method != null ? " via=$method" : ""}'
            '${targetCls != null ? " [$targetCls${targetVid != null ? "/$targetVid" : ""}]" : ""}'
            '${beforeLen != null && afterLen != null ? " len=$beforeLen->$afterLen" : ""}'
            '${verified != null ? " verified=$verified" : ""}'
            '${pasted != null ? " pasted=$pasted" : ""}'
            '${elapsedMs != null ? " ${elapsedMs}ms" : ""}'
          : '$summary FAILED: ${raw['error'] ?? "unknown"}',
      allowed: cleanAllowed,
      foregroundPackage: _lastStatus.foregroundPackage,
      detail: verifyWarn,
    );
    return _attachPostActionObservations(
      payload: raw,
      tool: 'pu_type',
      returnUiTree: returnUiTree,
      returnScreenshot: returnScreenshot,
      screenshotMaxWidth: screenshotMaxWidth,
      screenshotQuality: screenshotQuality,
      inlineImage: inlineImage,
      settleMs: settleMs,
      waitForPackage: waitForPackage,
      waitTimeoutMs: waitTimeoutMs,
      maxNodes: maxNodes,
    );
  }

  Future<Map<String, Object?>> mcpKey(
    String action, {
    bool returnUiTree = false,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    String? waitForPackage,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    final normalizedAction = action.trim().toLowerCase();
    final gate = await _preflightGuard(
      tool: 'pu_key',
      summary: 'key $action',
      requireAccessibility: true,
      overlayLabel: 'PU Key',
      // Allow navigating back/home away from a blocked screen!
      allowOnSensitiveScreen:
          normalizedAction == 'back' || normalizedAction == 'home',
    );
    if (gate != null) return gate;

    final previousPackage = _lastStatus.foregroundPackage;
    final raw = await _backend.globalAction(action);
    _recordAudit(
      tool: 'pu_key',
      summary: 'key $action',
      allowed: raw['ok'] == true,
      foregroundPackage: previousPackage,
    );
    return _attachPostActionObservations(
      payload: raw,
      tool: 'pu_key',
      returnUiTree: returnUiTree,
      returnScreenshot: returnScreenshot,
      screenshotMaxWidth: screenshotMaxWidth,
      screenshotQuality: screenshotQuality,
      inlineImage: inlineImage,
      settleMs: settleMs,
      waitForPackage: waitForPackage,
      waitForChangeFrom:
          (waitForPackage == null &&
              (normalizedAction == 'home' || normalizedAction == 'back') &&
              previousPackage.isNotEmpty)
          ? previousPackage
          : null,
      waitTimeoutMs: waitTimeoutMs,
      maxNodes: maxNodes,
    );
  }

  Future<Map<String, Object?>> mcpListApps({
    String? query,
    int limit = 60,
  }) async {
    final gate = await _preflightGuard(
      tool: 'pu_list_apps',
      summary: 'list apps${query != null ? " ($query)" : ""}',
      requireAccessibility: false,
      requireUnlockedScreen: false,
      checkForegroundDenylist: false,
      showOverlayPill: false,
    );
    if (gate != null) return gate;

    final raw = await _backend.listApps(query: query, limit: limit);
    _recordAudit(
      tool: 'pu_list_apps',
      summary: 'list apps',
      allowed: raw['ok'] == true,
    );
    return raw;
  }

  Future<Map<String, Object?>> mcpOpenApp({
    String? packageName,
    String? appName,
    bool returnUiTree = true,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    final pkgCandidate = packageName?.trim() ?? '';
    final targetBlock = PhoneUseService.sensitiveBlockReason(packageName: pkgCandidate);
    if (targetBlock != null) {
      _recordAudit(
        tool: 'pu_open_app',
        summary: targetBlock,
        allowed: false,
        foregroundPackage: pkgCandidate,
      );
      return <String, Object?>{'ok': false, 'error': targetBlock};
    }

    final gate = await _preflightGuard(
      tool: 'pu_open_app',
      summary: 'open app ${pkgCandidate.isNotEmpty ? pkgCandidate : appName}',
      requireAccessibility: false,
      checkForegroundDenylist: false,
      overlayLabel: 'PU Launch',
    );
    if (gate != null) return gate;

    final appBlock = await _resolveSensitiveAppBlock(
      packageName: pkgCandidate,
      appName: appName,
      tool: 'pu_open_app',
    );
    if (appBlock != null) return appBlock;

    final raw = await _backend.openApp(
      packageName: packageName,
      appName: appName,
    );
    final launchedPkg = (raw['packageName'] as String?)?.trim() ?? '';
    _recordAudit(
      tool: 'pu_open_app',
      summary: 'open ${launchedPkg.isNotEmpty ? launchedPkg : (appName ?? packageName)}',
      allowed: raw['ok'] == true,
      foregroundPackage: launchedPkg,
    );
    return _attachPostActionObservations(
      payload: raw,
      tool: 'pu_open_app',
      returnUiTree: returnUiTree,
      returnScreenshot: returnScreenshot,
      screenshotMaxWidth: screenshotMaxWidth,
      screenshotQuality: screenshotQuality,
      inlineImage: inlineImage,
      settleMs: settleMs,
      waitForPackage: launchedPkg.isNotEmpty ? launchedPkg : null,
      waitTimeoutMs: waitTimeoutMs,
      maxNodes: maxNodes,
      defaultSettleMs: PhoneUseService.defaultOpenAppSettleMs,
    );
  }

  /// Executes an ordered sequence of Phone Use actions in a single MCP round
  /// trip with per-step Kill-Switch, sensitive-app denylist, and unexpected
  /// foreground-window-change protection.
  Future<Map<String, Object?>> mcpBatch({
    required List<Map<String, Object?>> steps,
    int stepDelayMs = PhoneUseService.defaultBatchStepDelayMs,
    bool stopOnError = true,
    bool stopOnWindowChange = true,
    bool returnUiTree = true,
    bool returnScreenshot = false,
    int screenshotMaxWidth = 720,
    int screenshotQuality = 75,
    bool? inlineImage,
    int? settleMs,
    int waitTimeoutMs = PhoneUseService.defaultWaitTimeoutMs,
    int maxNodes = 160,
  }) async {
    if (steps.isEmpty) {
      return const <String, Object?>{
        'ok': false,
        'error': 'pu_batch requires at least 1 step.',
      };
    }
    if (steps.length > PhoneUseService.maxBatchSteps) {
      return <String, Object?>{
        'ok': false,
        'error':
            'pu_batch supports at most ${PhoneUseService.maxBatchSteps} steps per call '
            '(got ${steps.length}).',
      };
    }

    final firstOp = _PhoneUseServiceObservations._readString(steps.first, 'op')?.toLowerCase() ?? '';
    final firstAction = _PhoneUseServiceObservations._readString(steps.first, 'action')?.toLowerCase() ?? '';
    final firstAllowsSensitive =
        firstOp == 'open_app' ||
        (firstOp == 'key' && (firstAction == 'back' || firstAction == 'home'));

    final gate = await _preflightGuard(
      tool: 'pu_batch',
      summary: 'batch (${steps.length} steps)',
      requireAccessibility: true,
      allowOnSensitiveScreen: firstAllowsSensitive,
      overlayLabel: 'PU Batch (${steps.length})',
    );
    if (gate != null) return gate;

    final clampedStepDelayMs = stepDelayMs.clamp(0, 2000);
    final clampedWaitTimeoutMs = waitTimeoutMs.clamp(100, 15000);
    var baselinePackage = _lastStatus.foregroundPackage;
    final results = <Map<String, Object?>>[];
    var completedSteps = 0;
    String? stoppedReason;
    int? stoppedAtStep;
    String? haltedError;

    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      final op = _PhoneUseServiceObservations._readString(step, 'op')?.toLowerCase() ?? '';
      final stepAction = _PhoneUseServiceObservations._readString(step, 'action')?.toLowerCase() ?? '';
      final stepAllowsSensitive =
          op == 'open_app' ||
          (op == 'key' && (stepAction == 'back' || stepAction == 'home'));

      if (i > 0) {
        final current = await refreshStatus();
        if (isEmergencyStopped || current.emergencyStopped) {
          stoppedReason = 'emergency_stop';
          stoppedAtStep = i;
          haltedError =
              'Phone Use halted by Emergency Kill-Switch'
              '${_emergencyStopReason != null ? " ($_emergencyStopReason)" : ""}.';
          break;
        }
        if (!current.isReady) {
          stoppedReason = 'accessibility_disconnected';
          stoppedAtStep = i;
          haltedError = 'Android AccessibilityService disconnected mid-batch.';
          break;
        }
        final lockBlock = _PhoneUseServiceObservations._lockBlockError(current);
        if (lockBlock != null) {
          stoppedReason = lockBlock.code;
          stoppedAtStep = i;
          haltedError = lockBlock.message;
          break;
        }
        if (!stepAllowsSensitive) {
          final blocked = PhoneUseService.sensitiveBlockReason(
            packageName: current.foregroundPackage,
            className: current.foregroundClass,
          );
          if (blocked != null) {
            stoppedReason = 'sensitive_app_blocked';
            stoppedAtStep = i;
            haltedError = blocked;
            break;
          }
        }
        if (stopOnWindowChange &&
            op != 'open_app' &&
            op != 'key' &&
            baselinePackage.isNotEmpty &&
            current.foregroundPackage.isNotEmpty &&
            current.foregroundPackage != baselinePackage) {
          stoppedReason = 'window_changed';
          stoppedAtStep = i;
          haltedError =
              'Foreground app changed unexpectedly from $baselinePackage '
              'to ${current.foregroundPackage}.';
          break;
        }
      }

      Map<String, Object?> stepResult;
      switch (op) {
        case 'click':
          stepResult = await _backend.click(
            elementId: _PhoneUseServiceObservations._readString(step, 'elementId'),
            viewId: _PhoneUseServiceObservations._readString(step, 'viewId'),
            text: _PhoneUseServiceObservations._readString(step, 'text'),
            desc: _PhoneUseServiceObservations._readString(step, 'desc'),
            contains: _PhoneUseServiceObservations._readString(step, 'contains'),
            index: _PhoneUseServiceObservations._readInt(step, 'index') ?? 0,
            x: _PhoneUseServiceObservations._readInt(step, 'x'),
            y: _PhoneUseServiceObservations._readInt(step, 'y'),
            normX: _PhoneUseServiceObservations._readDouble(step, 'normX'),
            normY: _PhoneUseServiceObservations._readDouble(step, 'normY'),
            longPress: step['longPress'] == true,
          );
        case 'type':
          final text = step['text'] is String ? step['text']! as String : '';
          stepResult = await _backend.typeText(
            text: text,
            elementId: _PhoneUseServiceObservations._readString(step, 'elementId'),
            viewId: _PhoneUseServiceObservations._readString(step, 'viewId'),
            targetText: _PhoneUseServiceObservations._readString(step, 'targetText'),
            desc: _PhoneUseServiceObservations._readString(step, 'desc'),
            contains: _PhoneUseServiceObservations._readString(step, 'contains'),
            index: _PhoneUseServiceObservations._readInt(step, 'index') ?? 0,
            clearFirst: step['clearFirst'] == true,
            submit: step['submit'] == true,
          );
        case 'swipe':
          stepResult = await _backend.swipe(
            fromX: _PhoneUseServiceObservations._readInt(step, 'fromX'),
            fromY: _PhoneUseServiceObservations._readInt(step, 'fromY'),
            toX: _PhoneUseServiceObservations._readInt(step, 'toX'),
            toY: _PhoneUseServiceObservations._readInt(step, 'toY'),
            direction: _PhoneUseServiceObservations._readString(step, 'direction'),
            durationMs: _PhoneUseServiceObservations._readInt(step, 'durationMs') ?? 320,
          );
        case 'key':
          stepResult = await _backend.globalAction(stepAction);
          if (stepResult['ok'] == true) {
            final waitRes = await _backend.waitForWindow(
              waitForChangeFrom:
                  (stepAction == 'home' || stepAction == 'back') &&
                      baselinePackage.isNotEmpty
                  ? baselinePackage
                  : null,
              timeoutMs: 800,
              settleMs: (_PhoneUseServiceObservations._readInt(step, 'settleMs') ?? 180).clamp(
                0,
                PhoneUseService.maxWaitDurationMs,
              ),
            );
            final newPkg = (waitRes['foregroundPackage'] as String?)?.trim();
            if (newPkg != null && newPkg.isNotEmpty) {
              baselinePackage = newPkg;
            } else {
              final refreshed = await refreshStatus();
              baselinePackage = refreshed.foregroundPackage;
            }
          }
        case 'open_app':
          final pkg = _PhoneUseServiceObservations._readString(step, 'packageName');
          final appName = _PhoneUseServiceObservations._readString(step, 'appName');
          final targetBlock = PhoneUseService.sensitiveBlockReason(packageName: pkg ?? '');
          if (targetBlock != null) {
            stoppedReason = 'sensitive_app_blocked';
            stoppedAtStep = i;
            haltedError = targetBlock;
            stepResult = <String, Object?>{'ok': false, 'error': targetBlock};
          } else {
            final appBlock = await _resolveSensitiveAppBlock(
              packageName: pkg ?? '',
              appName: appName,
              tool: 'pu_batch',
            );
            if (appBlock != null) {
              stoppedReason = 'sensitive_app_blocked';
              stoppedAtStep = i;
              haltedError = appBlock['error']?.toString();
              stepResult = appBlock;
            } else {
              stepResult = await _backend.openApp(
                packageName: pkg,
                appName: appName,
              );
              if (stepResult['ok'] == true) {
                final launchedPkg =
                    (stepResult['packageName'] as String?)?.trim() ?? '';
                final waitRes = await _backend.waitForWindow(
                  targetPackage: launchedPkg.isNotEmpty ? launchedPkg : null,
                  timeoutMs:
                      (_PhoneUseServiceObservations._readInt(step, 'waitTimeoutMs') ?? clampedWaitTimeoutMs)
                          .clamp(100, 15000),
                  settleMs:
                      (_PhoneUseServiceObservations._readInt(step, 'settleMs') ?? PhoneUseService.defaultOpenAppSettleMs)
                          .clamp(0, PhoneUseService.maxWaitDurationMs),
                );
                final landedPkg =
                    (waitRes['foregroundPackage'] as String?)?.trim() ?? '';
                if (landedPkg.isNotEmpty) {
                  baselinePackage = landedPkg;
                } else if (launchedPkg.isNotEmpty) {
                  baselinePackage = launchedPkg;
                }
                stepResult = <String, Object?>{
                  ...stepResult,
                  'windowMatched': waitRes['matched'] == true,
                };
              }
            }
          }
        case 'wait':
          final targetPkg = _PhoneUseServiceObservations._readString(step, 'waitForPackage');
          if (targetPkg != null) {
            final waitRes = await _backend.waitForWindow(
              targetPackage: targetPkg,
              timeoutMs:
                  (_PhoneUseServiceObservations._readInt(step, 'waitTimeoutMs') ?? clampedWaitTimeoutMs)
                      .clamp(100, 15000),
              settleMs: (_PhoneUseServiceObservations._readInt(step, 'settleMs') ?? 200).clamp(
                0,
                PhoneUseService.maxWaitDurationMs,
              ),
            );
            final landedPkg =
                (waitRes['foregroundPackage'] as String?)?.trim() ?? '';
            if (landedPkg.isNotEmpty) {
              baselinePackage = landedPkg;
            }
            stepResult = <String, Object?>{
              'ok': waitRes['ok'] == true && waitRes['matched'] == true,
              ...waitRes,
              if (waitRes['matched'] != true)
                'error': 'Timed out waiting for package $targetPkg.',
            };
          } else {
            final ms =
                (_PhoneUseServiceObservations._readInt(step, 'ms') ?? _PhoneUseServiceObservations._readInt(step, 'durationMs') ?? 250)
                    .clamp(0, PhoneUseService.maxWaitDurationMs);
            if (ms > 0) {
              await _sleep(Duration(milliseconds: ms));
            }
            stepResult = <String, Object?>{'ok': true, 'waitedMs': ms};
          }
        default:
          stepResult = <String, Object?>{
            'ok': false,
            'error': 'Unsupported pu_batch step op: "$op".',
          };
      }

      final stepOk = stepResult['ok'] == true;
      if (stepOk) {
        completedSteps++;
      }
      results.add(<String, Object?>{
        'step': i,
        'op': op,
        'ok': stepOk,
        if (stepResult['method'] != null) 'method': stepResult['method'],
        if (stepResult['resolvedId'] != null)
          'resolvedId': stepResult['resolvedId'],
        if (stepResult['selector'] != null) 'selector': stepResult['selector'],
        if (stepResult['targetLabel'] != null &&
            stepResult['targetLabel'].toString().isNotEmpty)
          'targetLabel': stepResult['targetLabel'],
        if (stepResult['packageName'] != null)
          'packageName': stepResult['packageName'],
        if (stepResult['submitted'] != null)
          'submitted': stepResult['submitted'],
        if (stepResult['imeAction'] != null)
          'imeAction': stepResult['imeAction'],
        if (stepResult['submitWarning'] != null)
          'submitWarning': stepResult['submitWarning'],
        if (stepResult['clipboardSet'] != null)
          'clipboardSet': stepResult['clipboardSet'],
        if (stepResult['pasted'] != null) 'pasted': stepResult['pasted'],
        if (stepResult['warning'] != null) 'warning': stepResult['warning'],
        if (stepResult['hint'] != null) 'hint': stepResult['hint'],
        if (stepResult['windowMatched'] != null)
          'windowMatched': stepResult['windowMatched'],
        if (stepResult['waitedMs'] != null) 'waitedMs': stepResult['waitedMs'],
        if (!stepOk && stepResult['error'] != null)
          'error': stepResult['error'],
      });

      if (stoppedReason != null) {
        break;
      }
      if (!stepOk && stopOnError) {
        stoppedReason = 'step_error';
        stoppedAtStep = i;
        haltedError =
            stepResult['error']?.toString() ?? 'Batch step $i ($op) failed.';
        break;
      }

      if (i < steps.length - 1 && op != 'wait' && op != 'open_app') {
        final delayMs =
            (_PhoneUseServiceObservations._readInt(step, 'delayAfterMs') ?? clampedStepDelayMs).clamp(
              0,
              2000,
            );
        if (delayMs > 0) {
          await _sleep(Duration(milliseconds: delayMs));
        }
      }
    }

    final batchOk =
        stoppedReason == null &&
        results.length == steps.length &&
        results.every((r) => r['ok'] == true);

    var payload = <String, Object?>{
      'ok': batchOk,
      'completedSteps': completedSteps,
      'totalSteps': steps.length,
      'results': results,
      'stoppedReason': ?stoppedReason,
      'stoppedAtStep': ?stoppedAtStep,
      if (!batchOk && haltedError != null) 'error': haltedError,
    };

    _recordAudit(
      tool: 'pu_batch',
      summary:
          'batch $completedSteps/${steps.length} steps'
          '${stoppedReason != null ? " ($stoppedReason)" : ""}',
      allowed: batchOk,
      foregroundPackage: _lastStatus.foregroundPackage,
    );

    if (returnUiTree || returnScreenshot) {
      if (stoppedReason == 'emergency_stop' ||
          stoppedReason == 'sensitive_app_blocked' ||
          stoppedReason == 'device_locked' ||
          stoppedReason == 'screen_off') {
        payload = <String, Object?>{
          ...payload,
          if (returnUiTree) 'uiTreeBlocked': true,
          if (returnUiTree)
            'uiTreeError': haltedError ?? 'UI tree withheld by safety guard.',
          if (returnScreenshot) 'screenshotBlocked': true,
          if (returnScreenshot)
            'screenshotError':
                haltedError ?? 'Screenshot withheld by safety guard.',
        };
      } else {
        payload = await _attachPostActionObservations(
          payload: payload,
          tool: 'pu_batch',
          returnUiTree: returnUiTree,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: settleMs,
          waitTimeoutMs: clampedWaitTimeoutMs,
          maxNodes: maxNodes,
          skipIfPayloadFailed: false,
        );
      }
    }
    return payload;
  }

  // ---------------------------------------------------------------------------
  // Internal Guardrails & Helpers
  // ---------------------------------------------------------------------------

}
