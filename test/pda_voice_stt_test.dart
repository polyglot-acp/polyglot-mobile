import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_stt.dart';

final class _FakeVoiceWebSocket implements PdaVoiceWebSocket {
  final StreamController<Object?> incoming = StreamController<Object?>();
  final List<Object> sent = <Object>[];
  bool closed = false;

  @override
  Stream<Object?> get stream => incoming.stream;

  @override
  void add(Object data) => sent.add(data);

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    if (!incoming.isClosed) {
      await incoming.close();
    }
  }

  List<Map<String, Object?>> get sentJsonMaps => sent
      .whereType<String>()
      .map((s) => (jsonDecode(s) as Map).map((k, v) => MapEntry(k.toString(), v)))
      .toList(growable: false);
}

void main() {
  group('PdaVoiceSttSession DashScope realtime protocol (ADR 0013)', () {
    test(
      'connects with realtime headers, parses text/stash anti-flicker updates, and commits manually',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        String? connectedUrl;
        Map<String, Object?>? connectedHeaders;

        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          model: kVoiceSttModelQwen3AsrFlash,
          corpusText: 'polyglot-mobile, MediaCodec, PCM16',
          commitTimeout: const Duration(milliseconds: 500),
          webSocketConnector: (url, {headers}) async {
            connectedUrl = url;
            connectedHeaders = headers;
            return fakeWs;
          },
        );

        final updates = <PdaVoiceSttUpdate>[];
        final sub = session.updates.listen(updates.add);
        addTearDown(sub.cancel);

        // Buffer an early audio chunk before WebSocket connects.
        session.appendPcmChunk(Uint8List.fromList(const <int>[1, 2, 3, 4]));
        await session.start();

        expect(
          connectedUrl,
          'wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime',
        );
        expect(connectedHeaders?['Authorization'], 'Bearer sk-example0001');
        expect(connectedHeaders?['OpenAI-Beta'], 'realtime=v1');

        final sent = fakeWs.sentJsonMaps;
        expect(sent.length, 2);
        expect(sent[0]['type'], 'session.update');
        final sessionCfg = sent[0]['session']! as Map<String, Object?>;
        expect(sessionCfg['modalities'], const <String>['text']);
        expect(sessionCfg['input_audio_format'], 'pcm');
        expect(sessionCfg['sample_rate'], 16000);
        expect(sessionCfg['turn_detection'], isNull);
        final transcription =
            sessionCfg['input_audio_transcription']! as Map<String, Object?>;
        expect(transcription['language'], 'zh');
        expect(
          (transcription['corpus']! as Map<String, Object?>)['text'],
          'polyglot-mobile, MediaCodec, PCM16',
        );

        // Early PCM chunk was flushed right after session.update.
        expect(sent[1]['type'], 'input_audio_buffer.append');
        expect(sent[1]['audio'], base64Encode(const <int>[1, 2, 3, 4]));

        // Server streams solid confirmed text + mutable stash.
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.text',
            'text': '帮我检查一下',
            'stash': 'MediaCodec',
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(session.confirmedText, '帮我检查一下');
        expect(session.interimStash, 'MediaCodec');
        expect(updates.last.confirmedText, '帮我检查一下');
        expect(updates.last.interimStash, 'MediaCodec');

        // Commit on release and receive final completed transcript.
        final finishFuture = session.finishAndGetTranscript();
        await Future<void>.delayed(const Duration(milliseconds: 10));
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
      'retries session.update cleanly without corpus if server rejects corpus parameter',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          corpusText: 'polyglot-mobile, AudioRecord',
          commitTimeout: const Duration(milliseconds: 100),
          webSocketConnector: (url, {headers}) async => fakeWs,
        );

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
        await Future<void>.delayed(const Duration(milliseconds: 10));

        final sent = fakeWs.sentJsonMaps;
        expect(sent, hasLength(2));
        expect(sent[1]['type'], 'session.update');
        final retryTranscription =
            (sent[1]['session']! as Map<String, Object?>)['input_audio_transcription']!
                as Map<String, Object?>;
        expect(retryTranscription.containsKey('corpus'), isFalse);
        await session.close();
      },
    );

    test(
      'falls back cleanly to accumulated text + stash when commit times out',
      () async {
        final fakeWs = _FakeVoiceWebSocket();
        final session = PdaVoiceSttSession(
          apiKey: 'sk-example0001',
          commitTimeout: const Duration(milliseconds: 60),
          webSocketConnector: (url, {headers}) async => fakeWs,
        );

        await session.start();
        fakeWs.incoming.add(
          jsonEncode(<String, Object?>{
            'type': 'conversation.item.input_audio_transcription.text',
            'text': '测试语音消息',
            'stash': '超时兜底',
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Server never sends `.completed`; send must never block.
        final result = await session.finishAndGetTranscript();
        expect(result, '测试语音消息超时兜底');
        expect(fakeWs.closed, isTrue);
      },
    );
  });
}
