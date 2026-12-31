import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_context_extractor.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';

void main() {
  group('PdaVoiceContextExtractor (ADR 0013 L0/L1 technical context)', () {
    test(
      'extracts workspace name, backtick code terms, identifiers, and acronyms',
      () {
        final sidecar = PdaVoiceContextExtractor.extract(
          workspacePath: '/data/workspaces/polyglot-mobile',
          recentTurnTexts: const <String>[
            'Let us inspect `VoiceAudioHelper.kt` and `pda_voice_store.dart` for PCM16 streaming.',
            'MediaCodec uses AAC-LC over MediaMuxer and emits waveformPeaks to PdaController.',
            'We also test qwen3-asr-flash-realtime with BYOK and LRU cache eviction.',
          ],
        );

        expect(sidecar.workspaceName, 'polyglot-mobile');
        expect(sidecar.terms, contains('polyglot-mobile'));
        expect(sidecar.terms, contains('VoiceAudioHelper.kt'));
        expect(sidecar.terms, contains('pda_voice_store.dart'));
        expect(sidecar.terms, contains('MediaCodec'));
        expect(sidecar.terms, contains('waveformPeaks'));
        expect(sidecar.terms, contains('qwen3-asr-flash-realtime'));
        expect(sidecar.terms, contains('PCM16'));
        expect(sidecar.terms, contains('BYOK'));
        expect(sidecar.terms, contains('LRU'));
        expect(sidecar.terms.length, lessThanOrEqualTo(30));
        expect(sidecar.corpusText.length, lessThan(200));
      },
    );

    test(
      'enforces strict privacy hygiene: strips personal prose, slang, secrets, emails, and IPs',
      () {
        final sidecar = PdaVoiceContextExtractor.extract(
          workspacePath: '/home/dev/polyglot-mobile',
          recentTurnTexts: const <String>[
            '今天好累想摸鱼喝奶茶，顺便把 `AudioRecord` 修一下',
            'My email is dev@example.com and server is 192.0.2.15 with key sk-secret1234567890 and pgt_token9988776655',
            'Check `some private multi word chat` and 0123456789abcdef0123456789abcdef',
            'Visit https://hub.example.com/secret/path and fix `PdaVoiceStore`',
          ],
        );

        final joined = sidecar.terms.join(' ');
        expect(sidecar.terms, contains('AudioRecord'));
        expect(sidecar.terms, contains('PdaVoiceStore'));
        expect(joined, isNot(contains('摸鱼')));
        expect(joined, isNot(contains('奶茶')));
        expect(joined, isNot(contains('dev@example.com')));
        expect(joined, isNot(contains('192.0.2.15')));
        expect(joined, isNot(contains('sk-secret')));
        expect(joined, isNot(contains('pgt_token')));
        expect(joined, isNot(contains('0123456789abcdef0123456789abcdef')));
        expect(joined, isNot(contains('some private')));
      },
    );

    test(
      'never leaks hyphenated API keys (sk-proj-..., sk-ant-api03-...) or email local parts',
      () {
        final sidecar = PdaVoiceContextExtractor.extract(
          workspacePath: '/home/dev/polyglot-mobile',
          recentTurnTexts: const <String>[
            'Rotate sk-proj-abc123def456 and sk-ant-api03-xyz789 and glpat-secret_998877',
            'Contact alice_smith@company.com or bob.jones+ops@sub.example.org about `VoiceAudioHelper.kt`',
            'Also check ghp_AbCdEfGhIjKlMnOpQrStUvWxYz and AKIAIOSFODNN7EXAMPLE',
          ],
        );

        final corpusAndTerms =
            '${sidecar.corpusText} ${sidecar.terms.join(' ')}'.toLowerCase();
        expect(sidecar.terms, contains('VoiceAudioHelper.kt'));
        expect(corpusAndTerms, isNot(contains('sk-proj')));
        expect(corpusAndTerms, isNot(contains('abc123def456')));
        expect(corpusAndTerms, isNot(contains('sk-ant')));
        expect(corpusAndTerms, isNot(contains('api03')));
        expect(corpusAndTerms, isNot(contains('xyz789')));
        expect(corpusAndTerms, isNot(contains('glpat')));
        expect(corpusAndTerms, isNot(contains('ghp_')));
        expect(corpusAndTerms, isNot(contains('akia')));
        expect(corpusAndTerms, isNot(contains('alice_smith')));
        expect(corpusAndTerms, isNot(contains('bob.jones')));
        expect(corpusAndTerms, isNot(contains('company.com')));
      },
    );

    test('bounds to last 6 turns, top 30 deduplicated terms, and < 200 chars', () {
      final turns = <String>[
        for (var i = 0; i < 12; i++)
          'Turn $i mentions `LegacyTerm$i` and `Module_$i.dart` plus `camelCaseToken$i` and `kebab-term-$i`.',
      ];

      final sidecar = PdaVoiceContextExtractor.extract(
        workspacePath: 'polyglot-mobile',
        recentTurnTexts: turns,
      );

      // Turns 0..5 are outside the latest 6-turn window.
      expect(sidecar.terms, isNot(contains('LegacyTerm0')));
      expect(sidecar.terms, isNot(contains('LegacyTerm5')));
      // Recent turns 6..11 are captured.
      expect(sidecar.terms, contains('LegacyTerm11'));
      expect(sidecar.terms.length, lessThanOrEqualTo(30));
      expect(sidecar.corpusText.length, lessThan(200));
    });

    test(
      'captures single-capitalized technical proper nouns in English and CJK prose while excluding prose stopwords',
      () {
        final sidecar = PdaVoiceContextExtractor.extract(
          workspacePath: '/home/dev/polyglot-mobile',
          recentTurnTexts: const <String>[
            'Hello! Please check Flutter, Ubuntu, Android, Kotlin, and Python on Docker.',
            'When building Gradle or Rust on Linux and Windows, also test Swift and React.',
            'Thanks! Just synced GitHub via Tailscale for Polyglot with DashScope, Gemini, Claude, Grok, SQLite, OAuth, PRoot, VSCode, and JUnit.',
            '我刚在手机上用 Helix 和 Warp 跑完测试，今天和 Michael 吃饭，Sorry 刚才忘了说。',
            'Actually, Everyone should ask Alice about Authorization: Bearer SuperSecret99887766。',
            'This That What Please Also Just Maybe Tomorrow are plain prose words.',
          ],
        );

        for (final expected in const <String>[
          'Flutter',
          'Ubuntu',
          'Android',
          'Kotlin',
          'Python',
          'Docker',
          'Gradle',
          'Rust',
          'Linux',
          'Windows',
          'Swift',
          'React',
          'GitHub',
          'Tailscale',
          'Polyglot',
          'DashScope',
          'Gemini',
          'Claude',
          'Grok',
          'SQLite',
          'OAuth',
          'PRoot',
          'VSCode',
          'JUnit',
          'Helix',
          'Warp',
        ]) {
          expect(
            sidecar.terms,
            contains(expected),
            reason: 'Expected technical proper noun "$expected" in extracted terms',
          );
        }

        final lowerTerms = sidecar.terms.map((t) => t.toLowerCase()).toSet();
        for (final stop in const <String>[
          'the',
          'this',
          'that',
          'when',
          'what',
          'hello',
          'please',
          'thanks',
          'sorry',
          'also',
          'just',
          'maybe',
          'tomorrow',
          'actually',
          'everyone',
          'alice',
          'michael',
          'bearer',
          'supersecret99887766',
        ]) {
          expect(
            lowerTerms,
            isNot(contains(stop)),
            reason: 'Stopword "$stop" must not leak into STT corpus',
          );
        }
      },
    );

    test(
      'PdaController.createVoiceSttSessionFor extracts technical terms from wire assistant_message entries',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final settingsStore = MemoryPdaSettingsStore(
          const PdaSettings(
            voiceDirectAudioOnly: false,
            voiceLiveTranscriptEnabled: true,
          ),
        );
        final controller = PdaController(
          settingsStore: settingsStore,
          voiceSecretStore: MemoryPdaVoiceSecretStore('test-byok-key'),
          voiceStore: PdaVoiceStore(
            directoryProvider: () async =>
                throw UnsupportedError('not used in memory-only STT check'),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.saveVoiceSttApiKey('test-byok-key');

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-example-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-voice-wire-1',
              'seq': 1,
              'totalEntryCount': 3,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': <String>[],
              'header': <String, Object?>{
                'id': 'sess-voice-wire-1',
                'workspacePath': '/home/dev/polyglot-mobile',
                'status': 'idle',
              },
              'entries': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'u1',
                  'seq': 1,
                  'type': 'user_prompt',
                  'text': 'Check `PdaVoiceSttSession` wiring.',
                  'textSlice': <String, Object?>{
                    'offsetBytes': 0,
                    'lengthBytes': 34,
                    'totalBytes': 34,
                    'isComplete': true,
                  },
                  'timestamp': '2026-12-25T10:00:00Z',
                },
                <String, Object?>{
                  'id': 'a1',
                  'seq': 2,
                  'type': 'assistant_message',
                  'text':
                      'Updated `VoiceAudioHelper.kt` and `DashScopeVoiceSttProvider` for PCM16.',
                  'textSlice': <String, Object?>{
                    'offsetBytes': 0,
                    'lengthBytes': 72,
                    'totalBytes': 72,
                    'isComplete': true,
                  },
                  'isStreaming': false,
                  'timestamp': '2026-12-25T10:00:01Z',
                },
                <String, Object?>{
                  'id': 't1',
                  'seq': 3,
                  'type': 'tool_call',
                  'toolCallId': 't1',
                  'title': 'IgnoredToolNoiseSymbol',
                  'status': 'completed',
                  'kind': 'execute',
                  'durationMs': null,
                  'changedFiles': <Object?>[],
                  'details': <Object?>[],
                  'detailTag': 'tool-t1',
                  'timestamp': '2026-12-25T10:00:02Z',
                },
              ],
            },
          ),
        );

        final sttSession = controller.createVoiceSttSessionFor(
          'node-example-1',
          'sess-voice-wire-1',
        );
        expect(sttSession, isNotNull);
        expect(sttSession!.corpusText, contains('VoiceAudioHelper.kt'));
        expect(sttSession.corpusText, contains('DashScopeVoiceSttProvider'));
        expect(sttSession.corpusText, contains('PdaVoiceSttSession'));
        expect(sttSession.corpusText, isNot(contains('IgnoredToolNoiseSymbol')));
      },
    );
  });
}
