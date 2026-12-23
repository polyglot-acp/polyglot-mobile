import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'pda_voice_models.dart';

/// Immutable live transcription update emitted by [PdaVoiceSttSession].
///
/// Renders anti-flicker captions cleanly: [confirmedText] is solid committed
/// text while [interimStash] is the live mutable tail currently being revised.
@immutable
final class PdaVoiceSttUpdate {
  const PdaVoiceSttUpdate({
    this.confirmedText = '',
    this.interimStash = '',
    this.isFinal = false,
    this.connected = false,
    this.error,
  });

  final String confirmedText;
  final String interimStash;
  final bool isFinal;
  final bool connected;
  final String? error;

  String get combinedText {
    final c = confirmedText.trim();
    final s = interimStash.trim();
    if (c.isEmpty) return s;
    if (s.isEmpty) return c;
    return '$c$s';
  }
}

/// Abstract WebSocket connection seam so unit tests can run deterministic
/// protocol verification without opening live network sockets.
abstract interface class PdaVoiceWebSocket {
  Stream<Object?> get stream;
  void add(Object data);
  Future<void> close([int? code, String? reason]);
}

final class _IoVoiceWebSocket implements PdaVoiceWebSocket {
  _IoVoiceWebSocket(this._socket);
  final WebSocket _socket;

  @override
  Stream<Object?> get stream => _socket;

  @override
  void add(Object data) => _socket.add(data);

  @override
  Future<void> close([int? code, String? reason]) => _socket.close(code, reason);
}

typedef VoiceWebSocketConnector =
    Future<PdaVoiceWebSocket> Function(
      String url, {
      Map<String, Object?>? headers,
    });

/// BYOK DashScope streaming STT client (ADR 0013).
///
/// Supports:
/// - `qwen3-asr-flash-realtime` via OpenAI-compatible Realtime WebSocket
///   (`wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime`)
///   with manual push-to-talk commit (`turn_detection: null`), `corpus.text`
///   technical biasing (auto-retrying without `corpus` if rejected), and
///   anti-flicker `text` + `stash` live updates.
/// - `paraformer-realtime-v2` via DashScope inference WebSocket
///   (`wss://dashscope.aliyuncs.com/api-ws/v1/inference/`).
final class PdaVoiceSttSession {
  PdaVoiceSttSession({
    required this.apiKey,
    this.model = kVoiceSttModelQwen3AsrFlash,
    this.language = 'zh',
    this.corpusText = '',
    this.commitTimeout = const Duration(milliseconds: 2500),
    VoiceWebSocketConnector? webSocketConnector,
  }) : _connector = webSocketConnector ?? _defaultConnect;

  static const String qwenRealtimeBaseUrl =
      'wss://dashscope.aliyuncs.com/api-ws/v1/realtime';
  static const String paraformerInferenceUrl =
      'wss://dashscope.aliyuncs.com/api-ws/v1/inference/';

  final String apiKey;
  final String model;
  final String language;
  final String corpusText;
  final Duration commitTimeout;
  final VoiceWebSocketConnector _connector;

  final StreamController<PdaVoiceSttUpdate> _updates =
      StreamController<PdaVoiceSttUpdate>.broadcast();
  final List<Uint8List> _pendingAudioBeforeReady = <Uint8List>[];

  PdaVoiceWebSocket? _socket;
  StreamSubscription<Object?>? _socketSub;
  Completer<String>? _commitCompleter;
  String _confirmedText = '';
  String _interimStash = '';
  String _paraformerTaskId = '';
  bool _paraformerTaskStarted = false;
  bool _retriedWithoutCorpus = false;
  bool _sessionReady = false;
  bool _closed = false;
  int _eventSeq = 0;

  Stream<PdaVoiceSttUpdate> get updates => _updates.stream;
  String get confirmedText => _confirmedText;
  String get interimStash => _interimStash;
  bool get isParaformer => model.trim().toLowerCase().startsWith('paraformer');

  String get currentCombinedText {
    final c = _confirmedText.trim();
    final s = _interimStash.trim();
    if (c.isEmpty) return s;
    if (s.isEmpty) return c;
    return '$c$s';
  }

  static Future<PdaVoiceWebSocket> _defaultConnect(
    String url, {
    Map<String, Object?>? headers,
  }) async {
    // Ownership transfers to _IoVoiceWebSocket, which closes the socket in close().
    // ignore: close_sinks
    final ws = await WebSocket.connect(
      url,
      headers: headers,
    ).timeout(const Duration(seconds: 6));
    return _IoVoiceWebSocket(ws);
  }

