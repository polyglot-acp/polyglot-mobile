import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Canonical `acpd-core` / Hub wire entry type constants.
///
/// Always prefer [kWireAssistantMessage] in tests instead of hand-typing the
/// legacy `'agent_message'` alias.
const String kWireAssistantMessage = 'assistant_message';
const String kWireUserPrompt = 'user_prompt';
const String kWireThought = 'thought';
const String kWireToolCall = 'tool_call';
const String kWireCompaction = 'compaction';
const String kWireChildCompletion = 'child_completion';
const String kWireLocalShell = 'local_shell';
const String kWireLegacyAgentMessage = 'agent_message';

/// Standard narrow real-device viewport gate (`360×792` @ 1.0 DPR).
const Size kNarrowPhoneViewport = Size(360, 792);

/// Applies the standardized narrow phone viewport (`360×792`) with automatic
/// tearDown restoration.
void useNarrowPhoneViewport(
  WidgetTester tester, {
  Size size = kNarrowPhoneViewport,
  double devicePixelRatio = 1.0,
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = devicePixelRatio;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// Canonical complete UTF-8 `TextByteSlice` wire map for [text] (`ADR 0007`).
Map<String, Object?> wireTextSlice(String text) {
  final byteLen = utf8.encode(text).length;
  return <String, Object?>{
    'offsetBytes': 0,
    'lengthBytes': byteLen,
    'totalBytes': byteLen,
    'isComplete': true,
  };
}

Map<String, Object?> wireAssistantEntry({
  required String id,
  required String text,
  int seq = 1,
  String timestamp = '2026-12-25T10:00:00Z',
  bool isStreaming = false,
  String? modelLabel,
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireAssistantMessage,
  'text': text,
  'textSlice': wireTextSlice(text),
  'timestamp': timestamp,
  'isStreaming': isStreaming,
  'modelLabel': ?modelLabel,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireUserEntry({
  required String id,
  required String text,
  int seq = 1,
  String timestamp = '2026-12-25T10:00:00Z',
  List<Map<String, Object?>>? attachments,
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireUserPrompt,
  'text': text,
  'textSlice': wireTextSlice(text),
  'timestamp': timestamp,
  'attachments': ?attachments,
  'branchId': ?branchId,
};

Map<String, Object?> wireThoughtEntry({
  required String id,
  required String text,
  int seq = 1,
  String timestamp = '2026-12-25T10:00:00Z',
  bool isStreaming = false,
  String? startedAt,
  String? completedAt,
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireThought,
  'text': text,
  'timestamp': timestamp,
  'isStreaming': isStreaming,
  'startedAt': startedAt ?? timestamp,
  'completedAt': ?completedAt,
  'branchId': ?branchId,
};

Map<String, Object?> wireCatalogThoughtEntry({
  required String id,
  int seq = 1,
  String timestamp = '2026-12-25T10:00:00Z',
  bool isStreaming = false,
  String? startedAt,
  String? completedAt,
  int? durationMs,
  int detailByteSize = 128,
  String? detailTag,
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireThought,
  'timestamp': timestamp,
  'startedAt': startedAt ?? timestamp,
  'completedAt': isStreaming ? null : (completedAt ?? timestamp),
  'durationMs': durationMs,
  'details': detailByteSize > 0
      ? <Map<String, Object?>>[
          <String, Object?>{
            'kind': 'thought',
            'byteSize': detailByteSize,
            'count': 1,
          },
        ]
      : const <Map<String, Object?>>[],
  'detailTag': detailTag ?? 'thought-$id',
  'branchId': ?branchId,
};

Map<String, Object?> wireToolCallEntry({
  required String id,
  required String title,
  int seq = 1,
  String status = 'completed',
  String kind = 'execute',
  String output = '',
  String? toolName,
  int? durationMs,
  List<Map<String, Object?>> changedFiles = const <Map<String, Object?>>[],
  List<Map<String, Object?>> details = const <Map<String, Object?>>[],
  String? detailTag,
  Map<String, Object?>? portal,
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireToolCall,
  'toolCallId': id,
  'title': title,
  'status': status,
  'kind': kind,
  'durationMs': durationMs,
  'toolName': ?toolName,
  'changedFiles': changedFiles,
  'details': details,
  'detailTag': detailTag ?? 'tool-$id',
  'portal': ?portal,
  if (output.isNotEmpty) 'output': output,
  'timestamp': timestamp,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireCatalogLocalShellEntry({
  required String id,
  required String command,
  int seq = 1,
  String workingDirectory = '/tmp/polyglot-mobile',
  int? exitCode = 0,
  bool isRunning = false,
  int? durationMs,
  bool sharedWithAgent = true,
  bool contextDelivered = true,
  List<Map<String, Object?>> details = const <Map<String, Object?>>[],
  String? detailTag,
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireLocalShell,
  'command': command,
  'workingDirectory': workingDirectory,
  'exitCode': exitCode,
  'isRunning': isRunning,
  'durationMs': durationMs,
  'sharedWithAgent': sharedWithAgent,
  'contextDelivered': contextDelivered,
  'details': details,
  'detailTag': detailTag ?? 'shell-$id',
  'timestamp': timestamp,
  'branchId': ?branchId,
};

Map<String, Object?> wireCompactionEntry({
  required String id,
  int seq = 1,
  String status = 'in_progress',
  String text = 'Compacting conversation history...',
  String? error,
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireCompaction,
  'status': status,
  'trigger': 'manual',
  'text': text,
  if (text.isNotEmpty) 'summary': text,
  if (text.isNotEmpty) 'summarySlice': wireTextSlice(text),
  'error': ?error,
  'timestamp': timestamp,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireChildCompletionEntry({
  required String id,
  required String childSessionId,
  required String sourceNodeId,
  int seq = 1,
  String? childTitle,
  String status = 'completed',
  String? summary,
  String? error,
  String timestamp = '2026-12-28T09:30:00Z',
  String? branchId,
  bool detached = false,
  int? detachedAtEpoch,
}) => <String, Object?>{
  'id': id,
  'seq': seq,
  'type': kWireChildCompletion,
  'timestamp': timestamp,
  'childSessionId': childSessionId,
  'childTitle': ?childTitle,
  'sourceNodeId': sourceNodeId,
  'status': status,
  'summary': ?summary,
  if (summary != null && summary.isNotEmpty)
    'summarySlice': wireTextSlice(summary),
  'error': ?error,
  'branchId': ?branchId,
  if (detached) 'detached': true,
  'detachedAtEpoch': ?detachedAtEpoch,
};

HubEnvelope wireSnapshotEnvelope({
  required String nodeId,
  required String sessionId,
  int seq = 1,
  String status = 'idle',
  String title = 'Test Session',
  String agentId = 'demo-acp',
  String workspacePath = '/tmp/polyglot-mobile',
  List<Map<String, Object?>> entries = const <Map<String, Object?>>[],
  Map<String, Object?> extraPayload = const <String, Object?>{},
}) => HubEnvelope(
  type: HubMessageType.sessionSnapshot,
  nodeId: nodeId,
  payload: <String, Object?>{
    'sessionId': sessionId,
    'seq': seq,
    'totalEntryCount': entries.length,
    'hasMoreBefore': false,
    'nextBeforeCursor': null,
    'pendingApprovalIds': const <String>[],
    'header': <String, Object?>{
      'id': sessionId,
      'nodeId': nodeId,
      'title': title,
      'agentId': agentId,
      'status': status,
      'workspacePath': workspacePath,
    },
    'entries': entries,
    ...extraPayload,
  },
);

HubEnvelope wireDeltaEnvelope({
  required String nodeId,
  required String sessionId,
  required int seq,
  required List<Map<String, Object?>> ops,
}) => HubEnvelope(
  type: HubMessageType.sessionDelta,
  nodeId: nodeId,
  payload: <String, Object?>{
    'sessionId': sessionId,
    'seq': seq,
    'ops': ops,
  },
);
