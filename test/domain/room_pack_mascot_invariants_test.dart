import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mascot_controller.dart';
import 'package:polyglot_mobile/state/pda_mascot_models.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';

/// Valid minimal 1x1 transparent PNG bytes for synthetic mascot clip fixtures.
final List<int> _kValidPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// Minimal RIFF....WEBP header bytes for WebP magic-byte verification.
final List<int> _kValidWebpHeaderBytes = <int>[
  0x52, 0x49, 0x46, 0x46, // RIFF
  0x1A, 0x00, 0x00, 0x00, // size
  0x57, 0x45, 0x42, 0x50, // WEBP
  0x56, 0x50, 0x38, 0x4C, // VP8L
];

PdaMascotPackConfig _syntheticPack({
  Iterable<PdaMascotSlot> slots = PdaMascotSlot.values,
}) {
  return PdaMascotPackConfig(
    baseSizeDp: 92.0,
    composerAlignX: 0.84,
    clips: <PdaMascotSlot, PdaMascotClipSpec>{
      for (final slot in slots)
        slot: PdaMascotClipSpec(
          slot: slot,
          resolvedPath: '/example/pack/${slot.jsonKey}.webp',
          fileLength: 1024,
          modifiedEpochMs: 1700000000000,
        ),
    },
  );
}

