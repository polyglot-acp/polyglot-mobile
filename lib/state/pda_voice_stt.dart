import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'pda_voice_models.dart';
import 'pda_voice_stt_provider.dart';

export 'pda_voice_stt_provider.dart';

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
    if (c.isEmpty) return sanitizeSttRepetitionCollapse(s);
    if (s.isEmpty) return sanitizeSttRepetitionCollapse(c);
    return sanitizeSttRepetitionCollapse('$c$s');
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

/// Provider-agnostic BYOK streaming STT session runner (ADR 0013).
///
/// Resolves its wire-protocol adapter from [VoiceSttProviderRegistry] (default:
/// [DashScopeVoiceSttProvider]) and buffers PCM16 audio frames cleanly until
/// the adapter signals readiness (`session.updated` / `task-started`).
final class PdaVoiceSttSession implements VoiceSttSessionHost {
  PdaVoiceSttSession({
    required this.apiKey,
    this.providerId = kVoiceSttProviderDashScope,
    this.model = kVoiceSttModelQwen3AsrFlash,
    this.language = '',
    this.corpusText = '',
    this.customEndpointUrl = '',
    this.commitTimeout = const Duration(milliseconds: 2500),
    this.handshakeFallbackTimeout = const Duration(milliseconds: 600),
    VoiceSttProviderRegistry? registry,
    VoiceWebSocketConnector? webSocketConnector,
  }) : _registry = registry ?? VoiceSttProviderRegistry.instance,
       _connector = webSocketConnector ?? _defaultConnect;

  static const String qwenRealtimeBaseUrl =
      DashScopeVoiceSttProvider.qwenRealtimeBaseUrl;
  static const String paraformerInferenceUrl =
      DashScopeVoiceSttProvider.paraformerInferenceUrl;

  final String apiKey;
  final String providerId;
  final String model;
  final String language;
  final String corpusText;
  final String customEndpointUrl;
  final Duration commitTimeout;
  final Duration handshakeFallbackTimeout;
  final VoiceSttProviderRegistry _registry;
  final VoiceWebSocketConnector _connector;

  final StreamController<PdaVoiceSttUpdate> _updates =
      StreamController<PdaVoiceSttUpdate>.broadcast();
  final List<Uint8List> _pendingAudioBeforeReady = <Uint8List>[];

  VoiceSttProtocolAdapter? _adapter;
  PdaVoiceWebSocket? _socket;
  StreamSubscription<Object?>? _socketSub;
  Completer<String>? _commitCompleter;
  String _confirmedText = '';
  String _interimStash = '';
  bool _sessionReady = false;
  bool _closed = false;

  Stream<PdaVoiceSttUpdate> get updates => _updates.stream;
  bool get isReady => _sessionReady;

  @override
  String get confirmedText => _confirmedText;

  @override
  String get interimStash => _interimStash;

  @override
  String get currentCombinedText {
    final c = _confirmedText.trim();
    final s = _interimStash.trim();
    if (c.isEmpty) return sanitizeSttRepetitionCollapse(s);
    if (s.isEmpty) return sanitizeSttRepetitionCollapse(c);
    return sanitizeSttRepetitionCollapse('$c$s');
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

  VoiceSttEndpointConfig _buildConfig(VoiceSttProvider provider) =>
      VoiceSttEndpointConfig(
        providerId: provider.id,
        model: model.trim().isNotEmpty ? model.trim() : provider.defaultModel,
        apiKey: apiKey.trim(),
        language: language,
        corpusText: corpusText,
        customEndpointUrl: customEndpointUrl.trim(),
        commitTimeout: commitTimeout,
        handshakeFallbackTimeout: handshakeFallbackTimeout,
      );

  /// Connects via the resolved [VoiceSttProvider] and runs its initial
  /// session/task handshake.
  Future<void> start() async {
    if (_closed) return;
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      _emit(error: 'Missing STT API key');
      return;
    }

    final provider = _registry.resolveOrDefault(providerId);
    final config = _buildConfig(provider);
    final adapter = provider.createAdapter(config);
    _adapter = adapter;

    final Uri uri;
    final Map<String, Object?> headers;
    try {
      uri = adapter.buildWebSocketUri(config);
      headers = adapter.buildHeaders(config);
    } catch (err) {
      _emit(connected: false, error: 'Invalid STT endpoint: $err');
      return;
    }

    try {
      final ws = await _connector(uri.toString(), headers: headers);
      if (_closed) {
        await ws.close();
        return;
      }
      _socket = ws;
      _socketSub = ws.stream.listen(
        (raw) {
          if (_closed) return;
          _adapter?.onIncomingMessage(this, raw);
        },
        onError: (Object err) {
          _emit(connected: false, error: 'STT stream error: $err');
          completeCommitWithFallback();
        },
        onDone: completeCommitWithFallback,
      );

      adapter.onConnected(this);
      _emit(connected: true);
    } catch (err) {
      _emit(connected: false, error: 'STT connect failed: $err');
    }
  }

