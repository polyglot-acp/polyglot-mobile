part of 'pda_mcp_server.dart';

/// Session-scoped `polyglot_set_reasoning_effort` MCP resolution, safe
/// lower-bound enforcement, and dispatch helpers for [PdaMcpServer].
extension _PdaMcpReasoningEffort on PdaMcpServer {
  static const Set<String> _disablingExactTokens = <String>{
    'none',
    'off',
    'disabled',
    'disable',
    'zero',
    'false',
    'no',
    '0',
    '0k',
    'no_thinking',
    'no-thinking',
    'nothinking',
    'thinking_off',
    'thinking-off',
    'reasoning_off',
    'reasoning-off',
    'unreasoned',
  };

  static const Set<String> _disablingTerminalTokens = <String>{
    'none',
    'off',
    'disabled',
    'disable',
    'zero',
  };

  static const Set<String> _disablingNoTargets = <String>{
    'thinking',
    'thought',
    'thoughts',
    'reasoning',
    'effort',
    'budget',
  };

  static final RegExp _zeroBudgetTokenPattern = RegExp(
    r'^0+(?:\.0+)?(?:k|t|tok|tokens?)?$',
  );

  static final RegExp _tokenSeparatorPattern = RegExp(r'[\s_\-:=/()]+');

  static final RegExp _effortPrefixPattern = RegExp(
    r'^(?:thinking|thought|reasoning|effort)[_\-\s:]+',
  );

  static const Map<String, List<String>> _canonicalTierAliases =
      <String, List<String>>{
        'low': <String>[
          'low',
          'minimal',
          'min',
          'light',
          'lite',
          'fast',
          'quick',
          'brief',
          'concise',
        ],
        'medium': <String>[
          'medium',
          'med',
          'mid',
          'moderate',
          'balanced',
          'normal',
          'standard',
          'default',
        ],
        'high': <String>['high', 'deep', 'heavy', 'thorough', 'extended'],
        'xhigh': <String>[
          'xhigh',
          'x_high',
          'x-high',
          'extra_high',
          'extra-high',
          'extrahigh',
          'extra high',
          'very_high',
          'very-high',
          'veryhigh',
          'very high',
          'max',
          'maximum',
          'highest',
          'ultra',
          'ultrathink',
        ],
      };

  static bool _isReasoningOptionCategory(String cat) =>
      cat == 'thought_level' ||
      cat == 'reasoning_effort' ||
      cat == 'reasoning';

  static bool _isNonReasoningCategory(String cat) =>
      cat == 'model' || cat == 'mode';

