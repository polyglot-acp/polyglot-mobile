import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/hooks/mobile_session_hook_pipeline.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_linux_container.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_secret_store.dart';

/// Shared deterministic boundary harness around [LocalAcpdService].
final class FakeLocalEngineHarness {
  FakeLocalEngineHarness({
    required this.supportDir,
    HubNodeInfo? initialNode,
    LocalProcessRunner? processRunner,
    LocalSessionStore? sessionStore,
    MobileSessionHookPipeline? hookPipeline,
    PdaSecretCipher? secretCipher,
    Duration? idleDisconnectTimeout,
    this.defaultSessionId = 'local-sess-1',
    this.customHandler,
  }) {
    final runtimeDir = p.join(supportDir.path, 'runtime');
    final workspacesDir = p.join(supportDir.path, 'workspaces');
    service = LocalAcpdService(
      supportDirProvider: () async => supportDir,
      nativeLibDirProvider: () async => '',
      sessionStore: sessionStore,
      hookPipeline: hookPipeline,
      secretCipher: secretCipher,
      testEnvelopeSender: _onOutbound,
      testEngineEvents: _events.stream,
      initialLocalNode:
          initialNode ??
          const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'demo-acp',
                name: 'Demo ACP',
                installed: true,
                authStatus: 'signed_in',
                version: '1.0.0',
              ),
            ],
          ),
      initialDiagnostics: LocalRuntimeDiagnostics(
        ffiLoaded: true,
        protocolVersion: 1,
        platform: 'android',
        arch: 'aarch64',
        runtimeDir: runtimeDir,
        workspacesDir: workspacesDir,
        execProbeState: LocalExecProbeState.passed,
        execProbeDetail: 'ELF execve() OK',
      ),
      processRunner: processRunner,
      idleDisconnectTimeout:
          idleDisconnectTimeout ?? LocalAcpdService.defaultIdleDisconnectTimeout,
    );
  }

  final Directory supportDir;
  final String defaultSessionId;
  final List<HubEnvelope> sent = <HubEnvelope>[];
  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  late final LocalAcpdService service;

  void Function(HubEnvelope env)? customHandler;

  void _onOutbound(HubEnvelope env) {
    sent.add(env);
    if (customHandler != null) {
      customHandler!(env);
      return;
    }

    switch (env.type) {
      case HubMessageType.sessionCreate:
        emit(<String, Object?>{
          'version': 1,
          'id': 'ack_${env.id}',
          'type': HubMessageType.ack,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'correlationId': env.id,
          'payload': <String, Object?>{
            'ok': true,
            'detail': 'session_created',
            'session': <String, Object?>{
              'id': defaultSessionId,
              'nodeId': kLocalPhoneNodeId,
              'title': (env.payload['title'] as String?) ?? 'Local Session',
              'agentId': (env.payload['agentId'] as String?) ?? 'demo-acp',
              'status': 'idle',
              'workspacePath': (env.payload['workspacePath'] as String?) ?? '',
            },
          },
        });
      case HubMessageType.sessionSubscribe:
        final sid = (env.payload['sessionId'] as String?) ?? defaultSessionId;
        emit(<String, Object?>{
          'version': 1,
          'id': 'snap_${env.id}',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'correlationId': env.id,
          'payload': <String, Object?>{
            'sessionId': sid,
            'seq': 1,
            'header': <String, Object?>{
              'id': sid,
              'nodeId': kLocalPhoneNodeId,
              'title': 'Local Session',
              'agentId': 'demo-acp',
              'status': 'idle',
            },
            'entries': const <Object?>[],
          },
        });
      case LocalHubMessageType.sessionEntryAppend:
        final sid = (env.payload['sessionId'] as String?) ?? defaultSessionId;
        final entry = env.payload['entry'];
        emit(<String, Object?>{
          'version': 1,
          'id': 'delta_${env.id}',
          'type': HubMessageType.sessionDelta,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': sid,
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{'op': 'entry_append', 'entry': entry},
            ],
          },
        });
        emitAck(env.id, detail: 'entry_appended');
      case LocalHubMessageType.providerProbe:
        emitAck(
          env.id,
          detail: 'provider_probed',
          extra: <String, Object?>{
            'providerId': env.payload['providerId'],
            'authMethods': <Object?>[
              <String, Object?>{'id': 'oauth', 'name': 'OAuth'},
            ],
          },
        );
      default:
        emitAck(env.id, detail: 'ok');
    }
  }

  void emit(Map<String, Object?> raw) {
    if (!_events.isClosed) {
      _events.add(raw);
    }
  }

  void emitAck(
    String correlationId, {
    String detail = 'ok',
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    emit(<String, Object?>{
      'version': 1,
      'id': 'ack_$correlationId',
      'type': HubMessageType.ack,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'nodeId': kLocalPhoneNodeId,
      'correlationId': correlationId,
      'payload': <String, Object?>{'ok': true, 'detail': detail, ...extra},
    });
  }

  void emitError(
    String correlationId, {
    required String code,
    required String message,
  }) {
    emit(<String, Object?>{
      'version': 1,
      'id': 'err_$correlationId',
      'type': HubMessageType.error,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'nodeId': kLocalPhoneNodeId,
      'correlationId': correlationId,
      'payload': <String, Object?>{'code': code, 'message': message},
    });
  }

  void emitDelta({
    required String sessionId,
    required int seq,
    required List<Map<String, Object?>> ops,
  }) {
    emit(<String, Object?>{
      'version': 1,
      'id': 'delta_${sessionId}_$seq',
      'type': HubMessageType.sessionDelta,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'nodeId': kLocalPhoneNodeId,
      'payload': <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'seq': seq,
        'ops': ops,
      },
    });
  }

  void emitSnapshot({
    required String sessionId,
    required int seq,
    String status = 'idle',
    String title = 'Local Session',
    String agentId = 'demo-acp',
    List<Map<String, Object?>> entries = const <Map<String, Object?>>[],
    Map<String, Object?> extraPayload = const <String, Object?>{},
  }) {
    emit(<String, Object?>{
      'version': 1,
      'id': 'snap_${sessionId}_$seq',
      'type': HubMessageType.sessionSnapshot,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'nodeId': kLocalPhoneNodeId,
      'payload': <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'seq': seq,
        'header': <String, Object?>{
          'id': sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': title,
          'agentId': agentId,
          'status': status,
        },
        'entries': entries,
        ...extraPayload,
      },
    });
  }

  void dispose() {
    service.dispose();
    unawaited(_events.close());
  }
}
