import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'pda_voice_models.dart';

/// Model descriptor exposed by a [VoiceSttProvider] for UI selection.
@immutable
final class VoiceSttModelOption {
  const VoiceSttModelOption({
    required this.id,
    required this.label,
    this.isDefault = false,
  });

  final String id;
  final String label;
  final bool isDefault;
}

/// Immutable per-session configuration passed to a [VoiceSttProvider].
@immutable
final class VoiceSttEndpointConfig {
  const VoiceSttEndpointConfig({
    required this.providerId,
    required this.model,
    required this.apiKey,
    this.language = 'zh',
    this.corpusText = '',
    this.customEndpointUrl = '',
    this.commitTimeout = const Duration(milliseconds: 2500),
    this.handshakeFallbackTimeout = const Duration(milliseconds: 600),
  });

  final String providerId;
  final String model;
  final String apiKey;
  final String language;
  final String corpusText;
  final String customEndpointUrl;
  final Duration commitTimeout;
  final Duration handshakeFallbackTimeout;
}

/// Validates an optional custom STT WebSocket endpoint URL.
///
/// Returns `null` when [raw] is empty/whitespace (meaning "use provider
/// default"), or a normalized `wss://` [Uri]. Throws [FormatException] when
/// non-empty and not a valid `wss://` URI with a non-empty host.
Uri? validateVoiceSttCustomEndpoint(String raw) {
  final clean = raw.trim();
  if (clean.isEmpty) return null;
  final uri = Uri.tryParse(clean);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'wss' ||
      uri.host.trim().isEmpty) {
    throw const FormatException(
      'Custom STT endpoint must be a valid wss:// URL.',
    );
  }
  return uri;
}

/// Host callbacks exposed by [PdaVoiceSttSession] to protocol adapters so each
/// [VoiceSttProvider] stays completely decoupled from WebSocket lifecycle and
/// StreamController plumbing.
abstract interface class VoiceSttSessionHost {
  String get confirmedText;
  String get interimStash;
  String get currentCombinedText;

  void sendText(String payload);
  void sendBinary(Uint8List payload);
  void markReady();
  void updateTranscript({
    required String confirmedText,
    required String interimStash,
    bool isFinal = false,
  });
  void reportError(String message, {bool connected = true, bool fatal = false});
  void completeCommit(String transcript);
  void completeCommitWithFallback();
}

/// Per-session wire-protocol adapter instantiated by a [VoiceSttProvider].
abstract interface class VoiceSttProtocolAdapter {
  Uri buildWebSocketUri(VoiceSttEndpointConfig config);
  Map<String, Object?> buildHeaders(VoiceSttEndpointConfig config);
  void onConnected(VoiceSttSessionHost host);
  void onAudioChunk(VoiceSttSessionHost host, Uint8List pcmBytes);
  void onCommit(VoiceSttSessionHost host);
  void onIncomingMessage(VoiceSttSessionHost host, Object? raw);
  void dispose();
}

/// Pluggable BYOK streaming STT provider contract (ADR 0013).
///
/// Future providers (e.g. Volcengine/Doubao, OpenAI Realtime, self-hosted
/// gateways) implement this interface and register with
/// [VoiceSttProviderRegistry] with zero changes to `PdaControllerVoice` or UI.
abstract interface class VoiceSttProvider {
  String get id;
  String get displayName;
  String get defaultEndpointHint;
  List<VoiceSttModelOption> get models;
  String get defaultModel;

  VoiceSttProtocolAdapter createAdapter(VoiceSttEndpointConfig config);
}

/// Registry of available BYOK streaming STT providers.
final class VoiceSttProviderRegistry {
  VoiceSttProviderRegistry({List<VoiceSttProvider>? providers}) {
    final initial =
        providers ?? <VoiceSttProvider>[const DashScopeVoiceSttProvider()];
    for (final provider in initial) {
      register(provider);
    }
  }

  /// Global default registry pre-populated with DashScope Realtime as
  /// Provider #1.
  static final VoiceSttProviderRegistry instance = VoiceSttProviderRegistry();

