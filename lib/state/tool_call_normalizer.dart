import 'dart:convert';

import 'package:polyglot_core/polyglot_core.dart';

const List<String> _kCommandInputKeys = <String>[
  'CommandLine',
  'commandLine',
  'command_line',
  'command',
  'cmd',
  'script',
];

const List<String> _kOutputMapScalarKeys = <String>[
  'text',
  'result',
  'message',
  'content',
];

const Set<String> _kOutputMetadataOnlyKeys = <String>{
  'stdout',
  'stderr',
  'output',
  'text',
  'result',
  'message',
  'exitCode',
  'exit_code',
  'code',
  'status',
  'durationMs',
  'duration_ms',
  'ok',
};

const Set<String> _kMcpWrapperInputKeys = <String>{
  'toolname',
  'tool_name',
  'servername',
  'server_name',
};

bool _isMcpToolInvocation({Object? rawInput, String? title}) {
  if (rawInput is Map) {
    for (final key in rawInput.keys) {
      if (_kMcpWrapperInputKeys.contains(key.toString().trim().toLowerCase())) {
        return true;
      }
    }
  } else if (rawInput is String) {
    final trimmed = rawInput.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          for (final key in decoded.keys) {
            if (_kMcpWrapperInputKeys.contains(
              key.toString().trim().toLowerCase(),
            )) {
              return true;
            }
          }
        }
      } catch (_) {}
    }
  }
  final lowerTitle = title?.trim().toLowerCase() ?? '';
  if (lowerTitle.isEmpty) return false;
  if (lowerTitle == 'call_mcp_tool' ||
      lowerTitle == 'use_mcp_tool' ||
      lowerTitle.startsWith('mcp tool ') ||
      lowerTitle.startsWith('mcp:') ||
      lowerTitle.startsWith('mcp__') ||
      lowerTitle.startsWith('mcp_') ||
      lowerTitle.startsWith('polyglot_') ||
      lowerTitle.startsWith('pu_')) {
    return true;
  }
  return false;
}

/// Extracts a normalized command string for a `tool_call` entry from
/// `rawInput`, terminal `content` blocks, or `title` fallback (when
/// `kind == 'execute'` and the invocation is not an MCP tool wrapper),
/// matching Desktop Hub projection parity.
String? extractToolCallCommand({
  String? existingCommand,
  Object? rawInput,
  Object? content,
  String? kind,
  String? title,
  bool preferDerived = false,
}) {
  final cleanExisting = existingCommand?.trim();
  final derived = _extractCommandFromContent(content) ??
      _extractCommandFromRawInput(rawInput);

  if (preferDerived) {
    if (derived != null && derived.isNotEmpty) return derived;
    if (cleanExisting != null && cleanExisting.isNotEmpty) return cleanExisting;
  } else {
    if (cleanExisting != null && cleanExisting.isNotEmpty) return cleanExisting;
    if (derived != null && derived.isNotEmpty) return derived;
  }

  final normalizedKind = kind?.trim().toLowerCase() ?? '';
  if (normalizedKind == 'execute' &&
      !_isMcpToolInvocation(rawInput: rawInput, title: title)) {
    final cleanTitle = title?.trim();
    if (cleanTitle != null && cleanTitle.isNotEmpty) {
      return cleanTitle;
    }
  }
  return null;
}

/// Extracts normalized output text for a `tool_call` entry from
/// `terminalOutputDelta`, `content` text/terminal blocks, or `rawOutput`
/// (`String` or structured `Map`), matching Desktop Hub projection parity.
String? extractToolCallOutput({
  String? existingOutput,
  Object? rawOutput,
  Object? content,
  String? terminalOutputDelta,
  bool preferDerived = false,
}) {
  if (terminalOutputDelta != null && terminalOutputDelta.isNotEmpty) {
    return '${existingOutput ?? ''}$terminalOutputDelta';
  }

  final derived = _extractOutputFromContent(content) ??
      _extractOutputFromRawOutput(rawOutput);

  if (preferDerived) {
    if (derived != null && derived.isNotEmpty) return derived;
    if (existingOutput != null && existingOutput.isNotEmpty) {
      return existingOutput;
    }
    return null;
  }

  if (existingOutput != null && existingOutput.isNotEmpty) {
    return existingOutput;
  }
  return (derived != null && derived.isNotEmpty) ? derived : null;
}