  /// Connects to DashScope and sends the initial session/task configuration.
  Future<void> start() async {
    if (_closed) return;
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      _emit(error: 'Missing DashScope API key');
      return;
    }

    final effectiveModel = model.trim().isNotEmpty
        ? model.trim()
        : kVoiceSttModelQwen3AsrFlash;
    final url = isParaformer
        ? paraformerInferenceUrl
        : '$qwenRealtimeBaseUrl?model=${Uri.encodeQueryComponent(effectiveModel)}';
    final headers = <String, Object?>{
      'Authorization': 'Bearer $cleanKey',
      if (!isParaformer) 'OpenAI-Beta': 'realtime=v1',
    };

    try {
      final ws = await _connector(url, headers: headers);
      if (_closed) {
        await ws.close();
        return;
      }
      _socket = ws;
      _socketSub = ws.stream.listen(
        _handleIncomingMessage,
        onError: (Object err) {
          _emit(connected: false, error: 'STT stream error: $err');
          _completeCommitWithFallback();
        },
        onDone: () {
          _completeCommitWithFallback();
        },
      );

      if (isParaformer) {
        _sendParaformerRunTask(effectiveModel);
      } else {
        _sendQwenSessionUpdate(includeCorpus: corpusText.trim().isNotEmpty);
        _sessionReady = true;
        _flushPendingAudio();
      }
      _emit(connected: true);
    } catch (err) {
      _emit(connected: false, error: 'STT connect failed: $err');
    }
  }

  /// Pushes a 16 kHz mono PCM16 audio chunk into the active STT stream.
  void appendPcmChunk(Uint8List pcmBytes) {
    if (_closed || pcmBytes.isEmpty) return;
    if (_socket == null || !_sessionReady) {
      // Cap pre-connect buffer (~3s at 16 kHz PCM16 = ~96 KB).
      if (_pendingAudioBeforeReady.length < 30) {
        _pendingAudioBeforeReady.add(pcmBytes);
      }
      return;
    }
    _sendAudioFrame(pcmBytes);
  }

  /// Commits manual push-to-talk audio and awaits the finalized transcript up
  /// to [commitTimeout], always falling back cleanly to accumulated
  /// `confirmedText + interimStash` so sending is never blocked.
  Future<String> finishAndGetTranscript() async {
    if (_closed) return currentCombinedText;
    final ws = _socket;
    if (ws == null) {
      await close();
      return currentCombinedText;
    }

    _flushPendingAudio();
    final completer = Completer<String>();
    _commitCompleter = completer;

    try {
      if (isParaformer) {
        if (_paraformerTaskStarted) {
          ws.add(
            jsonEncode(<String, Object?>{
              'header': <String, Object?>{
                'action': 'finish-task',
                'task_id': _paraformerTaskId,
                'streaming': 'duplex',
              },
              'payload': <String, Object?>{'input': const <String, Object?>{}},
            }),
          );
        } else {
          _completeCommitWithFallback();
        }
      } else {
        ws.add(
          jsonEncode(<String, Object?>{
            'event_id': _nextEventId(),
            'type': 'input_audio_buffer.commit',
          }),
        );
      }
    } catch (_) {
      _completeCommitWithFallback();
    }

    String finalText;
    try {
      finalText = await completer.future.timeout(
        commitTimeout,
        onTimeout: () => currentCombinedText,
      );
    } catch (_) {
      finalText = currentCombinedText;
    }

    await close();
    return finalText.trim();
  }

  /// Immediately aborts and closes the STT session (used on swipe-to-cancel).
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pendingAudioBeforeReady.clear();
    _completeCommitWithFallback();
    await _socketSub?.cancel();
    _socketSub = null;
    final ws = _socket;
    _socket = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
    if (!_updates.isClosed) {
      await _updates.close();
    }
  }

  void _sendQwenSessionUpdate({required bool includeCorpus}) {
    final ws = _socket;
    if (ws == null || _closed) return;
    final cleanCorpus = corpusText.trim();
    final transcription = <String, Object?>{
      'language': language,
      if (includeCorpus && cleanCorpus.isNotEmpty)
        'corpus': <String, Object?>{'text': cleanCorpus},
    };
    ws.add(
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

  void _sendParaformerRunTask(String effectiveModel) {
    final ws = _socket;
    if (ws == null || _closed) return;
    _paraformerTaskId =
        'voice_${DateTime.now().microsecondsSinceEpoch}_${++_eventSeq}';
    ws.add(
      jsonEncode(<String, Object?>{
        'header': <String, Object?>{
          'action': 'run-task',
          'task_id': _paraformerTaskId,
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
            'language_hints': <String>[language, 'en'],
          },
          'input': const <String, Object?>{},
        },
      }),
    );
  }

  void _flushPendingAudio() {
    if (_socket == null || !_sessionReady || _pendingAudioBeforeReady.isEmpty) {
      return;
    }
    final buffered = List<Uint8List>.of(_pendingAudioBeforeReady);
    _pendingAudioBeforeReady.clear();
    for (final chunk in buffered) {
      _sendAudioFrame(chunk);
    }
  }

  void _sendAudioFrame(Uint8List pcmBytes) {
    final ws = _socket;
    if (ws == null || _closed) return;
    try {
      if (isParaformer) {
        ws.add(pcmBytes);
      } else {
        ws.add(
          jsonEncode(<String, Object?>{
            'event_id': _nextEventId(),
            'type': 'input_audio_buffer.append',
            'audio': base64Encode(pcmBytes),
          }),
        );
      }
    } catch (err) {
      _emit(connected: false, error: 'Failed sending audio frame: $err');
    }
  }

  void _handleIncomingMessage(Object? raw) {
    if (_closed || raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<Object?, Object?>) return;
    final map = decoded.map((k, v) => MapEntry(k.toString(), v));

    if (isParaformer) {
      _handleParaformerEvent(map);
    } else {
      _handleQwenRealtimeEvent(map);
    }
  }

  void _handleQwenRealtimeEvent(Map<String, Object?> event) {
    final type = (event['type'] as String?)?.trim() ?? '';
    switch (type) {
      case 'conversation.item.input_audio_transcription.text':
        final nextText = (event['text'] as String?) ?? '';
        final nextStash = (event['stash'] as String?) ?? '';
        _confirmedText = nextText;
        _interimStash = nextStash;
        _emit(connected: true);
      case 'conversation.item.input_audio_transcription.delta':
        final delta = (event['delta'] as String?) ?? '';
        if (delta.isNotEmpty) {
          _interimStash = '$_interimStash$delta';
          _emit(connected: true);
        }
      case 'conversation.item.input_audio_transcription.completed':
        final transcript = ((event['transcript'] as String?) ?? '').trim();
        if (transcript.isNotEmpty) {
          _confirmedText = transcript;
          _interimStash = '';
        } else {
          _confirmedText = currentCombinedText;
          _interimStash = '';
        }
        _emit(connected: true, isFinal: true);
        _completeCommitWith(_confirmedText);
      case 'error':
        final errObj = event['error'];
        final errMessage = errObj is Map
            ? (errObj['message']?.toString() ?? errObj.toString())
            : (event['message']?.toString() ?? 'Realtime STT error');
        final lower = errMessage.toLowerCase();
        if (!_retriedWithoutCorpus &&
            corpusText.trim().isNotEmpty &&
            (lower.contains('corpus') || lower.contains('invalid_parameter'))) {
          _retriedWithoutCorpus = true;
          _sendQwenSessionUpdate(includeCorpus: false);
          return;
        }
        _emit(connected: true, error: errMessage);
      default:
        break;
    }
  }

  void _handleParaformerEvent(Map<String, Object?> event) {
    final headerRaw = event['header'];
    final header = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final eventName = (header['event'] as String?)?.trim() ?? '';
    switch (eventName) {
      case 'task-started':
        _paraformerTaskStarted = true;
        _sessionReady = true;
        _flushPendingAudio();
        _emit(connected: true);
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
                _confirmedText = '$_confirmedText$text';
                _interimStash = '';
              } else {
                _interimStash = text;
              }
              _emit(connected: true);
            }
          }
        }
      case 'task-finished':
        _confirmedText = currentCombinedText;
        _interimStash = '';
        _emit(connected: true, isFinal: true);
        _completeCommitWith(_confirmedText);
      case 'task-failed':
        final msg = (header['error_message'] as String?) ?? 'Paraformer error';
        _emit(connected: false, error: msg);
        _completeCommitWithFallback();
      default:
        break;
    }
  }

  void _completeCommitWith(String transcript) {
    final completer = _commitCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(transcript.trim());
    }
  }

  void _completeCommitWithFallback() {
    _completeCommitWith(currentCombinedText);
  }

  void _emit({
    bool connected = false,
    bool isFinal = false,
    String? error,
  }) {
    if (_updates.isClosed) return;
    _updates.add(
      PdaVoiceSttUpdate(
        confirmedText: _confirmedText,
        interimStash: _interimStash,
        isFinal: isFinal,
        connected: connected,
        error: error,
      ),
    );
  }

  String _nextEventId() =>
      'evt_${DateTime.now().microsecondsSinceEpoch}_${++_eventSeq}';
}