  /// Pushes a 16 kHz mono PCM16 audio chunk into the active STT stream.
  void appendPcmChunk(Uint8List pcmBytes) {
    if (_closed || pcmBytes.isEmpty) return;
    if (_socket == null || !_sessionReady) {
      // Cap pre-ready buffer (~5s at 16 kHz PCM16 = ~160 KB).
      if (_pendingAudioBeforeReady.length < 50) {
        _pendingAudioBeforeReady.add(pcmBytes);
      }
      return;
    }
    _adapter?.onAudioChunk(this, pcmBytes);
  }

  /// Commits manual push-to-talk audio and awaits the finalized transcript up
  /// to [commitTimeout], always falling back cleanly to accumulated
  /// `confirmedText + interimStash` so sending is never blocked.
  Future<String> finishAndGetTranscript() async {
    if (_closed) return currentCombinedText;
    final ws = _socket;
    final adapter = _adapter;
    if (ws == null || adapter == null) {
      await close();
      return currentCombinedText;
    }

    final completer = Completer<String>();
    _commitCompleter = completer;

    try {
      adapter.onCommit(this);
    } catch (_) {
      completeCommitWithFallback();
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
    return sanitizeSttRepetitionCollapse(finalText.trim());
  }

  /// Immediately aborts and closes the STT session (used on swipe-to-cancel).
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pendingAudioBeforeReady.clear();
    _adapter?.dispose();
    _adapter = null;
    completeCommitWithFallback();
    final ws = _socket;
    _socket = null;
    final cancelFuture = _socketSub?.cancel();
    _socketSub = null;
    if (cancelFuture != null) {
      unawaited(cancelFuture.catchError((Object _) {}));
    }
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
    if (!_updates.isClosed) {
      await _updates.close();
    }
  }

  // ---------------------------------------------------------------------------
  // VoiceSttSessionHost implementation
  // ---------------------------------------------------------------------------

  @override
  void sendText(String payload) {
    final ws = _socket;
    if (ws == null || _closed) return;
    try {
      ws.add(payload);
    } catch (err) {
      _emit(connected: false, error: 'Failed sending STT message: $err');
    }
  }

  @override
  void sendBinary(Uint8List payload) {
    final ws = _socket;
    if (ws == null || _closed) return;
    try {
      ws.add(payload);
    } catch (err) {
      _emit(connected: false, error: 'Failed sending audio frame: $err');
    }
  }

  @override
  void markReady() {
    if (_closed) return;
    _sessionReady = true;
    _flushPendingAudio();
    _emit(connected: true);
  }

  @override
  void updateTranscript({
    required String confirmedText,
    required String interimStash,
    bool isFinal = false,
  }) {
    if (_closed) return;
    _confirmedText = sanitizeSttRepetitionCollapse(confirmedText);
    _interimStash = sanitizeSttRepetitionCollapse(interimStash);
    _emit(connected: true, isFinal: isFinal);
  }

  @override
  void reportError(
    String message, {
    bool connected = true,
    bool fatal = false,
  }) {
    if (_closed) return;
    _emit(connected: connected, error: message);
    if (fatal) {
      completeCommitWithFallback();
    }
  }

  @override
  void completeCommit(String transcript) {
    final completer = _commitCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(sanitizeSttRepetitionCollapse(transcript.trim()));
    }
  }

  @override
  void completeCommitWithFallback() {
    completeCommit(currentCombinedText);
  }

  void _flushPendingAudio() {
    if (_socket == null ||
        !_sessionReady ||
        _adapter == null ||
        _pendingAudioBeforeReady.isEmpty) {
      return;
    }
    final buffered = List<Uint8List>.of(_pendingAudioBeforeReady);
    _pendingAudioBeforeReady.clear();
    for (final chunk in buffered) {
      if (_closed) break;
      _adapter?.onAudioChunk(this, chunk);
    }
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
}
