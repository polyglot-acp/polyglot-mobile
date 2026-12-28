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

Map<String, Object?> wireAssistantEntry({
  required String id,
  required String text,
  String timestamp = '2026-12-25T10:00:00Z',
  bool isStreaming = false,
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'type': kWireAssistantMessage,
  'text': text,
  'timestamp': timestamp,
  'isStreaming': isStreaming,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireUserEntry({
  required String id,
  required String text,
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'type': kWireUserPrompt,
  'text': text,
  'timestamp': timestamp,
  'branchId': ?branchId,
};

Map<String, Object?> wireThoughtEntry({
  required String id,
  required String text,
  String timestamp = '2026-12-25T10:00:00Z',
  bool isStreaming = false,
  String? startedAt,
  String? completedAt,
  String? branchId,
}) => <String, Object?>{
  'id': id,
  'type': kWireThought,
  'text': text,
  'timestamp': timestamp,
  'isStreaming': isStreaming,
  'startedAt': ?startedAt,
  'completedAt': ?completedAt,
  'branchId': ?branchId,
};

Map<String, Object?> wireToolCallEntry({
  required String id,
  required String title,
  String status = 'completed',
  String kind = 'execute',
  String output = '',
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'type': kWireToolCall,
  'toolCallId': id,
  'title': title,
  'status': status,
  'kind': kind,
  'output': output,
  'timestamp': timestamp,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireCompactionEntry({
  required String id,
  String status = 'in_progress',
  String text = 'Compacting conversation history...',
  String? error,
  String timestamp = '2026-12-25T10:00:00Z',
  String? branchId,
  bool detached = false,
}) => <String, Object?>{
  'id': id,
  'type': kWireCompaction,
  'status': status,
  'text': text,
  'error': ?error,
  'timestamp': timestamp,
  'branchId': ?branchId,
  if (detached) 'detached': true,
};

Map<String, Object?> wireChildCompletionEntry({
  required String id,
  required String childSessionId,
  required String sourceNodeId,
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
  'type': kWireChildCompletion,
  'timestamp': timestamp,
  'childSessionId': childSessionId,
  'childTitle': ?childTitle,
  'sourceNodeId': sourceNodeId,
  'status': status,
  'summary': ?summary,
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