  /// Finds the primary reasoning / thought-level [HubRemoteConfigOption]
  /// advertised for a session, preferring explicit `category == 'thought_level'`.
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
      if (_isReasoningOptionCategory(cat)) {
        return opt;
      }
    }
    for (final opt in options) {
      final cat = opt.category?.trim().toLowerCase() ?? '';
      if (_isNonReasoningCategory(cat)) continue;
      final id = opt.id.trim().toLowerCase();
      if (id == 'thought_level' ||
          id == 'reasoning_effort' ||
          id.contains('thought') ||
          id.contains('reason') ||
          id.contains('effort')) {
        return opt;
      }
    }
    return null;
  }

  /// Returns `true` when [rawValue] (or an option's [label]) represents a
  /// disabling / zero-reasoning value (`none`, `off`, `disabled`, `0`, or
  /// budget `0`) rejected by the safe lower bound.
  static bool isDisablingReasoningEffort(String rawValue, {String? label}) {
    if (_looksDisablingText(rawValue)) return true;
    if (label != null && label.trim().isNotEmpty) {
      if (_looksDisablingText(label, checkLeadingToken: true)) return true;
    }
    return false;
  }

  static bool _looksDisablingText(
    String input, {
    bool checkLeadingToken = false,
  }) {
    final normalized = input.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (_disablingExactTokens.contains(normalized)) return true;

    final parsedNum = num.tryParse(normalized);
    if (parsedNum != null && parsedNum == 0) return true;
    if (_zeroBudgetTokenPattern.hasMatch(normalized)) return true;

    final parts = normalized
        .split(_tokenSeparatorPattern)
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return false;

    if (checkLeadingToken && _disablingTerminalTokens.contains(parts.first)) {
      return true;
    }
    if (parts.length >= 2) {
      final last = parts.last;
      if (_disablingTerminalTokens.contains(last) ||
          _zeroBudgetTokenPattern.hasMatch(last)) {
        return true;
      }
      if (parts.first == 'no' && _disablingNoTargets.contains(parts[1])) {
        return true;
      }
      if (_zeroBudgetTokenPattern.hasMatch(parts.first) &&
          (parts[1] == 'token' || parts[1] == 'tokens' || parts[1] == 'k')) {
        return true;
      }
      for (var i = 0; i < parts.length - 1; i++) {
        if (parts[i] == 'budget' &&
            _zeroBudgetTokenPattern.hasMatch(parts[i + 1])) {
          return true;
        }
        if (_zeroBudgetTokenPattern.hasMatch(parts[i]) &&
            (parts[i + 1] == 'token' || parts[i + 1] == 'tokens')) {
          return true;
        }
      }
    }
    return false;
  }

  static String _normalizeToken(String raw) {
    final stripped = raw
        .trim()
        .toLowerCase()
        .replaceFirst(_effortPrefixPattern, '');
    return stripped.replaceAll(RegExp(r'[\s\-]+'), '_');
  }

  static String? _canonicalTierFor(String raw) {
    final normalized = _normalizeToken(raw);
    if (_canonicalTierAliases.containsKey(normalized)) {
      return normalized;
    }
    return null;
  }

  static HubRemoteConfigChoice? _matchCanonicalChoice(
    List<HubRemoteConfigChoice> allowedChoices,
    String canonicalTier,
  ) {
    final aliases = _canonicalTierAliases[canonicalTier];
    if (aliases == null || allowedChoices.isEmpty) return null;

    // 1. Prefer exact normalized value match against ordered tier aliases.
    for (final alias in aliases) {
      final normAlias = _normalizeToken(alias);
      for (final choice in allowedChoices) {
        if (_normalizeToken(choice.value) == normAlias) {
          return choice;
        }
      }
    }

    // 2. Fall back to normalized choice display name match.
    for (final alias in aliases) {
      final normAlias = _normalizeToken(alias);
      for (final choice in allowedChoices) {
        if (_normalizeToken(choice.name) == normAlias) {
          return choice;
        }
      }
    }

    // 3. Support purely numeric positive token budgets (e.g. 2048/8192/24576).
    final numeric = <({HubRemoteConfigChoice choice, num budget})>[];
    for (final choice in allowedChoices) {
      final budget = num.tryParse(choice.value.trim());
      if (budget == null || budget <= 0) {
        numeric.clear();
        break;
      }
      numeric.add((choice: choice, budget: budget));
    }
    if (numeric.isNotEmpty) {
      numeric.sort((a, b) => a.budget.compareTo(b.budget));
      final len = numeric.length;
      final index = switch (canonicalTier) {
        'low' => 0,
        'medium' => len ~/ 2,
        'high' => len >= 4 ? len - 2 : len - 1,
        'xhigh' => len - 1,
        _ => 0,
      };
      return numeric[index].choice;
    }

    return null;
  }

  Future<PdaMcpToolResult> _handleReasoningEffort(
    Map<String, Object?> args, {
    required String nodeId,
    String? callerSessionId,
    bool isRemoteFallback = false,
  }) async {
    String? explicitSessionId;
    if (args.containsKey('sessionId')) {
      final raw = args['sessionId'];
      if (raw is! String || raw.trim().isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "sessionId" must be a non-empty string.',
        );
      }
      explicitSessionId = raw.trim();
    }
    if (args.containsKey('id')) {
      final raw = args['id'];
      if (raw is! String || raw.trim().isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "id" must be a non-empty string.',
        );
      }
      final trimmedId = raw.trim();
      if (explicitSessionId != null && explicitSessionId != trimmedId) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Conflicting "sessionId" and "id" arguments.',
        );
      }
      explicitSessionId ??= trimmedId;
    }

    final cleanCallerSessionId =
        (callerSessionId != null && callerSessionId.trim().isNotEmpty)
        ? callerSessionId.trim()
        : null;

    final String targetSessionId;
    if (isRemoteFallback) {
      if (explicitSessionId != null) {
        targetSessionId = explicitSessionId;
      } else if (cleanCallerSessionId != null &&
          _hasSessionOnNode(nodeId, cleanCallerSessionId)) {
        targetSessionId = cleanCallerSessionId;
      } else {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "sessionId" is required when targeting remote node "$nodeId".',
        );
      }
    } else {
      if (explicitSessionId != null) {
        if (!_hasLocalSession(explicitSessionId)) {
          return PdaMcpToolResult.error(
            HttpStatus.notFound,
            'Local session "$explicitSessionId" not found.',
          );
        }
        targetSessionId = explicitSessionId;
      } else if (cleanCallerSessionId != null) {
        if (!_hasLocalSession(cleanCallerSessionId)) {
          return PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Caller session "$cleanCallerSessionId" does not exist on this device. '
            'Pass a valid local "sessionId".',
          );
        }
        targetSessionId = cleanCallerSessionId;
      } else {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "sessionId" is required when invoked without a caller session context.',
        );
      }
    }

    final hasEffortArg = args.containsKey('effort') && args['effort'] != null;
    String? requestedEffort;
    var numericOrBoolZeroRequested = false;
    if (hasEffortArg) {
      final rawEffort = args['effort'];
      if (rawEffort is num && rawEffort == 0) {
        numericOrBoolZeroRequested = true;
      } else if (rawEffort is bool && rawEffort == false) {
        numericOrBoolZeroRequested = true;
      } else if (rawEffort is! String || rawEffort.trim().isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "effort" must be a non-empty string when provided.',
        );
      } else {
        requestedEffort = rawEffort.trim();
      }
    }

    final configOptions = delegate.sessionConfigOptionsFor(
      nodeId,
      targetSessionId,
    );
    final option = findReasoningEffortOption(configOptions);
    if (option == null) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.unprocessableEntity,
        body: <String, Object?>{
          'ok': false,
          'reason': 'unsupported',
          'nodeId': nodeId,
          'sessionId': targetSessionId,
          'error':
              'Session "$targetSessionId" does not expose a reasoning effort config option.',
        },
      );
    }

    final allowedChoices = option.options
        .where(
          (choice) =>
              !isDisablingReasoningEffort(choice.value, label: choice.name),
        )
        .toList(growable: false);
    final available = allowedChoices
        .map((choice) => choice.value)
        .toList(growable: false);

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
    if (numericOrBoolZeroRequested ||
        isDisablingReasoningEffort(requestedEffort!)) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.badRequest,
        body: <String, Object?>{
          'ok': false,
          'reason': 'lower_bound_rejected',
          'nodeId': nodeId,
          'sessionId': targetSessionId,
          'optionId': option.id,
          'current': option.currentValue,
          'available': available,
          'error':
              'Disabling reasoning effort ("${requestedEffort ?? args['effort']}") is not allowed. '
              'Choose "low" (or the lowest non-off tier) or above.',
        },
      );
    }

    if (allowedChoices.isEmpty) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.unprocessableEntity,
        body: <String, Object?>{
          'ok': false,
          'reason': 'unsupported',
          'nodeId': nodeId,
          'sessionId': targetSessionId,
          'optionId': option.id,
          'error':
              'Session "$targetSessionId" exposes no non-off reasoning effort values.',
        },
      );
    }

    // Resolve exact value (case-sensitive -> case-insensitive), exact display
    // label, or canonical tier (`low`, `medium`, `high`, `xhigh`).
    HubRemoteConfigChoice? matchedChoice;
    final lowerReq = requestedEffort.toLowerCase();

    for (final choice in option.options) {
      if (choice.value == requestedEffort) {
        matchedChoice = choice;
        break;
      }
    }
    if (matchedChoice == null) {
      for (final choice in option.options) {
        if (choice.value.trim().toLowerCase() == lowerReq) {
          matchedChoice = choice;
          break;
        }
      }
    }
    if (matchedChoice == null) {
      for (final choice in option.options) {
        if (choice.name.trim().toLowerCase() == lowerReq) {
          matchedChoice = choice;
          break;
        }
      }
    }
    if (matchedChoice != null &&
        isDisablingReasoningEffort(
          matchedChoice.value,
          label: matchedChoice.name,
        )) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.badRequest,
        body: <String, Object?>{
          'ok': false,
          'reason': 'lower_bound_rejected',
          'nodeId': nodeId,
          'sessionId': targetSessionId,
          'optionId': option.id,
          'current': option.currentValue,
          'available': available,
          'error':
              'Disabling reasoning effort ("${matchedChoice.value}") is not allowed. '
              'Choose "low" (or the lowest non-off tier) or above.',
        },
      );
    }

    if (matchedChoice == null) {
      final canonical = _canonicalTierFor(requestedEffort);
      if (canonical != null) {
        matchedChoice = _matchCanonicalChoice(allowedChoices, canonical);
      }
    }

    if (matchedChoice == null) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.badRequest,
        body: <String, Object?>{
          'ok': false,
          'reason': 'invalid_effort',
          'nodeId': nodeId,
          'sessionId': targetSessionId,
          'optionId': option.id,
          'current': option.currentValue,
          'available': available,
          'error':
              'Unsupported reasoning effort "$requestedEffort" for option "${option.id}". '
              'Available values: ${available.join(', ')}.',
        },
      );
    }

    final previous = option.currentValue;
    final targetValue = matchedChoice.value;
    final changed = targetValue != previous;

    if (changed) {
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
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      'sessionId': targetSessionId,
      'optionId': option.id,
      'previous': previous,
      'current': targetValue,
      'changed': changed,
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