  final Map<String, VoiceSttProvider> _providers = <String, VoiceSttProvider>{};

  List<VoiceSttProvider> get allProviders =>
      List<VoiceSttProvider>.unmodifiable(_providers.values);

  void register(VoiceSttProvider provider) {
    final cleanId = provider.id.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError('VoiceSttProvider.id must not be empty');
    }
    _providers[cleanId] = provider;
  }

  VoiceSttProvider? byId(String id) => _providers[id.trim()];

  VoiceSttProvider resolveOrDefault(String id) {
    final exact = byId(id);
    if (exact != null) return exact;
    if (_providers.isNotEmpty) return _providers.values.first;
    return const DashScopeVoiceSttProvider();
  }
}

/// Provider #1: Alibaba Cloud DashScope Realtime STT (`qwen3-asr-flash-realtime`
/// and optional `paraformer-realtime-v2`), supporting optional workspace-
/// dedicated `wss://` custom endpoints.
final class DashScopeVoiceSttProvider implements VoiceSttProvider {
  const DashScopeVoiceSttProvider();

  static const String qwenRealtimeBaseUrl =
      'wss://dashscope.aliyuncs.com/api-ws/v1/realtime';
  static const String paraformerInferenceUrl =
      'wss://dashscope.aliyuncs.com/api-ws/v1/inference/';

  @override
  String get id => kVoiceSttProviderDashScope;

  @override
  String get displayName => 'DashScope Realtime';

  @override
  String get defaultEndpointHint => 'dashscope.aliyuncs.com (default)';

  @override
  List<VoiceSttModelOption> get models => const <VoiceSttModelOption>[
    VoiceSttModelOption(
      id: kVoiceSttModelQwen3AsrFlash,
      label: 'Qwen3 ASR Flash',
      isDefault: true,
    ),
    VoiceSttModelOption(
      id: kVoiceSttModelParaformerV2,
      label: 'Paraformer v2',
    ),
  ];

  @override
  String get defaultModel => kVoiceSttModelQwen3AsrFlash;

  @override
  VoiceSttProtocolAdapter createAdapter(VoiceSttEndpointConfig config) {
    final effectiveModel = config.model.trim().isNotEmpty
        ? config.model.trim()
        : defaultModel;
    if (effectiveModel.toLowerCase().startsWith('paraformer')) {
      return _DashScopeParaformerAdapter(
        config: config,
        effectiveModel: effectiveModel,
      );
    }
    return _DashScopeQwenRealtimeAdapter(
      config: config,
      effectiveModel: effectiveModel,
    );
  }
}

final class _DashScopeQwenRealtimeAdapter implements VoiceSttProtocolAdapter {
  _DashScopeQwenRealtimeAdapter({
    required this.config,
    required this.effectiveModel,
  });

  final VoiceSttEndpointConfig config;
  final String effectiveModel;

  Timer? _handshakeFallbackTimer;
  bool _ready = false;
  bool _retriedWithoutCorpus = false;
  int _eventSeq = 0;

  @override
  Uri buildWebSocketUri(VoiceSttEndpointConfig config) {
    final custom = validateVoiceSttCustomEndpoint(config.customEndpointUrl);
    final base = custom ?? Uri.parse(DashScopeVoiceSttProvider.qwenRealtimeBaseUrl);
    if (base.queryParameters.containsKey('model')) {
      return base;
    }
    final nextQuery = Map<String, String>.from(base.queryParameters)
      ..['model'] = effectiveModel;
    return base.replace(queryParameters: nextQuery);
  }

  @override
  Map<String, Object?> buildHeaders(VoiceSttEndpointConfig config) =>
      <String, Object?>{
        'Authorization': 'Bearer ${config.apiKey.trim()}',
        'OpenAI-Beta': 'realtime=v1',
      };

  @override
  void onConnected(VoiceSttSessionHost host) {
    _sendSessionUpdate(host, includeCorpus: config.corpusText.trim().isNotEmpty);
    _armHandshakeFallbackTimer(host);
  }

