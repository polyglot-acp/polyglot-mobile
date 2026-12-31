import 'package:polyglot_core/polyglot_core.dart';

import 'local_session_index.dart';
import 'local_session_record.dart';
import 'pda_session_mirror.dart';

typedef _AckedConfigOverride = ({
  String value,
  List<HubRemoteConfigOption>? mirrorOpts,
  String? baseValue,
});

/// Per-controller instance ack-to-delta read-your-own-writes LWW overlay for
/// ACP session `configOptions`.
///
/// Tracks `mirror.configOptions` list identity (`identical`) and per-key
/// monotonic write generations so unrelated streaming deltas never evict a
/// pending write while any authoritative snapshot / `config_options_replace`
/// or newer concurrent write supersedes it immediately.
final class PdaSessionConfigOverlay {
  PdaSessionConfigOverlay({
    required this._mirrors,
    required this._isLocalNode,
    required this._localSessionRecordFor,
    this._localSessionIndexEntryFor,
    required this._nodeById,
    required this._cachedConfigOptionsForAgent,
  });

  final PdaSessionMirrorStore _mirrors;
  final bool Function(String nodeId) _isLocalNode;
  final LocalSessionRecord? Function(String sessionId) _localSessionRecordFor;
  final LocalSessionIndexEntry? Function(String sessionId)?
  _localSessionIndexEntryFor;
  final HubNodeInfo? Function(String nodeId) _nodeById;
  final List<HubRemoteConfigOption> Function(String nodeId, String agentId)
  _cachedConfigOptionsForAgent;

  final Map<String, _AckedConfigOverride> _ackedOverrides =
      <String, _AckedConfigOverride>{};
  final Map<String, int> _writeGenerations = <String, int>{};

  static String _key(String nodeId, String sessionId, String configId) =>
      '$nodeId::$sessionId::$configId';

  void clearForSession(String nodeId, String sessionId) {
    final prefix = '${nodeId.trim()}::${sessionId.trim()}::';
    _ackedOverrides.removeWhere((k, _) => k.startsWith(prefix));
    _writeGenerations.removeWhere((k, _) => k.startsWith(prefix));
  }

  List<HubRemoteConfigOption> _rawSessionConfigOptions(
    String cleanNodeId,
    String cleanSessionId, {
    required RemoteSessionMirror? mirror,
  }) {
    if (mirror != null && mirror.configOptions.isNotEmpty) {
      return mirror.configOptions;
    }
    if (_isLocalNode(cleanNodeId)) {
      final rec = _localSessionRecordFor(cleanSessionId);
      if (rec != null && rec.configOptions.isNotEmpty) {
        return List<HubRemoteConfigOption>.unmodifiable(
          rec.configOptions.map(HubRemoteConfigOption.fromJson),
        );
      }
      final idxEntry = _localSessionIndexEntryFor?.call(cleanSessionId);
      if (idxEntry != null && idxEntry.configOptions.isNotEmpty) {
        return List<HubRemoteConfigOption>.unmodifiable(
          idxEntry.configOptions.map(HubRemoteConfigOption.fromJson),
        );
      }
    }

    var agentId = mirror?.header?.agentId.trim() ?? '';
    if (agentId.isEmpty && _isLocalNode(cleanNodeId)) {
      agentId =
          _localSessionRecordFor(cleanSessionId)?.agentId.trim() ??
          _localSessionIndexEntryFor?.call(cleanSessionId)?.agentId.trim() ??
          '';
    }
    if (agentId.isEmpty) {
      final node = _nodeById(cleanNodeId);
      if (node != null) {
        for (final s in node.sessions) {
          if (s.id == cleanSessionId) {
            agentId = s.agentId.trim();
            break;
          }
        }
      }
    }
    return agentId.isNotEmpty
        ? _cachedConfigOptionsForAgent(cleanNodeId, agentId)
        : const <HubRemoteConfigOption>[];
  }

  /// Returns the live or cached ACP `configOptions` for `(nodeId, sessionId)`
  /// without mutating external state (live mirror -> local session record ->
  /// agent cache), overlaying any still-valid ack-before-delta LWW write.
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    if (cleanNodeId.isEmpty || cleanSessionId.isEmpty) {
      return const <HubRemoteConfigOption>[];
    }

    final mirror = _mirrors.mirrorFor(cleanNodeId, cleanSessionId);
    final base = _rawSessionConfigOptions(
      cleanNodeId,
      cleanSessionId,
      mirror: mirror,
    );

    if (base.isEmpty || _ackedOverrides.isEmpty) return base;

    final liveMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    var patched = false;
    final out = List<HubRemoteConfigOption>.of(base);
    for (var i = 0; i < out.length; i++) {
      final opt = out[i];
      final key = _key(cleanNodeId, cleanSessionId, opt.id);
      final acked = _ackedOverrides[key];
      if (acked == null) continue;
      if (!identical(liveMirrorOpts, acked.mirrorOpts) ||
          acked.baseValue != opt.currentValue) {
        _ackedOverrides.remove(key);
        continue;
      }
      if (opt.currentValue != acked.value) {
        out[i] = HubRemoteConfigOption(
          id: opt.id,
          name: opt.name,
          category: opt.category,
          description: opt.description,
          currentValue: acked.value,
          options: opt.options,
        );
        patched = true;
      }
    }
    return patched ? List<HubRemoteConfigOption>.unmodifiable(out) : base;
  }

  /// Captures the pre-await mirror list identity and monotonic per-key write
  /// generation before dispatching a `session.config.set` RPC so late acks
  /// cannot overwrite newer concurrent writes or in-flight authoritative deltas.
  ({List<HubRemoteConfigOption>? mirrorOpts, int generation}) beginWrite({
    required String nodeId,
    required String sessionId,
    required String configId,
  }) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final preMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    final key = _key(nodeId, sessionId, configId);
    final nextGen = (_writeGenerations[key] ?? 0) + 1;
    _writeGenerations[key] = nextGen;
    return (mirrorOpts: preMirrorOpts, generation: nextGen);
  }

  void finishWrite({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
    required List<HubRemoteConfigOption>? preMirrorOpts,
    required int generation,
  }) {
    if (nodeId.isEmpty || sessionId.isEmpty || configId.isEmpty) return;
    final key = _key(nodeId, sessionId, configId);
    if (_writeGenerations[key] != generation) return;

    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final postMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    if (!identical(postMirrorOpts, preMirrorOpts)) {
      _ackedOverrides.remove(key);
      return;
    }

    final rawOpts = _rawSessionConfigOptions(nodeId, sessionId, mirror: mirror);
    String? baseVal;
    for (final opt in rawOpts) {
      if (opt.id == configId) {
        baseVal = opt.currentValue;
        break;
      }
    }
    if (baseVal == value) {
      _ackedOverrides.remove(key);
      return;
    }
    _ackedOverrides[key] = (
      value: value,
      mirrorOpts: postMirrorOpts,
      baseValue: baseVal,
    );
  }
}
