part of 'pda_mcp_server.dart';

/// Session-scoped `polyglot_set_reasoning_effort` MCP resolution, safe
/// lower-bound enforcement, and dispatch helpers for [PdaMcpServer].
extension _PdaMcpReasoningEffort on PdaMcpServer {
  static const Set<String> _disablingExactTokens = <String>{
    'none', 'off', 'disabled', 'disable', 'zero', 'false', 'no', '0', '0k',
    'nothink', 'no_think', 'no-think', 'nothinking', 'no_thinking',
    'no-thinking', 'thinking_off', 'thinking-off', 'reasoning_off',
    'reasoning-off', 'unreasoned',
  };

  static const Set<String> _disablingWords = <String>{
    'none', 'off', 'disabled', 'disable', 'zero',
  };

  static const Set<String> _domainTerms = <String>{
    'thinking', 'think', 'thought', 'thoughts', 'reasoning', 'reason',
    'effort', 'budget', 'level', 'mode', 'tier', 'cot',
  };

  static final RegExp _zeroBudgetToken = RegExp(
    r'^0+(?:\.0+)?(?:k|t|tok|tokens?)?$',
  );
  static final RegExp _parenthesizedDisabling = RegExp(
    r'\(\s*(?:0+(?:\.0+)?(?:k|\s*tokens?)?|off|none|disabled)\s*\)$',
  );
  static final RegExp _tokenSeparator = RegExp(r'[\s_\-:=/()·•,]+');
  static final RegExp _effortPrefix = RegExp(
    r'^(?:(?:thinking|thought|reasoning|effort)[_\-\s:]+)+',
  );

  static const Map<String, List<String>> _canonicalTierAliases =
      <String, List<String>>{
        'low': <String>[
          'low', 'minimal', 'min', 'light', 'lite', 'fast', 'quick', 'brief',
          'concise',
        ],
        'medium': <String>[
          'medium', 'med', 'mid', 'moderate', 'balanced', 'normal', 'standard',
          'default',
        ],
        'high': <String>['high', 'deep', 'heavy', 'thorough', 'extended'],
        'xhigh': <String>[
          'xhigh', 'x_high', 'x-high', 'extra_high', 'extra-high', 'extrahigh',
          'extra high', 'very_high', 'very-high', 'veryhigh', 'very high',
          'max', 'maximum', 'highest', 'ultra', 'ultrathink',
        ],
      };

  /// Finds the primary reasoning / thought-level [HubRemoteConfigOption],
  /// preferring `category == 'thought_level'`, then reasoning categories, then
  /// reasoning/thought/think/effort option IDs.
  static HubRemoteConfigOption? findReasoningEffortOption(
    List<HubRemoteConfigOption> options,
  ) {
    for (final opt in options) {
      if ((opt.category?.trim().toLowerCase() ?? '') == 'thought_level') {
        return opt;
      }
    }
    for (final opt in options) {
      final cat = opt.category?.trim().toLowerCase() ?? '';
      if (cat == 'reasoning_effort' || cat == 'reasoning') return opt;
    }
    for (final opt in options) {
      final cat = opt.category?.trim().toLowerCase() ?? '';
      if (cat == 'model' || cat == 'mode') continue;
      final id = opt.id.trim().toLowerCase();
      if (id == 'thought_level' ||
          id == 'reasoning_effort' ||
          id.contains('thought') ||
          id.contains('think') ||
          id.contains('reason') ||
          id.contains('effort')) {
        return opt;
      }
    }
    return null;
  }

  /// Returns `true` when [rawValue] (or display [label]) represents a
  /// disabling / zero-reasoning value rejected by the safe lower bound.
  static bool isDisablingReasoningEffort(String rawValue, {String? label}) =>
      _looksDisablingText(rawValue, isLabel: false) ||
      (label != null &&
          label.trim().isNotEmpty &&
          _looksDisablingText(label, isLabel: true));

  static bool _looksDisablingText(String input, {required bool isLabel}) {
    final normalized = input.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (_disablingExactTokens.contains(normalized)) return true;

    final parsedNum = num.tryParse(normalized);
    if (parsedNum != null && parsedNum == 0) return true;
    if (_zeroBudgetToken.hasMatch(normalized)) return true;
    if (_parenthesizedDisabling.hasMatch(normalized)) return true;

    final parts = normalized
        .split(_tokenSeparator)
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return false;

    if (isLabel && _disablingWords.contains(parts.first)) return true;
    if (!isLabel && _zeroBudgetToken.hasMatch(parts.last)) return true;

    for (var i = 0; i < parts.length - 1; i++) {
      final a = parts[i];
      final b = parts[i + 1];
      final aZero = _zeroBudgetToken.hasMatch(a);
      final bZero = _zeroBudgetToken.hasMatch(b);
      if (_domainTerms.contains(a) && (_disablingWords.contains(b) || bZero)) {
        return true;
      }
      if ((_disablingWords.contains(a) || aZero) && _domainTerms.contains(b)) {
        return true;
      }
      if (a == 'no' && _domainTerms.contains(b)) return true;
      if (aZero && (b == 'token' || b == 'tokens' || b == 'k')) return true;
    }
    return false;
  }