  @override
  void onAudioChunk(VoiceSttSessionHost host, Uint8List pcmBytes) {
    host.sendText(
      jsonEncode(<String, Object?>{
        'event_id': _nextEventId(),
        'type': 'input_audio_buffer.append',
        'audio': base64Encode(pcmBytes),
      }),
    );
  }

  @override
  void onCommit(VoiceSttSessionHost host) {
    _handshakeFallbackTimer?.cancel();
    _handshakeFallbackTimer = null;
    if (!_ready) {
      _ready = true;
      host.markReady();
    }
    host.sendText(
      jsonEncode(<String, Object?>{
        'event_id': _nextEventId(),
        'type': 'input_audio_buffer.commit',
      }),
    );
  }

  @override
  void onIncomingMessage(VoiceSttSessionHost host, Object? raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<Object?, Object?>) return;
    final event = decoded.map((k, v) => MapEntry(k.toString(), v));
    final type = (event['type'] as String?)?.trim() ?? '';

    switch (type) {
      case 'session.created':
        // Wait briefly for session.updated so our turn_detection: null and
        // corpus settings take effect before buffered PCM is flushed.
        break;
      case 'session.updated':
        _markSessionReady(host);
      case 'conversation.item.input_audio_transcription.text':
        _markSessionReady(host);
        host.updateTranscript(
          confirmedText: (event['text'] as String?) ?? '',
          interimStash: (event['stash'] as String?) ?? '',
        );
      case 'conversation.item.input_audio_transcription.delta':
        _markSessionReady(host);
        final delta = (event['delta'] as String?) ?? '';
        if (delta.isNotEmpty) {
          host.updateTranscript(
            confirmedText: host.confirmedText,
            interimStash: '${host.interimStash}$delta',
          );
        }
      case 'conversation.item.input_audio_transcription.completed':
        final transcript = ((event['transcript'] as String?) ?? '').trim();
        final resolved = transcript.isNotEmpty
            ? transcript
            : host.currentCombinedText;
        host.updateTranscript(
          confirmedText: resolved,
          interimStash: '',
          isFinal: true,
        );
        host.completeCommit(resolved);
      case 'error':
        final errObj = event['error'];
        final errMessage = errObj is Map
            ? (errObj['message']?.toString() ?? errObj.toString())
            : (event['message']?.toString() ?? 'Realtime STT error');
        final lower = errMessage.toLowerCase();
        if (!_retriedWithoutCorpus &&
            config.corpusText.trim().isNotEmpty &&
            (lower.contains('corpus') || lower.contains('invalid_parameter'))) {
          _retriedWithoutCorpus = true;
          _sendSessionUpdate(host, includeCorpus: false);
          _armHandshakeFallbackTimer(host);
          return;
        }
        host.reportError(errMessage);
      default:
        break;
    }
  }

  void _armHandshakeFallbackTimer(VoiceSttSessionHost host) {
    _handshakeFallbackTimer?.cancel();
    if (_ready) return;
    _handshakeFallbackTimer = Timer(config.handshakeFallbackTimeout, () {
      _markSessionReady(host);
    });
  }

  void _markSessionReady(VoiceSttSessionHost host) {
    if (_ready) return;
    _ready = true;
    _handshakeFallbackTimer?.cancel();
    _handshakeFallbackTimer = null;
    host.markReady();
  }

  void _sendSessionUpdate(
    VoiceSttSessionHost host, {
    required bool includeCorpus,
  }) {
    final cleanCorpus = config.corpusText.trim();
    final transcription = <String, Object?>{
      'language': config.language,
      if (includeCorpus && cleanCorpus.isNotEmpty)
        'corpus': <String, Object?>{'text': cleanCorpus},
    };
    host.sendText(
      jsonEncode(<String, Object?>{
        'event_id': _nextEventId(),
        'type': 'session.update',
        'session': <String, Object?>{
          'modalities': const <String>['text'],
          'input_audio_format': 'pcm',
          'sample_rate': 16000,
          'input_audio_transcription': transcription,
          'turn_detection': null,
        },
      }),
    );
  }

  String _nextEventId() =>
      'evt_${DateTime.now().microsecondsSinceEpoch}_${++_eventSeq}';

  @override
  void dispose() {
    _handshakeFallbackTimer?.cancel();
    _handshakeFallbackTimer = null;
  }
}