final class _FakeOneShotTimer implements Timer {
  _FakeOneShotTimer(this.duration, this._callback);

  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Room pack mascot sandbox & loader invariants', () {
    test(
      'resolves valid clips, rejects path traversal/UNC/symlinks/fake magic bytes, and loads mascot-only pack',
      () async {
        final tmp = Directory.systemTemp.createTempSync('domain_mascot_pack_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final packRoot = Directory(p.join(tmp.path, 'pack_root'))
          ..createSync(recursive: true);
        final mascotDir = Directory(p.join(packRoot.path, 'mascot'))
          ..createSync(recursive: true);
        final outsideDir = Directory(p.join(tmp.path, 'outside'))
          ..createSync(recursive: true);

        final idleFile = File(p.join(mascotDir.path, 'idle.webp'))
          ..writeAsBytesSync(_kValidWebpHeaderBytes);
        final watchFile = File(p.join(mascotDir.path, 'watch.png'))
          ..writeAsBytesSync(_kValidPngBytes);
        final fakeImageFile = File(p.join(mascotDir.path, 'fake.webp'))
          ..writeAsStringSync('not actually a webp image');
        final outsideFile = File(p.join(outsideDir.path, 'secret.webp'))
          ..writeAsBytesSync(_kValidWebpHeaderBytes);

        // Attempt to create a symlink escaping packRoot (best-effort on Windows).
        final escapingLinkPath = p.join(mascotDir.path, 'escape_link.webp');
        var createdEscapingSymlink = false;
        try {
          Link(escapingLinkPath).createSync(outsideFile.path);
          createdEscapingSymlink = true;
        } on FileSystemException {
          createdEscapingSymlink = false;
        }

        final packFile = File(p.join(packRoot.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'mascot': <String, Object?>{
                'enabled': true,
                'assetsDir': 'mascot',
                'baseSizeDp': 200, // clamped to 148
                'composerAlignX': 0.99, // clamped to 0.92
                'clips': <String, Object?>{
                  'idleSit': <String, Object?>{
                    'file': 'idle.webp',
                    'rimOverlapDp': 8,
                    'scale': 1.1,
                  },
                  'watchTyping': 'watch.png',
                  'stealthPeek': '../outside/secret.webp',
                  'curtainTug': createdEscapingSymlink
                      ? 'escape_link.webp'
                      : r'\\server.example.com\share\evil.webp',
                  'thinkingTea': fakeImageFile.uri.pathSegments.last,
                  'tailPoked429': '/etc/passwd',
                },
              },
            }),
          );

        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () async => <File>[packFile],
        );
        expect(await loader.reloadIfChanged(), isTrue);

        final pack = loader.currentPack;
        expect(pack, isNotNull);
        expect(pack!.isEmpty, isFalse);

        final mascot = pack.mascot;
        expect(mascot, isNotNull);
        expect(mascot!.baseSizeDp, PdaMascotPackConfig.maxSpriteSizeDp);
        expect(mascot.composerAlignX, 0.92);
        expect(
          mascot.maxComposerSpriteSizeDp,
          PdaMascotPackConfig.maxSpriteSizeDp,
        );
        expect(
          mascot.clips.keys.toSet(),
          equals(<PdaMascotSlot>{
            PdaMascotSlot.idleSit,
            PdaMascotSlot.watchTyping,
          }),
        );
        expect(
          mascot.clipFor(PdaMascotSlot.idleSit)!.resolvedPath,
          await idleFile.resolveSymbolicLinks(),
        );
        expect(
          mascot.clipFor(PdaMascotSlot.idleSit)!.rimOverlapDp,
          8.0,
        );
        expect(
          mascot.clipFor(PdaMascotSlot.watchTyping)!.resolvedPath,
          await watchFile.resolveSymbolicLinks(),
        );

        // Disabling mascot in a mascot-only pack makes the pack empty -> null.
        packFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'mascot': <String, Object?>{
              'enabled': false,
              'assetsDir': 'mascot',
              'clips': <String, Object?>{'idleSit': 'idle.webp'},
            },
          }),
        );
        packFile.setLastModifiedSync(
          DateTime.now().add(const Duration(seconds: 2)),
        );
        expect(await loader.reloadIfChanged(), isTrue);
        expect(loader.currentPack, isNull);
      },
    );

    test('isSafeRelativePath rejects traversal, absolute, drive, UNC, and null bytes', () {
      expect(PdaMascotPackConfig.isSafeRelativePath('mascot/01.webp'), isTrue);
      expect(PdaMascotPackConfig.isSafeRelativePath('01.webp'), isTrue);
      expect(PdaMascotPackConfig.isSafeRelativePath(''), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath('../a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath('a/../b.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath('/abs/a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath(r'\abs\a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath('//host/share/a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath(r'\\host\share\a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath(r'C:\temp\a.webp'), isFalse);
      expect(PdaMascotPackConfig.isSafeRelativePath('a\u0000.webp'), isFalse);
    });

    test('maxComposerSpriteSizeDp excludes top-only curtainTug clip scale', () {
      const pack = PdaMascotPackConfig(
        baseSizeDp: 90.0,
        clips: <PdaMascotSlot, PdaMascotClipSpec>{
          PdaMascotSlot.idleSit: PdaMascotClipSpec(
            slot: PdaMascotSlot.idleSit,
            resolvedPath: '/example/idle.webp',
            fileLength: 100,
            modifiedEpochMs: 1,
            scale: 1.0,
          ),
          PdaMascotSlot.curtainTug: PdaMascotClipSpec(
            slot: PdaMascotSlot.curtainTug,
            resolvedPath: '/example/curtain.webp',
            fileLength: 100,
            modifiedEpochMs: 1,
            scale: 1.5,
          ),
        },
      );
      expect(pack.maxComposerSpriteSizeDp, 90.0);
      expect(
        pack.resolvedSpriteSize(pack.clipFor(PdaMascotSlot.curtainTug)!),
        135.0,
      );
      expect(PdaMascotResolvedState.hidden.overscrollPeekT, isNull);
    });
  });

  group('PdaMascotController priority & timing state machine', () {
    test('enforces strict slot priority and hides cleanly under overlays or reduced motion', () {
      var now = DateTime(2026, 12, 28, 10, 0, 0);
      final scheduledTimers = <_FakeOneShotTimer>[];
      final pack = _syntheticPack();
      final controller = PdaMascotController(
        clock: () => now,
        timerFactory: (duration, cb) {
          final timer = _FakeOneShotTimer(duration, cb);
          scheduledTimers.add(timer);
          return timer;
        },
      );
      addTearDown(controller.dispose);

      PdaMascotStageInput makeInput({
        bool isRoomMode = true,
        bool isThinking = false,
        bool isRateLimited429 = false,
        bool isComposerFocused = false,
        bool hasDraftText = false,
        double whisperPeekProgress = 0.0,
        bool overlaysBlocking = false,
        bool animationsDisabled = false,
      }) => PdaMascotStageInput(
        pack: pack,
        isRoomMode: isRoomMode,
        isThinking: isThinking,
        isRateLimited429: isRateLimited429,
        isComposerFocused: isComposerFocused,
        hasDraftText: hasDraftText,
        whisperPeekProgress: whisperPeekProgress,
        overlaysBlocking: overlaysBlocking,
        animationsDisabled: animationsDisabled,
      );

      // Room idle -> idleSit
      controller.syncInput(makeInput());
      expect(controller.state.composerVisible, isTrue);
      expect(controller.state.composerClip?.slot, PdaMascotSlot.idleSit);
      expect(controller.state.clipAtRim, isFalse);

      // Studio unfocused idle -> hidden
      controller.syncInput(makeInput(isRoomMode: false));
      expect(controller.state.composerVisible, isFalse);

      // Focused without draft -> stealthPeek clipped at rim
      controller.syncInput(makeInput(isRoomMode: false, isComposerFocused: true));
      expect(controller.state.composerVisible, isTrue);
      expect(controller.state.composerClip?.slot, PdaMascotSlot.stealthPeek);
      expect(controller.state.clipAtRim, isTrue);

      // Focused with draft text -> watchTyping draping rim
      controller.syncInput(
        makeInput(isComposerFocused: true, hasDraftText: true),
      );
      expect(controller.state.composerClip?.slot, PdaMascotSlot.watchTyping);
      expect(controller.state.clipAtRim, isFalse);

      // Thinking overrides watchTyping -> thinkingTea
      controller.syncInput(
        makeInput(isComposerFocused: true, hasDraftText: true, isThinking: true),
      );
      expect(controller.state.composerClip?.slot, PdaMascotSlot.thinkingTea);

      // Bottom overscroll overrides thinkingTea -> 1:1 stealthPeek
      controller.syncInput(
        makeInput(isThinking: true, whisperPeekProgress: 0.65),
      );
      expect(controller.state.composerClip?.slot, PdaMascotSlot.stealthPeek);
      expect(controller.state.overscrollPeekT, closeTo(0.65, 1e-6));
      expect(controller.state.clipAtRim, isTrue);

      // Tap #1 -> bounce only; Tap #2 inside burst window -> tailPoked429
      controller.syncInput(makeInput());
      controller.registerTap();
      expect(controller.state.tapBounceEpoch, 1);
      expect(controller.state.pokeShakeEpoch, 0);
      expect(controller.state.composerClip?.slot, PdaMascotSlot.idleSit);

      now = now.add(const Duration(milliseconds: 300));
      controller.registerTap();
      expect(controller.state.tapBounceEpoch, 2);
      expect(controller.state.pokeShakeEpoch, 1);
      expect(controller.state.composerClip?.slot, PdaMascotSlot.tailPoked429);

      // Cooldown expires cleanly back to idleSit
      expect(scheduledTimers, hasLength(1));
      scheduledTimers.last.fire();
      expect(controller.state.composerClip?.slot, PdaMascotSlot.idleSit);

      // HTTP 429 rising edge activates tailPoked429
      controller.syncInput(makeInput(isRateLimited429: true));
      expect(controller.state.composerClip?.slot, PdaMascotSlot.tailPoked429);

      // Overlays hide mascot immediately
      controller.syncInput(makeInput(overlaysBlocking: true));
      expect(controller.state.composerVisible, isFalse);

      // Reduced motion clears everything and cancels active cooldown timer
      controller.syncInput(makeInput(animationsDisabled: true));
      expect(controller.state, PdaMascotResolvedState.hidden);
      expect(scheduledTimers.last.isActive, isFalse);
    });

    test('triggers curtainTug once per uiModeTransitionEpoch and handles controller-swap reset', () async {
      final pda = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(pda.dispose);

      expect(pda.uiModeTransitionEpoch.value, 0);
      await pda.setUiModeFromMcp(mode: 'studio');
      expect(pda.uiModeTransitionEpoch.value, 1);

      // No-op repeat does not advance epoch.
      await pda.setUiModeFromMcp(mode: 'studio');
      expect(pda.uiModeTransitionEpoch.value, 1);

      await pda.setUiMode('room', isManual: true);
      expect(pda.uiModeTransitionEpoch.value, 2);

      final scheduledTimers = <_FakeOneShotTimer>[];
      final pack = _syntheticPack();
      final mascot = PdaMascotController(
        timerFactory: (duration, cb) {
          final timer = _FakeOneShotTimer(duration, cb);
          scheduledTimers.add(timer);
          return timer;
        },
      );
      addTearDown(mascot.dispose);
      mascot.syncInput(
        PdaMascotStageInput(
          pack: pack,
          isRoomMode: true,
          isThinking: false,
          isRateLimited429: false,
          isComposerFocused: false,
          hasDraftText: false,
          whisperPeekProgress: 0.0,
          overlaysBlocking: false,
          animationsDisabled: false,
        ),
      );

      mascot.observeUiModeEpoch(2);
      expect(mascot.state.curtainTugActive, isTrue);
      expect(mascot.state.curtainTugEpoch, 1);
      // Single-character invariant: composer mascot hides while top curtain
      // actor is on stage so two instances never appear simultaneously.
      expect(mascot.state.composerVisible, isFalse);

      // Same epoch is idempotent.
      mascot.observeUiModeEpoch(2);
      expect(mascot.state.curtainTugEpoch, 1);

      expect(scheduledTimers, hasLength(1));
      scheduledTimers.single.fire();
      expect(mascot.state.curtainTugActive, isFalse);
      expect(mascot.state.composerVisible, isTrue);

      // Swapping to a fresh PdaController resets the observed epoch baseline.
      mascot.resetObservedUiModeEpoch(0);
      mascot.observeUiModeEpoch(1);
      expect(mascot.state.curtainTugActive, isTrue);
      expect(mascot.state.curtainTugEpoch, 2);
      scheduledTimers.last.fire();
      expect(mascot.state.curtainTugActive, isFalse);

      expect(PdaMascotController.isRateLimitSummary('HTTP 429 Too Many Requests'), isTrue);
      expect(PdaMascotController.isRateLimitSummary('rate_limit exceeded'), isTrue);
      expect(PdaMascotController.isRateLimitSummary('Completed in 4290ms'), isFalse);
    });
  });
}
