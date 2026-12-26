import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_stt.dart';

import 'support/async_test_helpers.dart';

final class _FakeVoiceWebSocket implements PdaVoiceWebSocket {
  final StreamController<Object?> incoming = StreamController<Object?>();
  final List<Object> sent = <Object>[];
  final TestSignal _sentSignal = TestSignal();
  bool closed = false;

  @override
  Stream<Object?> get stream => incoming.stream;

  @override
  void add(Object data) {
    sent.add(data);
    _sentSignal.emit();
  }

  Future<void> waitForSentCount(int count) => waitForListenable(
    _sentSignal,
    () => sent.length >= count,
    reason: 'Timed out waiting for $count WebSocket frames (got ${sent.length})',
  );

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    if (!incoming.isClosed) {
      await incoming.close();
    }
    _sentSignal.dispose();
  }

  List<Map<String, Object?>> get sentJsonMaps => sent
      .whereType<String>()
      .map((s) => (jsonDecode(s) as Map).map((k, v) => MapEntry(k.toString(), v)))
      .toList(growable: false);
}

final class _FakeCustomProvider implements VoiceSttProvider {
  const _FakeCustomProvider();

  @override
  String get id => 'custom_demo';

  @override
  String get displayName => 'Custom Demo STT';

  @override
  String get defaultEndpointHint => 'stt.example.com';

  @override
  List<VoiceSttModelOption> get models => const <VoiceSttModelOption>[
    VoiceSttModelOption(id: 'demo-v1', label: 'Demo v1', isDefault: true),
  ];

  @override
  String get defaultModel => 'demo-v1';

  @override
  VoiceSttProtocolAdapter createAdapter(VoiceSttEndpointConfig config) =>
      _FakeCustomAdapter();
}

final class _FakeCustomAdapter implements VoiceSttProtocolAdapter {
  @override
  Uri buildWebSocketUri(VoiceSttEndpointConfig config) {
    final custom = validateVoiceSttCustomEndpoint(config.customEndpointUrl);
    return custom ?? Uri.parse('wss://stt.example.com/v1/stream');
  }

  @override
  Map<String, Object?> buildHeaders(VoiceSttEndpointConfig config) =>
      <String, Object?>{'X-Api-Key': config.apiKey};

  @override
  void onConnected(VoiceSttSessionHost host) {
    host.sendText('{"op":"hello"}');
    host.markReady();
  }

  @override
  void onAudioChunk(VoiceSttSessionHost host, Uint8List pcmBytes) {
    host.sendBinary(pcmBytes);
  }

  @override
  void onCommit(VoiceSttSessionHost host) {
    host.sendText('{"op":"commit"}');
  }

  @override
  void onIncomingMessage(VoiceSttSessionHost host, Object? raw) {
    if (raw is String && raw.startsWith('FINAL:')) {
      final text = raw.substring(6);
      host.updateTranscript(confirmedText: text, interimStash: '', isFinal: true);
      host.completeCommit(text);
    }
  }

  @override
  void dispose() {}
}