final class _DashScopeParaformerAdapter implements VoiceSttProtocolAdapter {
  _DashScopeParaformerAdapter({
    required this.config,
    required this.effectiveModel,
  });

  final VoiceSttEndpointConfig config;
  final String effectiveModel;

  String _taskId = '';
  bool _taskStarted = false;

  /// Generates a strict 32-character lowercase hex UUID matching DashScope's
  /// `task_id` gateway constraint (`^[0-9a-f]{32}$`).
  static String generateHexTaskId([Random? rng]) {
    final random = rng ?? Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buf.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  @override
  Uri buildWebSocketUri(VoiceSttEndpointConfig config) {
    final custom = validateVoiceSttCustomEndpoint(config.customEndpointUrl);
    return custom ?? Uri.parse(DashScopeVoiceSttProvider.paraformerInferenceUrl);
  }

  @override
  Map<String, Object?> buildHeaders(VoiceSttEndpointConfig config) =>
      <String, Object?>{
        'Authorization': 'Bearer ${config.apiKey.trim()}',
      };

  @override
  void onConnected(VoiceSttSessionHost host) {
    _taskId = generateHexTaskId();
    host.sendText(
      jsonEncode(<String, Object?>{
        'header': <String, Object?>{
          'action': 'run-task',
          'task_id': _taskId,
          'streaming': 'duplex',
        },
        'payload': <String, Object?>{
          'task_group': 'audio',
          'task': 'asr',
          'function': 'recognition',
          'model': effectiveModel,
          'parameters': <String, Object?>{
            'format': 'pcm',
            'sample_rate': 16000,
            'language_hints': <String>[config.language, 'en'],
          },
          'input': const <String, Object?>{},
        },
      }),
    );
  }

  @override
  void onAudioChunk(VoiceSttSessionHost host, Uint8List pcmBytes) {
    host.sendBinary(pcmBytes);
  }

  @override
  void onCommit(VoiceSttSessionHost host) {
    if (_taskStarted) {
      host.sendText(
        jsonEncode(<String, Object?>{
          'header': <String, Object?>{
            'action': 'finish-task',
            'task_id': _taskId,
            'streaming': 'duplex',
          },
          'payload': <String, Object?>{'input': const <String, Object?>{}},
        }),
      );
    } else {
      host.completeCommitWithFallback();
    }
  }

  @override
  void onIncomingMessage(VoiceSttSessionHost host, Object? raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<Object?, Object?>) return;
    final event = decoded.map((k, v) => MapEntry(k.toString(), v));
    final headerRaw = event['header'];
    final header = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final eventName = (header['event'] as String?)?.trim() ?? '';

    switch (eventName) {
      case 'task-started':
        _taskStarted = true;
        host.markReady();
      case 'result-generated':
        final payload = event['payload'];
        if (payload is Map) {
          final output = payload['output'];
          if (output is Map) {
            final sentence = output['sentence'];
            if (sentence is Map) {
              final text = (sentence['text'] as String?) ?? '';
              final sentenceEnd = sentence['sentence_end'] == true;
              if (sentenceEnd) {
                host.updateTranscript(
                  confirmedText: '${host.confirmedText}$text',
                  interimStash: '',
                );
              } else {
                host.updateTranscript(
                  confirmedText: host.confirmedText,
                  interimStash: text,
                );
              }
            }
          }
        }
      case 'task-finished':
        final resolved = host.currentCombinedText;
        host.updateTranscript(
          confirmedText: resolved,
          interimStash: '',
          isFinal: true,
        );
        host.completeCommit(resolved);
      case 'task-failed':
        final msg = (header['error_message'] as String?) ?? 'Paraformer error';
        host.reportError(msg, connected: false, fatal: true);
      default:
        break;
    }
  }

  @override
  void dispose() {}
}
