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
    this.language = '',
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

/// Collapses runaway autoregressive STT repetition loops (e.g. a phrase
/// repeated many times consecutively at the tail of a transcript) down to a
/// single occurrence while preserving normal speech, single-character laughter
/// (`哈哈哈哈`), short 2-char laughter (`hahahaha`), and 3x emphasis
/// (`一直一直一直`).
String sanitizeSttRepetitionCollapse(String text) {
  if (text.length < 8) return text;
  final runes = text.runes.toList(growable: false);
  final n = runes.length;
  if (n < 8) return text;

  const maxUnitLen = 32;
  const maxSepGap = 3;

  final out = StringBuffer();
  var changed = false;
  var i = 0;

  while (i < n) {
    if (_isSttSeparator(runes[i])) {
      out.writeCharCode(runes[i]);
      i++;
      continue;
    }

    var collapsed = false;
    final maxCandidate = min(maxUnitLen, (n - i) ~/ 2);
    for (var unitLen = 2; unitLen <= maxCandidate; unitLen++) {
      final coreEnd = i + unitLen;
      if (_isSttSeparator(runes[coreEnd - 1])) continue;

      final stats = _inspectSttUnit(runes, i, coreEnd);
      if (stats.nonSepCount < 2 || stats.distinctNonSepCount < 2) {
        continue;
      }

      var repeats = 1;
      var sawPunctuationSep = false;
      var lastCompleteEnd = coreEnd;
      var cursor = coreEnd;

      while (cursor < n) {
        final sepStart = cursor;
        var hasPunct = false;
        while (cursor < n && _isSttSeparator(runes[cursor])) {
          if (!_isSttWhitespace(runes[cursor])) {
            hasPunct = true;
          }
          cursor++;
        }
        if (cursor - sepStart > maxSepGap) break;
        if (cursor + unitLen > n) break;
        if (!_runesEqualFoldAscii(runes, i, cursor, unitLen)) break;

        repeats++;
        if (hasPunct) {
          sawPunctuationSep = true;
        }
        cursor += unitLen;
        lastCompleteEnd = cursor;
      }

      final minRepeats =
          (stats.nonWhitespaceCount <= 2 && !sawPunctuationSep) ? 5 : 4;
      if (repeats < minRepeats) continue;

      // Collapse the runaway repetition down to one occurrence of the unit.
      for (var k = i; k < coreEnd; k++) {
        out.writeCharCode(runes[k]);
      }
      changed = true;
      collapsed = true;

      // Also consume trailing separators and any truncated partial prefix of
      // the repeating unit at the very end of the transcript.
      var nextIndex = lastCompleteEnd;
      var tailStart = lastCompleteEnd;
      while (tailStart < n && _isSttSeparator(runes[tailStart])) {
        tailStart++;
      }
      if (tailStart == n) {
        nextIndex = n;
      } else if (tailStart - lastCompleteEnd <= maxSepGap) {
        var tailEnd = n;
        while (tailEnd > tailStart && _isSttSeparator(runes[tailEnd - 1])) {
          tailEnd--;
        }
        final tailLen = tailEnd - tailStart;
        if (tailLen > 0 &&
            tailLen < unitLen &&
            _runesEqualFoldAscii(runes, i, tailStart, tailLen)) {
          nextIndex = n;
        }
      }

      i = nextIndex;
      break;
    }

    if (!collapsed) {
      out.writeCharCode(runes[i]);
      i++;
    }
  }

  return changed ? out.toString() : text;
}

({int nonWhitespaceCount, int nonSepCount, int distinctNonSepCount})
_inspectSttUnit(List<int> runes, int start, int end) {
  var nonWhitespace = 0;
  var nonSep = 0;
  var firstNonSep = -1;
  var distinctCount = 0;

  for (var idx = start; idx < end; idx++) {
    final cp = runes[idx];
    if (!_isSttWhitespace(cp)) {
      nonWhitespace++;
    }
    if (!_isSttSeparator(cp)) {
      nonSep++;
      final folded = _foldAsciiLower(cp);
      if (firstNonSep == -1) {
        firstNonSep = folded;
        distinctCount = 1;
      } else if (distinctCount == 1 && folded != firstNonSep) {
        distinctCount = 2;
      }
    }
  }

  return (
    nonWhitespaceCount: nonWhitespace,
    nonSepCount: nonSep,
    distinctNonSepCount: distinctCount,
  );
}

bool _runesEqualFoldAscii(List<int> runes, int a, int b, int len) {
  for (var k = 0; k < len; k++) {
    if (_foldAsciiLower(runes[a + k]) != _foldAsciiLower(runes[b + k])) {
      return false;
    }
  }
  return true;
}

int _foldAsciiLower(int cp) => (cp >= 0x41 && cp <= 0x5A) ? cp + 0x20 : cp;

bool _isSttWhitespace(int cp) =>
    cp == 0x20 || cp == 0x09 || cp == 0x0A || cp == 0x0D || cp == 0x3000;

bool _isSttSeparator(int cp) {
  if (_isSttWhitespace(cp)) return true;
  return switch (cp) {
    0x2C || // ,
    0x2E || // .
    0x3B || // ;
    0x3A || // :
    0x21 || // !
    0x3F || // ?
    0x2D || // -
    0x00B7 || // ·
    0x2014 || // —
    0x3001 || // 、
    0x3002 || // 。
    0xFF01 || // ！
    0xFF0C || // ，
    0xFF1A || // ：
    0xFF1B || // ；
    0xFF1F => true, // ？
    _ => false,
  };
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
        final transcript = sanitizeSttRepetitionCollapse(
          ((event['transcript'] as String?) ?? '').trim(),
        );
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
    final cleanLanguage = config.language.trim();
    final cleanCorpus = config.corpusText.trim();
    final transcription = <String, Object?>{
      if (cleanLanguage.isNotEmpty) 'language': cleanLanguage,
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
    final cleanLanguage = config.language.trim();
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
            if (cleanLanguage.isNotEmpty)
              'language_hints': <String>[cleanLanguage, 'en'],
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