void main() {
  group('PdaVoiceSttSession & VoiceSttProviderRegistry (ADR 0013)', () {
    test(
      'buffers PCM until session.updated, parses text/stash anti-flicker updates, and commits manually',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        String? connectedUrl;
        Map<String, Object?>? connectedHeaders;

        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelQwen3AsrFlash,
          corpusText: 'polyglot-mobile, MediaCodec, PCM16',
          commitTimeout: const Duration(milliseconds: 500),
          handshakeFallbackTimeout: const Duration(seconds: 5),
          webSocketConnector: (url, {headers}) async {
            connectedUrl = url;
            connectedHeaders = headers;
            return fakeWs;
          },
        );

        final updates = <PdaVoiceSttUpdate>[];
        final sub = session.updates.listen(updates.add);
        addTearDown(sub.cancel);

        // Buffer early audio before WebSocket connects & before session.updated.
        session.appendPcmChunk(Uint8List.fromList(const <int>[1, 2, 3, 4]));
        await session.start();

        expect(
          connectedUrl,
          'wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime',
        );
        expect(connectedHeaders?['Authorization'], 'Bearer sk-example0001');
        expect(connectedHeaders?['OpenAI-Beta'], 'realtime=v1');

        // Only session.update has been sent; PCM remains buffered until session.updated.
        expect(fakeWs.sentJsonMaps, hasLength(1));
        expect(fakeWs.sentJsonMaps[0]['type'], 'session.update');
        final sessionCfg = fakeWs.sentJsonMaps[0]['session']! as Map<String, Object?>;
        expect(sessionCfg['modalities'], const <String>['text']);
        expect(sessionCfg['input_audio_format'], 'pcm');
        expect(sessionCfg['sample_rate'], 16000);
        expect(sessionCfg['turn_detection'], isNull);
        final transcription =
            sessionCfg['input_audio_transcription']! as Map<String, Object?>;
        expect(transcription.containsKey('language'), isFalse);
        expect(
          (transcription['corpus']! as Map<String, Object?>)['text'],
          'polyglot-mobile, MediaCodec, PCM16',
        );

        // Even after session.created, audio stays buffered until session.updated.
        fakeWs.incoming.add(jsonEncode(<String, Object?>{'type': 'session.created'}));
        await flushEventQueue();
        expect(fakeWs.sentJsonMaps, hasLength(1));

        // Once session.updated arrives, buffered PCM flushes cleanly.
        fakeWs.incoming.add(jsonEncode(<String, Object?>{'type': 'session.updated'}));
        await fakeWs.waitForSentCount(2);
        expect(fakeWs.sentJsonMaps, hasLength(2));
        expect(fakeWs.sentJsonMaps[1]['type'], 'input_audio_buffer.append');
        expect(fakeWs.sentJsonMaps[1]['audio'], base64Encode(const <int>[1, 2, 3, 4]));

        // Server streams solid confirmed text + mutable stash.
        final textUpdate = session.updates.firstWhere(
          (u) => u.confirmedText.isNotEmpty,
        );
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.text',
            'text': '帮我检查一下',
            'stash': 'MediaCodec',
          }),
        );
        await textUpdate;
        expect(session.confirmedText, '帮我检查一下');
        expect(session.interimStash, 'MediaCodec');
        expect(updates.last.confirmedText, '帮我检查一下');
        expect(updates.last.interimStash, 'MediaCodec');

        // Commit on release and receive final completed transcript.
        final finishFuture = session.finishAndGetTranscript();
        await fakeWs.waitForSentCount(3);
        expect(fakeWs.sentJsonMaps.last['type'], 'input_audio_buffer.commit');

        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.completed',
            'transcript': '帮我检查一下 MediaCodec 编码链路',
          }),
        );

        final finalTranscript = await finishFuture;
        expect(finalTranscript, '帮我检查一下 MediaCodec 编码链路');
        expect(fakeWs.closed, isTrue);
      },
    );

    test(
      'retries session.update without corpus while keeping buffered PCM intact until retry succeeds',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          corpusText: 'polyglot-mobile, AudioRecord',
          commitTimeout: const Duration(milliseconds: 100),
          handshakeFallbackTimeout: const Duration(seconds: 5),
          webSocketConnector: (url, {headers}) async => fakeWs,
        );

        session.appendPcmChunk(Uint8List.fromList(const <int>[9, 8, 7, 6]));
        await session.start();
        expect(fakeWs.sentJsonMaps, hasLength(1));

        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'error',
            'error': <String, Object?>{
              'code': 'invalid_parameter',
              'message': 'Unsupported field: corpus',
            },
          }),
        );
        await fakeWs.waitForSentCount(2);

        // Retry sent without corpus; PCM is STILL buffered until session.updated.
        expect(fakeWs.sentJsonMaps, hasLength(2));
        expect(fakeWs.sentJsonMaps[1]['type'], 'session.update');
        final retryTranscription =
            (fakeWs.sentJsonMaps[1]['session']! as Map<String, Object?>)['input_audio_transcription']!
                as Map<String, Object?>;
        expect(retryTranscription.containsKey('corpus'), isFalse);

        // Once retried session.updated arrives, buffered PCM flushes with zero loss.
        fakeWs.incoming.add(jsonEncode(<String, Object?>{'type': 'session.updated'}));
        await fakeWs.waitForSentCount(3);
        expect(fakeWs.sentJsonMaps, hasLength(3));
        expect(fakeWs.sentJsonMaps[2]['type'], 'input_audio_buffer.append');
        expect(fakeWs.sentJsonMaps[2]['audio'], base64Encode(const <int>[9, 8, 7, 6]));
        await session.close();
      },
    );

    test(
      'falls back cleanly to accumulated text + stash when commit times out',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          commitTimeout: Duration.zero,
          webSocketConnector: (url, {headers}) async => fakeWs,
        );

        await session.start();
        final textUpdate = session.updates.firstWhere(
          (u) => u.confirmedText.isNotEmpty,
        );
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.text',
            'text': '测试语音消息',
            'stash': '超时兜底',
          }),
        );
        await textUpdate;

        final result = await session.finishAndGetTranscript();
        expect(result, '测试语音消息超时兜底');
        expect(fakeWs.closed, isTrue);
      },
    );

    test(
      'Paraformer v2 generates a strict 32-char lowercase hex task_id and streams binary PCM after task-started',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        String? connectedUrl;

        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelParaformerV2,
          commitTimeout: const Duration(milliseconds: 200),
          webSocketConnector: (url, {headers}) async {
            connectedUrl = url;
            return fakeWs;
          },
        );

        final pcm = Uint8List.fromList(const <int>[10, 20, 30, 40]);
        session.appendPcmChunk(pcm);
        await session.start();

        expect(connectedUrl, PdaVoiceSttSession.paraformerInferenceUrl);
        expect(fakeWs.sent, hasLength(1));
        final runTask = fakeWs.sentJsonMaps.first;
        final header = runTask['header']! as Map<String, Object?>;
        expect(header['action'], 'run-task');
        final taskId = header['task_id']! as String;
        expect(taskId, matches(RegExp(r'^[0-9a-f]{32}$')));
        final params =
            (runTask['payload']! as Map<String, Object?>)['parameters']!
                as Map<String, Object?>;
        expect(params.containsKey('language_hints'), isFalse);

        // Buffer flushes as raw binary once task-started arrives.
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'header': <String, Object?>{'event': 'task-started', 'task_id': taskId},
          }),
        );
        await fakeWs.waitForSentCount(2);
        expect(fakeWs.sent, hasLength(2));
        expect(fakeWs.sent[1], isA<Uint8List>());
        expect(fakeWs.sent[1], pcm);

        final sentenceUpdate = session.updates.firstWhere(
          (u) => u.confirmedText.isNotEmpty,
        );
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'header': <String, Object?>{'event': 'result-generated'},
            'payload': <String, Object?>{
              'output': <String, Object?>{
                'sentence': <String, Object?>{
                  'text': 'Paraformer 识别完成',
                  'sentence_end': true,
                },
              },
            },
          }),
        );
        await sentenceUpdate;

        final finishFuture = session.finishAndGetTranscript();
        await fakeWs.waitForSentCount(3);
        final finishMsg = fakeWs.sentJsonMaps.last;
        expect((finishMsg['header']! as Map<String, Object?>)['action'], 'finish-task');
        expect((finishMsg['header']! as Map<String, Object?>)['task_id'], taskId);

        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'header': <String, Object?>{'event': 'task-finished'},
          }),
        );
        expect(await finishFuture, 'Paraformer 识别完成');
      },
    );

    test(
      'supports pluggable VoiceSttProviderRegistry and custom wss:// endpoints with scheme validation',
      () async {
        // Validation accepts empty or wss:// and rejects ws:// or https://.
        expect(validateVoiceSttCustomEndpoint(''), isNull);
        expect(
          validateVoiceSttCustomEndpoint(
            'wss://ws-demo.example.com/api-ws/v1/realtime',
          )?.host,
          'ws-demo.example.com',
        );
        expect(
          () => validateVoiceSttCustomEndpoint('ws://insecure.example.com/ws'),
          throwsFormatException,
        );
        expect(
          () => validateVoiceSttCustomEndpoint('https://http.example.com/ws'),
          throwsFormatException,
        );

        // Custom DashScope workspace endpoint preserves custom host and appends model query.
        final dashWs = _FakeVoiceWebSocket();
        String? dashUrl;
        final dashSession = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelQwen3AsrFlash,
          customEndpointUrl: 'wss://ws-custom.example.com/api-ws/v1/realtime',
          webSocketConnector: (url, {headers}) async {
            dashUrl = url;
            return dashWs;
          },
        );
        await dashSession.start();
        expect(
          dashUrl,
          'wss://ws-custom.example.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime',
        );
        await dashSession.close();

        // Register a second custom provider in an isolated registry with zero core edits.
        final registry = VoiceSttProviderRegistry()
          ..register(const _FakeCustomProvider());
        expect(registry.byId('custom_demo'), isNotNull);

        final customWs = _FakeVoiceWebSocket();
        String? customUrl;
        Map<String, Object?>? customHeaders;
        final customSession = PdaVoiceSttSession(
          apiKey: 'demo-key',
          providerId: 'custom_demo',
          customEndpointUrl: 'wss://custom-gw.example.com/stream',
          registry: registry,
          webSocketConnector: (url, {headers}) async {
            customUrl = url;
            customHeaders = headers;
            return customWs;
          },
        );
        await customSession.start();
        expect(customUrl, 'wss://custom-gw.example.com/stream');
        expect(customHeaders?['X-Api-Key'], 'demo-key');

        final fin = customSession.finishAndGetTranscript();
        await customWs.waitForSentCount(2);
        customWs.incoming.add('FINAL:pluggable provider ok');
        expect(await fin, 'pluggable provider ok');
      },
    );

    test('maskVoiceApiKey handles 1-to-8-char keys without throwing RangeError', () {
      expect(maskVoiceApiKey(''), '');
      expect(maskVoiceApiKey('x'), '••••');
      expect(maskVoiceApiKey('xy'), '••••');
      expect(maskVoiceApiKey('abc'), '••••bc');
      expect(maskVoiceApiKey('12345678'), '••••78');
      expect(maskVoiceApiKey('sk-1234567890abcd'), 'sk-••••abcd');
    });

    test(
      'includes explicit language in Qwen session.update and Paraformer language_hints',
      () async {
        final qwenWs = _FakeVoiceWebSocket();
        final qwenSession = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelQwen3AsrFlash,
          language: ' ja ',
          webSocketConnector: (url, {headers}) async => qwenWs,
        );
        await qwenSession.start();
        final qwenSessionCfg =
            qwenWs.sentJsonMaps.first['session']! as Map<String, Object?>;
        final qwenTranscription =
            qwenSessionCfg['input_audio_transcription']! as Map<String, Object?>;
        expect(qwenTranscription['language'], 'ja');
        await qwenSession.close();

        final paraWs = _FakeVoiceWebSocket();
        final paraSession = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelParaformerV2,
          language: ' ja ',
          webSocketConnector: (url, {headers}) async => paraWs,
        );
        await paraSession.start();
        final paraParams =
            (paraWs.sentJsonMaps.first['payload']!
                    as Map<String, Object?>)['parameters']!
                as Map<String, Object?>;
        expect(paraParams['language_hints'], const <String>['ja', 'en']);
        await paraSession.close();
      },
    );

    test(
      'sanitizeSttRepetitionCollapse collapses runaway loops while preserving normal speech, laughter, and 3x emphasis',
      () async {
        // Punctuated runaway loop + partial truncated tail.
        expect(
          sanitizeSttRepetitionCollapse(
            '前面正常说了一句，然后给它呀，给它呀，给它呀，给它呀，给它呀，给它',
          ),
          '前面正常说了一句，然后给它呀',
        );

        // Long 150x repetition loop collapses cleanly to one occurrence.
        final runaway = List<String>.filled(150, '给它呀，').join();
        expect(sanitizeSttRepetitionCollapse(runaway), '给它呀');

        // Multi-word / multi-language runaway loops collapse cleanly.
        expect(
          sanitizeSttRepetitionCollapse(
            'ありがとう ありがとう ありがとう ありがとう',
          ),
          'ありがとう',
        );
        expect(
          sanitizeSttRepetitionCollapse('Yes, yes, yes, yes, next topic'),
          'Yes, next topic',
        );
        expect(
          sanitizeSttRepetitionCollapse('la la la la la'),
          'la',
        );

        // Normal speech, single-char laughter, short 2-char laughter, and 3x emphasis stay intact.
        expect(
          sanitizeSttRepetitionCollapse('帮我检查一下 MediaCodec 编码链路'),
          '帮我检查一下 MediaCodec 编码链路',
        );
        expect(sanitizeSttRepetitionCollapse('哈哈哈哈哈哈'), '哈哈哈哈哈哈');
        expect(sanitizeSttRepetitionCollapse('hahaha'), 'hahaha');
        expect(sanitizeSttRepetitionCollapse('hahahaha'), 'hahahaha');
        expect(sanitizeSttRepetitionCollapse('ha ha ha ha'), 'ha ha ha ha');
        expect(sanitizeSttRepetitionCollapse('一直一直一直'), '一直一直一直');
        expect(sanitizeSttRepetitionCollapse('一直，一直，一直'), '一直，一直，一直');

        // Also applied automatically on live session updates and completed transcripts.
        final fakeWs = _FakeVoiceWebSocket();
        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          commitTimeout: const Duration(milliseconds: 200),
          webSocketConnector: (url, {headers}) async => fakeWs,
        );
        await session.start();
        final collapseUpdate = session.updates.firstWhere(
          (u) => u.confirmedText.isNotEmpty,
        );
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.text',
            'text': '测试：给它呀，给它呀，给它呀，给它呀，给它呀',
            'stash': 'abc abc abc abc',
          }),
        );
        await collapseUpdate;
        expect(session.confirmedText, '测试：给它呀');
        expect(session.interimStash, 'abc');

        final finishFuture = session.finishAndGetTranscript();
        await fakeWs.waitForSentCount(2);
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.completed',
            'transcript': 'Guten Morgen! 给它呀，给它呀，给它呀，给它呀，给它',
          }),
        );
        expect(await finishFuture, 'Guten Morgen! 给它呀');
      },
    );
  });
}
