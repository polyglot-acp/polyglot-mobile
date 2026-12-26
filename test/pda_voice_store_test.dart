import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';

import 'support/async_test_helpers.dart';

Future<File> _writeAudioStub(Directory dir, String name, int bytes) async {
  final file = File(p.join(dir.path, name));
  await file.parent.create(recursive: true);
  await file.writeAsBytes(List<int>.filled(bytes, 42), flush: true);
  return file;
}

void main() {
  group('PdaVoiceStore sliding-window LRU, pin exemption & orphan GC', () {
    late Directory tempDir;
    late DateTime now;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pda_voice_store_test_');
      now = DateTime.utc(2026, 12, 23, 12, 0, 0);
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'evicts oldest unpinned audio files while preserving transcript and waveformPeaks',
      () async {
        final store = PdaVoiceStore(
          directoryProvider: () async => tempDir,
          clock: () => now,
          maxBudgetBytes: 2500,
        );
        addTearDown(store.dispose);
        await store.load();

        final f1 = await _writeAudioStub(tempDir, 'media/voice/v1.m4a', 1000);
        final f2 = await _writeAudioStub(tempDir, 'media/voice/v2.m4a', 1000);
        final f3 = await _writeAudioStub(tempDir, 'media/voice/v3.m4a', 1000);

        final peaks1 = List<int>.generate(36, (i) => (i * 3) % 100);
        await store.upsert(
          PdaVoiceRecord(
            voiceId: 'v1',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f1.path,
            durationMs: 4200,
            byteSize: 1000,
            waveformPeaks: peaks1,
            transcript: 'First voice note transcript',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now,
            lastPlayedAt: now,
          ),
        );
        await store.upsert(
          PdaVoiceRecord(
            voiceId: 'v2',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f2.path,
            durationMs: 3100,
            byteSize: 1000,
            waveformPeaks: List<int>.filled(36, 40),
            transcript: 'Second voice note',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now.add(const Duration(seconds: 5)),
            lastPlayedAt: now.add(const Duration(seconds: 5)),
          ),
        );

        // Touch v1 so v2 becomes the least-recently-played candidate.
        now = now.add(const Duration(seconds: 10));
        await store.recordPlayback('v1');

        // Inserting v3 pushes total bytes to 3000 > 2500 -> v2 must be evicted.
        final eviction = await store.upsert(
          PdaVoiceRecord(
            voiceId: 'v3',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f3.path,
            durationMs: 5000,
            byteSize: 1000,
            waveformPeaks: List<int>.filled(36, 60),
            transcript: 'Third voice note',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now.add(const Duration(seconds: 1)),
            lastPlayedAt: now.add(const Duration(seconds: 1)),
          ),
        );

        expect(eviction.evictedCount, 1);
        expect(eviction.freedBytes, 1000);
        expect(f1.existsSync(), isTrue);
        expect(f2.existsSync(), isFalse);
        expect(f3.existsSync(), isTrue);

        final v2 = store.findByVoiceId('v2')!;
        expect(v2.storageState, VoiceStorageState.cold);
        expect(v2.localPath, isNull);
        expect(v2.transcript, 'Second voice note');
        expect(v2.durationMs, 3100);
        expect(v2.waveformPeaks, hasLength(36));

        // Reload from disk and verify persistence.
        final reloaded = PdaVoiceStore(
          directoryProvider: () async => tempDir,
          maxBudgetBytes: 2500,
        );
        addTearDown(reloaded.dispose);
        await reloaded.load();
        expect(reloaded.findByVoiceId('v2')!.storageState, VoiceStorageState.cold);
        expect(reloaded.findByVoiceId('v1')!.hasLocalAudio, isTrue);
      },
    );

    test(
      'exempts pinned voice records and protects newly inserted record from self-eviction',
      () async {
        final store = PdaVoiceStore(
          directoryProvider: () async => tempDir,
          clock: () => now,
          maxBudgetBytes: 1500,
        );
        addTearDown(store.dispose);
        await store.load();

        final f1 = await _writeAudioStub(tempDir, 'media/voice/p1.m4a', 1000);
        final f2 = await _writeAudioStub(tempDir, 'media/voice/u1.m4a', 800);
        final f3 = await _writeAudioStub(tempDir, 'media/voice/u2.m4a', 800);

        await store.upsert(
          PdaVoiceRecord(
            voiceId: 'p1',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f1.path,
            durationMs: 2000,
            byteSize: 1000,
            waveformPeaks: List<int>.filled(36, 30),
            transcript: 'Pinned audio',
            createdAt: now,
            lastPlayedAt: now,
          ),
        );
        await store.togglePin('p1');
        expect(store.findByVoiceId('p1')!.isPinned, isTrue);

        // Inserting u1 when pinned p1 already takes 1000/1500 must NOT
        // self-evict u1 during its own upsert.
        await store.upsert(
          PdaVoiceRecord(
            voiceId: 'u1',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f2.path,
            durationMs: 2500,
            byteSize: 800,
            waveformPeaks: List<int>.filled(36, 50),
            transcript: 'Unpinned audio 1',
            createdAt: now.add(const Duration(seconds: 5)),
            lastPlayedAt: now.add(const Duration(seconds: 5)),
          ),
        );
        expect(store.findByVoiceId('u1')!.storageState, VoiceStorageState.hot);
        expect(f2.existsSync(), isTrue);

        // Inserting u2 evicts older unpinned u1 while keeping pinned p1 and
        // protecting newly inserted u2.
        await store.upsert(
          PdaVoiceRecord(
            voiceId: 'u2',
            sessionId: 'sess_1',
            nodeId: 'local',
            localPath: f3.path,
            durationMs: 2500,
            byteSize: 800,
            waveformPeaks: List<int>.filled(36, 60),
            transcript: 'Unpinned audio 2',
            createdAt: now.add(const Duration(seconds: 10)),
            lastPlayedAt: now.add(const Duration(seconds: 10)),
          ),
        );

        expect(store.findByVoiceId('p1')!.isPinned, isTrue);
        expect(f1.existsSync(), isTrue);
        expect(store.findByVoiceId('u1')!.storageState, VoiceStorageState.cold);
        expect(f2.existsSync(), isFalse);
        expect(store.findByVoiceId('u2')!.storageState, VoiceStorageState.hot);
        expect(f3.existsSync(), isTrue);

        // Explicit budget sweep evicts u2 while pinned p1 remains intact.
        await store.enforceBudget();
        expect(store.findByVoiceId('p1')!.isPinned, isTrue);
        expect(store.findByVoiceId('u2')!.storageState, VoiceStorageState.cold);
        expect(f3.existsSync(), isFalse);

        // Unpinning when under budget keeps p1 hot.
        await store.togglePin('p1');
        expect(store.findByVoiceId('p1')!.storageState, VoiceStorageState.hot);
      },
    );

    test('deletes orphan audio files when owning session is deleted', () async {
      final store = PdaVoiceStore(
        directoryProvider: () async => tempDir,
        clock: () => now,
      );
      addTearDown(store.dispose);
      await store.load();

      final orphanFile = await _writeAudioStub(
        tempDir,
        'media/voice/orphan.m4a',
        800,
      );
      final sharedFile = await _writeAudioStub(
        tempDir,
        'media/voice/shared.m4a',
        800,
      );

      await store.upsert(
        PdaVoiceRecord(
          voiceId: 'v_orphan',
          sessionId: 'sess_drop',
          nodeId: 'local',
          localPath: orphanFile.path,
          durationMs: 1200,
          byteSize: 800,
          waveformPeaks: List<int>.filled(36, 20),
          createdAt: now,
          lastPlayedAt: now,
        ),
      );
      await store.upsert(
        PdaVoiceRecord(
          voiceId: 'v_shared_a',
          sessionId: 'sess_drop',
          nodeId: 'local',
          localPath: sharedFile.path,
          durationMs: 1200,
          byteSize: 800,
          waveformPeaks: List<int>.filled(36, 20),
          createdAt: now,
          lastPlayedAt: now,
        ),
      );
      await store.upsert(
        PdaVoiceRecord(
          voiceId: 'v_shared_b',
          sessionId: 'sess_keep',
          nodeId: 'local',
          localPath: sharedFile.path,
          durationMs: 1200,
          byteSize: 800,
          waveformPeaks: List<int>.filled(36, 20),
          createdAt: now,
          lastPlayedAt: now,
        ),
      );

      final gc = await store.deleteForSession('sess_drop');
      expect(gc.evictedCount, 1);
      expect(orphanFile.existsSync(), isFalse);
      // Shared content-addressed file still referenced by sess_keep survives.
      expect(sharedFile.existsSync(), isTrue);
      expect(store.recordsForSession('sess_drop'), isEmpty);
      expect(store.recordsForSession('sess_keep'), hasLength(1));
    });

    test(
      'KeystorePdaVoiceSecretStore stores ciphertext only and fails closed without cipher',
      () async {
        final cipher = InMemoryTestSecretCipher(available: true);
        final secretStore = KeystorePdaVoiceSecretStore(
          directoryProvider: () async => tempDir,
          secretCipher: cipher,
        );

        await secretStore.saveApiKey('sk-example0001-secret');
        final rawOnDisk = File(
          p.join(tempDir.path, 'pda_voice_secrets.json'),
        ).readAsStringSync();
        expect(rawOnDisk, isNot(contains('sk-example0001-secret')));
        expect(rawOnDisk, contains(kSecretPayloadPrefix));

        expect(await secretStore.loadApiKey(), 'sk-example0001-secret');
        await secretStore.clearApiKey();
        expect(await secretStore.loadApiKey(), isEmpty);

        final unavailableStore = KeystorePdaVoiceSecretStore(
          directoryProvider: () async => tempDir,
          secretCipher: InMemoryTestSecretCipher(available: false),
        );
        await expectLater(
          () => unavailableStore.saveApiKey('sk-example0002'),
          throwsStateError,
        );
      },
    );

    test(
      'concurrent load() and upsert() against pre-populated pda_voice_index.json preserves all historical records in memory and on disk',
      () async {
        final fHist = await _writeAudioStub(
          tempDir,
          'media/voice/hist_1.m4a',
          900,
        );
        final fNew = await _writeAudioStub(
          tempDir,
          'media/voice/new_2.m4a',
          900,
        );

        // Seed an existing pda_voice_index.json on disk.
        final seedStore = PdaVoiceStore(
          directoryProvider: () async => tempDir,
          clock: () => now,
        );
        addTearDown(seedStore.dispose);
        await seedStore.upsert(
          PdaVoiceRecord(
            voiceId: 'hist_1',
            sessionId: 'sess_hist',
            nodeId: 'local',
            localPath: fHist.path,
            durationMs: 3000,
            byteSize: 900,
            waveformPeaks: List<int>.filled(36, 35),
            transcript: 'Historical voice message',
            createdAt: now,
            lastPlayedAt: now,
          ),
        );

        // Create a fresh cold store and fire load() + upsert() concurrently
        // WITHOUT awaiting load() first; hold directoryProvider behind an
        // explicit Completer gate so both futures deterministically overlap.
        final dirGate = Completer<Directory>();
        final coldStore = PdaVoiceStore(
          directoryProvider: () => dirGate.future,
          clock: () => now,
        );
        addTearDown(coldStore.dispose);

        final loadFuture = coldStore.load();
        final upsertFuture = coldStore.upsert(
          PdaVoiceRecord(
            voiceId: 'new_2',
            sessionId: 'sess_new',
            nodeId: 'local',
            localPath: fNew.path,
            durationMs: 2200,
            byteSize: 900,
            waveformPeaks: List<int>.filled(36, 55),
            transcript: 'Fresh voice message',
            createdAt: now.add(const Duration(seconds: 10)),
            lastPlayedAt: now.add(const Duration(seconds: 10)),
          ),
        );
        await flushEventQueue();
        dirGate.complete(tempDir);
        await Future.wait<void>(<Future<void>>[loadFuture, upsertFuture]);

        // Both historical and new records exist in memory.
        expect(coldStore.findByVoiceId('hist_1')?.transcript, 'Historical voice message');
        expect(coldStore.findByVoiceId('new_2')?.transcript, 'Fresh voice message');

        // Reload from disk to verify pda_voice_index.json kept BOTH records.
        final verifyStore = PdaVoiceStore(
          directoryProvider: () async => tempDir,
        );
        addTearDown(verifyStore.dispose);
        await verifyStore.load();
        expect(verifyStore.findByVoiceId('hist_1')?.transcript, 'Historical voice message');
        expect(verifyStore.findByVoiceId('new_2')?.transcript, 'Fresh voice message');
      },
    );
  });
}