  static String _normalizeToken(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceFirst(_effortPrefix, '')
      .replaceAll(RegExp(r'[\s\-]+'), '_');

  static HubRemoteConfigChoice? _findExactChoice(
    List<HubRemoteConfigChoice> choices,
    String requestedEffort,
  ) {
    for (final c in choices) {
      if (c.value == requestedEffort) return c;
    }
    final lower = requestedEffort.toLowerCase();
    for (final c in choices) {
      if (c.value.trim().toLowerCase() == lower) return c;
    }
    for (final c in choices) {
      if (c.name.trim().toLowerCase() == lower) return c;
    }
    return null;
  }

  static HubRemoteConfigChoice? _matchCanonicalChoice(
    List<HubRemoteConfigChoice> allowedChoices,
    String rawEffort,
  ) {
    final canonicalTier = _normalizeToken(rawEffort);
    final aliases = _canonicalTierAliases[canonicalTier];
    if (aliases == null || allowedChoices.isEmpty) return null;

    for (final alias in aliases) {
      final normAlias = _normalizeToken(alias);
      for (final c in allowedChoices) {
        if (_normalizeToken(c.value) == normAlias) return c;
      }
    }
    for (final alias in aliases) {
      final normAlias = _normalizeToken(alias);
      for (final c in allowedChoices) {
        if (_normalizeToken(c.name) == normAlias) return c;
      }
    }

    // Support positive numeric token budgets (even alongside `auto` / `-1`).
    final numeric = <({HubRemoteConfigChoice choice, num budget})>[];
    for (final c in allowedChoices) {
      final budget = num.tryParse(c.value.trim());
      if (budget != null && budget > 0) {
        numeric.add((choice: c, budget: budget));
      }
    }
    if (numeric.isEmpty) return null;
    numeric.sort((a, b) => a.budget.compareTo(b.budget));
    final len = numeric.length;
    final index = switch (canonicalTier) {
      'low' => 0,
      'medium' => (len - 1) ~/ 2,
      'high' => len >= 4 ? len - 2 : len - 1,
      'xhigh' => len - 1,
      _ => 0,
    };
    return numeric[index].choice;
  }

  static PdaMcpToolResult _effortError({
    required int statusCode,
    required String reason,
    required String nodeId,
    required String sessionId,
    required String error,
    String? optionId,
    String? current,
    List<String>? available,
  }) => PdaMcpToolResult(
    statusCode: statusCode,
    body: <String, Object?>{
      'ok': false,
      'reason': reason,
      'nodeId': nodeId,
      'sessionId': sessionId,
      'optionId': ?optionId,
      'current': ?current,
      'available': ?available,
      'error': error,
    },
  );

  ({String? sessionId, PdaMcpToolResult? error}) _resolveReasoningTargetSession(
    Map<String, Object?> args, {
    required String nodeId,
    required String? callerSessionId,
    required bool isRemoteFallback,
  }) {
    final parsed = _PdaMcpAppDispatch._parseExplicitSessionIdArgs(args);
    if (parsed.error != null) return parsed;
    final explicitSessionId = parsed.sessionId;
    final cleanCaller =
        (callerSessionId != null && callerSessionId.trim().isNotEmpty)
        ? callerSessionId.trim()
        : null;

    if (isRemoteFallback) {
      if (explicitSessionId != null) {
        return (sessionId: explicitSessionId, error: null);
      }
      if (cleanCaller != null && _hasSessionOnNode(nodeId, cleanCaller)) {
        return (sessionId: cleanCaller, error: null);
      }
      return (
        sessionId: null,
        error: PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "sessionId" is required when targeting remote node "$nodeId".',
        ),
      );
    }

    if (explicitSessionId != null) {
      if (!_hasLocalSession(explicitSessionId)) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.notFound,
            'Local session "$explicitSessionId" not found.',
          ),
        );
      }
      return (sessionId: explicitSessionId, error: null);
    }
    if (cleanCaller != null) {
      if (!_hasLocalSession(cleanCaller)) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Caller session "$cleanCaller" does not exist on this device. '
            'Pass a valid local "sessionId".',
          ),
        );
      }
      return (sessionId: cleanCaller, error: null);
    }
    return (
      sessionId: null,
      error: PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "sessionId" is required when invoked without a caller session context.',
      ),
    );
  }

  Future<PdaMcpToolResult> _handleReasoningEffort(
    Map<String, Object?> args, {
    required String nodeId,
    String? callerSessionId,
    bool isRemoteFallback = false,
  }) async {
    final target = _resolveReasoningTargetSession(
      args,
      nodeId: nodeId,
      callerSessionId: callerSessionId,
      isRemoteFallback: isRemoteFallback,
    );
    if (target.error != null) return target.error!;
    final targetSessionId = target.sessionId!;

    final hasEffortArg = args.containsKey('effort') && args['effort'] != null;
    String? requestedEffort;
    var literalZeroRequested = false;
    if (hasEffortArg) {
      final raw = args['effort'];
      if ((raw is num && raw == 0) || (raw is bool && raw == false)) {
        literalZeroRequested = true;
      } else if (raw is! String || raw.trim().isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "effort" must be a non-empty string when provided.',
        );
      } else {
        requestedEffort = raw.trim();
      }
    }

    final configOptions = delegate.sessionConfigOptionsFor(
      nodeId,
      targetSessionId,
    );
    final option = findReasoningEffortOption(configOptions);
    if (option == null) {
      if (isRemoteFallback && !_hasSessionOnNode(nodeId, targetSessionId)) {
        return PdaMcpToolResult.error(
          HttpStatus.notFound,
          'Remote session "$targetSessionId" not found on "$nodeId".',
        );
      }
      return _effortError(
        statusCode: HttpStatus.unprocessableEntity,
        reason: 'unsupported',
        nodeId: nodeId,
        sessionId: targetSessionId,
        error:
            'Session "$targetSessionId" does not expose a reasoning effort config option.',
      );
    }

    final allowedChoices = option.options
        .where((c) => !isDisablingReasoningEffort(c.value, label: c.name))
        .toList(growable: false);
    final available = allowedChoices.map((c) => c.value).toList(growable: false);

    // Read-only query mode when `effort` is omitted.
    if (!hasEffortArg) {
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': nodeId,
        'sessionId': targetSessionId,
        'optionId': option.id,
        'current': option.currentValue,
        'available': available,
      });
    }

    // Safe lower bound: reject disabling / zero-reasoning values explicitly.
    if (literalZeroRequested || isDisablingReasoningEffort(requestedEffort!)) {
      return _effortError(
        statusCode: HttpStatus.badRequest,
        reason: 'lower_bound_rejected',
        nodeId: nodeId,
        sessionId: targetSessionId,
        optionId: option.id,
        current: option.currentValue,
        available: available,
        error:
            'Disabling reasoning effort ("${requestedEffort ?? args['effort']}") is not allowed. '
            'Choose "low" (or the lowest non-off tier) or above.',
      );
    }

    if (allowedChoices.isEmpty) {
      return _effortError(
        statusCode: HttpStatus.unprocessableEntity,
        reason: 'unsupported',
        nodeId: nodeId,
        sessionId: targetSessionId,
        optionId: option.id,
        error:
            'Session "$targetSessionId" exposes no non-off reasoning effort values.',
      );
    }

    var matched = _findExactChoice(option.options, requestedEffort);
    if (matched != null &&
        isDisablingReasoningEffort(matched.value, label: matched.name)) {
      return _effortError(
        statusCode: HttpStatus.badRequest,
        reason: 'lower_bound_rejected',
        nodeId: nodeId,
        sessionId: targetSessionId,
        optionId: option.id,
        current: option.currentValue,
        available: available,
        error:
            'Disabling reasoning effort ("${matched.value}") is not allowed. '
            'Choose "low" (or the lowest non-off tier) or above.',
      );
    }
    matched ??= _matchCanonicalChoice(allowedChoices, requestedEffort);
    if (matched == null) {
      return _effortError(
        statusCode: HttpStatus.badRequest,
        reason: 'invalid_effort',
        nodeId: nodeId,
        sessionId: targetSessionId,
        optionId: option.id,
        current: option.currentValue,
        available: available,
        error:
            'Unsupported reasoning effort "$requestedEffort" for option "${option.id}". '
            'Available values: ${available.join(', ')}.',
      );
    }

    final previous = option.currentValue;
    final targetValue = matched.value;
    // Always dispatch idempotent `session.config.set` so cold/cached options or
    // pre-delta consecutive calls never silently no-op on the live engine.
    try {
      await delegate.setSessionConfigOption(
        nodeId: nodeId,
        sessionId: targetSessionId,
        configId: option.id,
        value: targetValue,
      );
    } catch (err) {
      return PdaMcpToolResult.error(
        HttpStatus.badGateway,
        'Failed updating reasoning effort on "$targetSessionId": $err',
      );
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      'sessionId': targetSessionId,
      'optionId': option.id,
      'previous': previous,
      'current': targetValue,
      'changed': targetValue != previous,
      'available': available,
    });
  }

  bool _hasSessionOnNode(String nodeId, String sessionId) {
    if (delegate.mirrorFor(nodeId, sessionId) != null) return true;
    for (final node in delegate.allNodes) {
      if (node.nodeId != nodeId) continue;
      for (final s in node.sessions) {
        if (s.id == sessionId) return true;
      }
    }
    return false;
  }
}