/// Normalizes `command` and `output` fields on a raw persisted or wire
/// `tool_call` entry map in place so local Android snapshots and cold
/// hydrations retain Desktop Hub parity.
void normalizeRawToolCallEntryInPlace(
  Map<String, Object?> entry, {
  bool preferDerivedCommand = false,
  bool preferDerivedOutput = false,
}) {
  if (entry['type'] != 'tool_call') return;

  final existingCommand = entry['command'] is String
      ? entry['command']! as String
      : null;
  final existingOutput = entry['output'] is String
      ? entry['output']! as String
      : null;
  final kind = entry['kind'] is String ? entry['kind']! as String : null;
  final title = entry['title'] is String ? entry['title']! as String : null;

  final command = extractToolCallCommand(
    existingCommand: existingCommand,
    rawInput: entry['rawInput'],
    content: entry['content'],
    kind: kind,
    title: title,
    preferDerived: preferDerivedCommand,
  );
  if (command != null && command.isNotEmpty) {
    entry['command'] = command;
  }

  final output = extractToolCallOutput(
    existingOutput: existingOutput,
    rawOutput: entry['rawOutput'],
    content: entry['content'],
    preferDerived: preferDerivedOutput,
  );
  if (output != null && output.isNotEmpty) {
    entry['output'] = output;
  }
}

/// Parses a raw wire/snapshot entry map into [HubRemoteTranscriptEntry],
/// normalizing `tool_call` `command` and `output` fields before deserializing.
HubRemoteTranscriptEntry parseNormalizedTranscriptEntry(
  Map<String, Object?> raw,
) {
  if (raw['type'] != 'tool_call') {
    return HubRemoteTranscriptEntry.fromJson(raw);
  }
  final normalized = Map<String, Object?>.of(raw);
  normalizeRawToolCallEntryInPlace(normalized);
  return HubRemoteTranscriptEntry.fromJson(normalized);
}

/// Applies an incremental `tool_call_patch` op onto an existing
/// [HubRemoteTranscriptEntry], normalizing `command`, `output`, `kind`,
/// `title`, `status`, and `rawInput` consistently with Desktop Hub parity.
HubRemoteTranscriptEntry patchToolCallTranscriptEntry(
  HubRemoteTranscriptEntry cur,
  Map<String, Object?> op,
) {
  final nextTitle = op['title'] is String ? op['title']! as String : cur.title;
  final nextKind = op['kind'] is String ? op['kind']! as String : cur.kind;
  final nextStatus =
      op['status'] is String ? op['status']! as String : cur.status;
  final hasNewRawInput = op.containsKey('rawInput') && op['rawInput'] != null;
  final nextRawInput = hasNewRawInput ? op['rawInput'] : cur.rawInput;
  final explicitCommand = op['command'] is String &&
          (op['command']! as String).trim().isNotEmpty
      ? (op['command']! as String).trim()
      : null;

  final nextCommand =
      explicitCommand ??
      extractToolCallCommand(
        existingCommand: cur.command,
        rawInput: nextRawInput,
        content: op['content'],
        kind: nextKind,
        title: nextTitle,
        preferDerived: hasNewRawInput || op.containsKey('content'),
      );

  final termDelta = op['terminalOutputDelta'] as String?;
  final explicitOutput = op['output'] is String &&
          (op['output']! as String).isNotEmpty
      ? op['output']! as String
      : null;
  final hasDerivedOutputPayload =
      (op.containsKey('content') && op['content'] != null) ||
      (op.containsKey('rawOutput') && op['rawOutput'] != null);

  final String? nextOutput;
  if (termDelta != null && termDelta.isNotEmpty) {
    nextOutput = '${cur.output ?? ''}$termDelta';
  } else if (explicitOutput != null) {
    nextOutput = explicitOutput;
  } else if (hasDerivedOutputPayload) {
    nextOutput = extractToolCallOutput(
      existingOutput: cur.output,
      rawOutput: op['rawOutput'],
      content: op['content'],
      preferDerived: true,
    );
  } else {
    nextOutput = cur.output;
  }

  final nextStreaming =
      nextStatus == 'completed' || nextStatus == 'failed'
      ? false
      : cur.isStreaming;

  return HubRemoteTranscriptEntry(
    id: cur.id,
    type: cur.type,
    timestamp: cur.timestamp,
    text: cur.text,
    isStreaming: nextStreaming,
    agentId: cur.agentId,
    modelLabel: cur.modelLabel,
    title: nextTitle,
    status: nextStatus,
    kind: nextKind,
    command: nextCommand,
    output: nextOutput,
    toolCallId: cur.toolCallId,
    rawInput: nextRawInput,
    diffFiles: cur.diffFiles,
    diffs: cur.diffs,
    senderDeviceName: cur.senderDeviceName,
    workingDirectory: cur.workingDirectory,
    stdout: cur.stdout,
    stderr: cur.stderr,
    exitCode: cur.exitCode,
    isRunning: cur.isRunning,
    sharedWithAgent: cur.sharedWithAgent,
    contextDelivered: cur.contextDelivered,
    durationMs: cur.durationMs,
    branchId: cur.branchId,
    detached: cur.detached,
    summaryOfBranchId: cur.summaryOfBranchId,
    mergeGroupId: cur.mergeGroupId,
    landedBy: cur.landedBy,
    landedTrace: cur.landedTrace,
  );
}

String? _extractCommandFromContent(Object? content) {
  if (content is! List) return null;
  for (final item in content) {
    if (item is! Map) continue;
    if (item['type'] == 'terminal') {
      final cmd = item['command'];
      if (cmd is String && cmd.trim().isNotEmpty) return cmd.trim();
    }
  }
  return null;
}

String? _extractCommandFromRawInput(Object? rawInput) {
  if (rawInput == null) return null;
  if (rawInput is Map) {
    for (final key in _kCommandInputKeys) {
      final value = rawInput[key];
      final parsed = _stringifyCommandValue(value);
      if (parsed != null) return parsed;
    }
    final nested = rawInput['arguments'];
    if (nested != null) {
      return _extractCommandFromRawInput(nested);
    }
    return null;
  }
  if (rawInput is String) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return _extractCommandFromRawInput(decoded);
        }
      } on FormatException {
        return null;
      }
    }
  }
  return null;
}

String? _stringifyCommandValue(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty ? trimmed : null;
  }
  if (value is List) {
    final parts = value
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (parts.isNotEmpty) return parts.join(' ');
  }
  return null;
}

String? _extractOutputFromContent(Object? content) {
  if (content is! List) return null;
  final parts = <String>[];
  for (final item in content) {
    if (item is! Map) continue;
    final itemType = item['type'] as String?;
    if (itemType == 'diff') continue;
    if (itemType == 'terminal') {
      final out = item['output'];
      if (out is String && out.isNotEmpty) {
        parts.add(out);
      }
      continue;
    }
    if (itemType == 'content') {
      final nested = item['content'];
      if (nested is Map) {
        final text = nested['text'];
        if (text is String && text.isNotEmpty) {
          parts.add(text);
          continue;
        }
      }
    }
    final text = item['text'];
    if (text is String && text.isNotEmpty) {
      parts.add(text);
    }
  }
  return parts.isEmpty ? null : parts.join('\n');
}

String? _extractOutputFromRawOutput(Object? rawOutput) {
  if (rawOutput == null) return null;
  if (rawOutput is String) {
    return rawOutput.isNotEmpty ? rawOutput : null;
  }
  if (rawOutput is Map) {
    final directOut = rawOutput['output'];
    if (directOut is String && directOut.isNotEmpty) return directOut;

    final stdout = rawOutput['stdout'] is String
        ? rawOutput['stdout']! as String
        : '';
    final stderr = rawOutput['stderr'] is String
        ? rawOutput['stderr']! as String
        : '';
    if (stdout.isNotEmpty && stderr.isNotEmpty) {
      return stdout.endsWith('\n') ? '$stdout$stderr' : '$stdout\n$stderr';
    }
    if (stdout.isNotEmpty) return stdout;
    if (stderr.isNotEmpty) return stderr;

    for (final key in _kOutputMapScalarKeys) {
      final value = rawOutput[key];
      if (value is String && value.isNotEmpty) return value;
      if (key == 'content' && value is List) {
        final extracted = _extractOutputFromContent(value);
        if (extracted != null && extracted.isNotEmpty) return extracted;
      }
    }

    final hasStructuredPayload = rawOutput.keys.any(
      (k) => !_kOutputMetadataOnlyKeys.contains(k.toString()),
    );
    if (hasStructuredPayload) {
      try {
        return jsonEncode(rawOutput);
      } catch (_) {
        return null;
      }
    }
  }
  return null;
}
