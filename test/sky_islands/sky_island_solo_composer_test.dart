import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_audio_bridge.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_settings_constellation.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_mobile/ui/widgets/composer_attachments.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/async_test_helpers.dart';
import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

final class _FakeSoloAttachmentPicker implements PdaAttachmentPicker {
  PdaAttachmentPickResult photosResult = const PdaAttachmentPickResult();
  PdaAttachmentPickResult cameraResult = const PdaAttachmentPickResult();
  PdaAttachmentPickResult filesResult = const PdaAttachmentPickResult();
  final List<PdaAttachmentSource> pickedSources = <PdaAttachmentSource>[];

  @override
  Future<PdaAttachmentPickResult> pickImages({String? stagingDir}) async {
    pickedSources.add(PdaAttachmentSource.photos);
    return photosResult;
  }

  @override
  Future<PdaAttachmentPickResult> capturePhoto({String? stagingDir}) async {
    pickedSources.add(PdaAttachmentSource.camera);
    return cameraResult;
  }

  @override
  Future<PdaAttachmentPickResult> pickFiles({String? stagingDir}) async {
    pickedSources.add(PdaAttachmentSource.files);
    return filesResult;
  }
}

Widget _wrapSoloChatApp({
  required PdaController controller,
  required String sessionId,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
  double textScale = 1.0,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: ChatScreen(
        controller: controller,
        nodeId: kLocalPhoneNodeId,
        sessionId: sessionId,
      ),
    ),
  );
}

Future<
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    _FakeSoloAttachmentPicker picker,
    PdaController controller,
  })
>
_createSoloRig({
  String sessionId = 'sess-solo-1',
  String uiMode = PdaSettings.uiModeStudio,
  String status = 'idle',
  bool spatialWorkspaceEnabled = true,
  List<Map<String, Object?>> entries = const <Map<String, Object?>>[],
}) async {
  final dir = Directory.systemTemp.createTempSync('solo_composer_test_');
  final voiceFile = File('${dir.path}/clip.m4a')
    ..writeAsBytesSync(List<int>.filled(512, 7));
  final photoFile = File('${dir.path}/frame.png')
    ..writeAsBytesSync(<int>[137, 80, 78, 71]);

  final harness = FakeLocalEngineHarness(supportDir: dir);
  final bridge = FakeVoiceAudioBridge(
    stopRecordingArtifact: VoiceRecordingArtifact(
      localPath: voiceFile.path,
      codec: 'aac',
      mimeType: 'audio/mp4',
      durationMs: 2400,
      byteSize: 512,
      sha256: 'aabbccddeeff0011',
      waveformPeaks: const <int>[20, 50, 80, 60, 40],
    ),
  );
  final picker = _FakeSoloAttachmentPicker()
    ..photosResult = PdaAttachmentPickResult(
      items: <PdaPendingAttachment>[
        PdaPendingAttachment(
          id: 'att-photo-1',
          kind: 'image',
          displayName: 'frame.png',
          mimeType: 'image/png',
          byteSize: 4,
          localPath: photoFile.path,
        ),
      ],
    )
    ..cameraResult = PdaAttachmentPickResult(
      items: <PdaPendingAttachment>[
        PdaPendingAttachment(
          id: 'att-cam-1',
          kind: 'image',
          displayName: 'camera.png',
          mimeType: 'image/png',
          byteSize: 4,
          localPath: photoFile.path,
        ),
      ],
    );

  final voiceStore = PdaVoiceStore(directoryProvider: () async => dir);
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        uiMode: uiMode,
        spatialWorkspaceEnabled: spatialWorkspaceEnabled,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: voiceStore,
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    attachmentPicker: picker,
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  controller.mirrorStore.handleSessionSnapshot(
    wireSnapshotEnvelope(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      seq: 1,
      title: 'Solo Composer Session',
      status: status,
      entries: entries,
    ),
  );

  return (
    dir: dir,
    harness: harness,
    bridge: bridge,
    picker: picker,
    controller: controller,
  );
}

void main() {
  group('Pillar 2 · Finite Async / Gesture Fault Matrix', () {
    testWidgets(
      'Zero resting controls, Top Crown opacity firms when SETTINGS opens, and Studio/Room morphology radii match spec',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(uiMode: PdaSettings.uiModeStudio);
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-solo-1',
            brightness: Brightness.dark,
          ),
        );
        await tester.pumpAndSettle();

        // Zero resting controls anywhere on the bottom composer island.
        expect(find.byIcon(Icons.add_rounded), findsNothing);
        expect(find.byIcon(Icons.mic_none_rounded), findsNothing);
        expect(find.byIcon(Icons.mic_rounded), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
          findsNothing,
        );

        // Studio chamfered-rect radius + airy dark resting opacity (0.60).
        final islandSurface = tester.widget<SkyIslandSurface>(
          find.byKey(const ValueKey<String>('solo-composer-island')),
        );
        expect(islandSurface.radius, SkyIslandTokens.composerStudioRadius);
        expect(islandSurface.opacity, SkyIslandTokens.surfaceOpacityCrownDark);

        // Top Crown rests at 0.60 dark and firms to 0.80 dark when SETTINGS opens.
        final crownSurfaceFinder = find.descendant(
          of: find.byType(ChatFloatingHeader),
          matching: find.byType(SkyIslandSurface),
        );
        final crownSurface = tester.widget<SkyIslandSurface>(crownSurfaceFinder);
        expect(crownSurface.opacity, SkyIslandTokens.surfaceOpacityCrownDark);
        expect(
          crownSurface.frostedBlurSigma,
          SkyIslandTokens.frostedBlurSigmaChrome,
        );
        expect(
          islandSurface.frostedBlurSigma,
          SkyIslandTokens.frostedBlurSigmaChrome,
        );
        expect(
          find.descendant(
            of: find.byType(ChatFloatingHeader),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('solo-composer-island')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<SkyIslandSurface>(crownSurfaceFinder).opacity,
          SkyIslandTokens.surfaceOpacityActiveDark,
        );
        // Settings Constellation tiles stay zero-blur 120Hz (no BackdropFilter).
        expect(
          find.descendant(
            of: find.byType(SkyIslandSettingsConstellation),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
        );

        // Switch to Room mode -> capsule radius (24dp).
        await rig.controller.setUiMode(PdaSettings.uiModeRoom);
        await tester.pumpAndSettle();
        final roomIsland = tester.widget<SkyIslandSurface>(
          find.byKey(const ValueKey<String>('solo-composer-island')),
        );
        expect(roomIsland.radius, SkyIslandTokens.composerRoomRadius);
      },
    );

    testWidgets(
      'Light mode uses neutral frosted glass hairline, zero dark underside lip, and status-bar scrim protecting topInset + 14dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(sessionId: 'sess-light-glass');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-light-glass',
            brightness: Brightness.light,
          ),
        );
        await tester.pumpAndSettle();

        // Inspect actual SkyIslandRimBevelPainter & exterior shadow painter on
        // the frosted composer island (zero dark underside lip, exterior-cutout
        // neutral diffused ambient shadows, zero accent glow behind BackdropFilter).
        final composerCustomPaints = tester.widgetList<CustomPaint>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('solo-composer-island')),
            matching: find.byType(CustomPaint),
          ),
        );
        final rimPainter = composerCustomPaints
            .map((cp) => cp.foregroundPainter)
            .whereType<SkyIslandRimBevelPainter>()
            .single;
        expect(rimPainter.rendersUndersideLip, isFalse);

        final exteriorShadowPainter = composerCustomPaints
            .map((cp) => cp.painter)
            .whereType<SkyIslandFrostedExteriorShadowPainter>()
            .single;
        expect(exteriorShadowPainter.shadows, hasLength(2));
        expect(
          exteriorShadowPainter.shadows.first.blurRadius,
          inInclusiveRange(18.0, 22.0),
        );
        expect(
          exteriorShadowPainter.shadows.first.color.a,
          inInclusiveRange(0.05, 0.09),
        );
        // Outer wrapper of frosted SkyIslandSurface must NOT paint a normal
        // BoxDecoration shadow behind BackdropFilter.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('solo-composer-island')),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Container &&
                  w.decoration is BoxDecoration &&
                  ((w.decoration! as BoxDecoration).boxShadow?.isNotEmpty ??
                      false),
            ),
          ),
          findsNothing,
        );

        // Status-bar protection scrim covers topInset + 14dp.
        final scrimFinder = find.byKey(
          const ValueKey<String>('sky-top-crown-status-scrim'),
        );
        expect(scrimFinder, findsOneWidget);
        final topInset = MediaQuery.paddingOf(
          tester.element(scrimFinder),
        ).top;
        expect(topInset, greaterThan(0.0));
        expect(
          tester.getSize(scrimFinder).height,
          closeTo(topInset + SkyIslandTokens.headerStatusBarScrimBleed, 0.5),
        );
      },
    );

    testWidgets(
      '4-way compass: right-swipe Send (idle), 2-stage Queue vs Steer (running), quiet send glyph long-press Steer, and zero timeline rebuilds during drag',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(
          sessionId: 'sess-compass-send',
          status: 'idle',
        );
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-compass-send',
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(
          const ValueKey<String>('solo-composer-text-field'),
        );
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );

        // 1. Idle right-swipe sends with zero ChatScreen timeline rebuilds during drag.
        await tester.enterText(fieldFinder, 'Launch via right swipe');
        await tester.pumpAndSettle();
        final buildsBeforeDrag = ChatScreen.debugTimelineBuildCount;

        final start = tester.getCenter(islandFinder) - const Offset(50, 0);
        final swipeIdle = await tester.startGesture(start);
        for (var i = 0; i < 6; i++) {
          await swipeIdle.moveBy(const Offset(16, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        // 120Hz zero-rebuild guarantee during active compass translation!
        expect(ChatScreen.debugTimelineBuildCount, buildsBeforeDrag);
        await swipeIdle.up();
        await tester.pumpAndSettle();

        List<HubEnvelope> sentPrompts() => rig.harness.sent
            .where((e) => e.type == HubMessageType.promptSend)
            .toList();
        expect(sentPrompts(), hasLength(1));
        expect(sentPrompts().last.payload['prompt'], 'Launch via right swipe');
        expect(sentPrompts().last.payload['dispatchMode'], 'normal');

        // 2. Running state -> Ephemeral Stop Pebble springs out + Stage-1 Queue vs Stage-2 Steer.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-compass-send',
            seq: 2,
            status: 'running',
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
          findsOneWidget,
        );

        // Stage-1 right swipe -> Queue (`normal`).
        await tester.enterText(fieldFinder, 'Stage 1 queued prompt');
        await tester.pump(const Duration(milliseconds: 200));
        final swipeQ = await tester.startGesture(
          tester.getCenter(islandFinder) - const Offset(60, 0),
        );
        for (var i = 0; i < 4; i++) {
          await swipeQ.moveBy(const Offset(18, 0));
          await tester.pump(const Duration(milliseconds: 24));
        }
        await swipeQ.up();
        await tester.pump(const Duration(milliseconds: 350));
        expect(sentPrompts(), hasLength(2));
        expect(sentPrompts().last.payload['prompt'], 'Stage 1 queued prompt');
        expect(sentPrompts().last.payload['dispatchMode'], 'normal');

        // Stage-2 deliberate deep right swipe -> Steer (`steer`)!
        await tester.enterText(fieldFinder, 'Stage 2 urgent steer');
        await tester.pump(const Duration(milliseconds: 200));
        final swipeSteer = await tester.startGesture(
          tester.getCenter(islandFinder) - const Offset(100, 0),
        );
        for (var i = 0; i < 11; i++) {
          await swipeSteer.moveBy(const Offset(18, 0));
          await tester.pump(const Duration(milliseconds: 45));
        }
        expect(find.text('STEER ⚡'), findsOneWidget);
        await swipeSteer.up();
        await tester.pump(const Duration(milliseconds: 350));
        expect(sentPrompts(), hasLength(3));
        expect(sentPrompts().last.payload['prompt'], 'Stage 2 urgent steer');
        expect(sentPrompts().last.payload['dispatchMode'], 'steer');

        // Quiet send glyph long-press while running -> Steer fallback.
        await tester.enterText(fieldFinder, 'Long-press steer fallback');
        await tester.pump(const Duration(milliseconds: 200));
        await tester.longPress(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(sentPrompts(), hasLength(4));
        expect(sentPrompts().last.payload['dispatchMode'], 'steer');

        // Tap Stop Pebble -> sends prompt.cancel.
        await tester.tap(
          find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
        );
        await tester.pump();
        expect(
          rig.harness.sent.any((e) => e.type == HubMessageType.promptCancel),
          isTrue,
        );
      },
    );

    testWidgets(
      'Left-swipe open-sky 3-shard constellation supports zero-lift glide-release and tap selection',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(sessionId: 'sess-attach-glide');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-attach-glide',
          ),
        );
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final start = tester.getCenter(islandFinder) + const Offset(40, 0);

        // Zero-lift glide: swipe left to bloom shards -> glide straight onto CAMERA -> release!
        final glide = await tester.startGesture(start);
        for (var i = 0; i < 4; i++) {
          await glide.moveBy(const Offset(-20, 0));
          await tester.pump(const Duration(milliseconds: 24));
        }
        await tester.pump(const Duration(milliseconds: 60));
        final cameraShard = find.byKey(
          const ValueKey<String>('attach-shard-camera'),
        );
        expect(cameraShard, findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('attach-shard-photos')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('attach-shard-files')),
          findsOneWidget,
        );

        await glide.moveTo(tester.getCenter(cameraShard));
        await tester.pump(const Duration(milliseconds: 24));
        await glide.up();
        await tester.pumpAndSettle();

        expect(rig.picker.pickedSources, equals(<PdaAttachmentSource>[PdaAttachmentSource.camera]));
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Upward swipe lifts draft continuously into floating capsule, clears composer, and restores text on drop back or swallows into Black Hole',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(sessionId: 'sess-draft-lift');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-draft-lift',
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(
          const ValueKey<String>('solo-composer-text-field'),
        );
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );

        // 1. Lift draft mid-air -> clears composer, preserves focus (keyboard stays
        //    stable with zero transparent blink), springs composer back smoothly,
        //    and parks floating workspace capsule.
        await tester.tap(fieldFinder);
        await tester.enterText(fieldFinder, 'Long architectural draft to park');
        await tester.pumpAndSettle();
        final focusNode = tester.widget<TextField>(fieldFinder).focusNode!;
        expect(focusNode.hasFocus, isTrue);

        final composerState = tester.state<SkyIslandSoloComposerState>(
          find.byType(SkyIslandSoloComposer),
        );
        var sawSmoothSpringOnLift = false;
        final lift1 = await tester.startGesture(tester.getCenter(islandFinder));
        for (var i = 0; i < 8; i++) {
          await lift1.moveBy(const Offset(0, -28));
          await tester.pump(const Duration(milliseconds: 16));
          if (composerState.isReboundAnimatingForTesting) {
            sawSmoothSpringOnLift = true;
          }
        }
        // Focus MUST remain active mid-drag and after handoff!
        expect(focusNode.hasFocus, isTrue);
        expect(sawSmoothSpringOnLift, isTrue);
        await lift1.up();
        await tester.pumpAndSettle();

        expect(focusNode.hasFocus, isTrue);
        expect(tester.widget<TextField>(fieldFinder).controller?.text, isEmpty);
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

        // Drag floating draft capsule back down onto empty composer -> restores exact text!
        final dropBack = await tester.startGesture(
          tester.getCenter(find.byType(FreeFloatingIslandCard)),
        );
        await dropBack.moveTo(tester.getCenter(islandFinder));
        await tester.pump(const Duration(milliseconds: 24));
        await dropBack.up();
        await tester.pumpAndSettle();

        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(
          tester.widget<TextField>(fieldFinder).controller?.text,
          'Long architectural draft to park',
        );

        // 2. Lift draft again and drag directly into bottom-right Singularity -> swallowed into Black Hole!
        final lift2 = await tester.startGesture(tester.getCenter(islandFinder));
        for (var i = 0; i < 5; i++) {
          await lift2.moveBy(const Offset(0, -24));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await lift2.moveTo(const Offset(345, 725));
        await tester.pump(const Duration(milliseconds: 24));
        await lift2.up();
        await tester.pumpAndSettle();

        expect(rig.controller.singularityWorkspace.totalCardCount, 1);
      },
    );

    testWidgets(
      'Border long-press protects inner text Paste/Select, stages Voice Capsule Chip in hands-free mode, and bundles voice + photo + text into one multimodal turn',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(sessionId: 'sess-voice-bundle');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-voice-bundle',
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(
          const ValueKey<String>('solo-composer-text-field'),
        );
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );

        // 1. While focused/typing, inner long-press does NOT trigger voice recording.
        await tester.tap(fieldFinder);
        await tester.enterText(fieldFinder, 'Typing note');
        await tester.pumpAndSettle();

        final innerHold = await tester.startGesture(
          tester.getCenter(islandFinder),
        );
        await tester.pump(const Duration(milliseconds: 240));
        expect(rig.bridge.startRecordingCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
        await innerHold.up();
        await tester.pumpAndSettle();

        // 2. Border long-press on outer 12dp rim (clear of the active caret's
        //    native TextSelectionToolbar/handle, send glyph, and 24dp screen
        //    edges) DOES trigger voice!
        final islandRect = tester.getRect(islandFinder);
        final rimPoint = Offset(islandRect.right - 56.0, islandRect.bottom - 4.0);
        final rimHold = await tester.startGesture(rimPoint);
        await tester.pump(const Duration(milliseconds: 210));
        expect(rig.bridge.startRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsOneWidget,
        );
        // Exterior acoustic halo wraps the frosted island while recording, and
        // interior quiet status copy + timer sit cleanly inside the island.
        final halo = tester.widget<SkyIslandAcousticHalo>(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-halo')),
        );
        expect(halo.active, isTrue);
        expect(
          find.descendant(
            of: islandFinder,
            matching: find.byKey(const ValueKey<String>('voice-recorder-timer')),
          ),
          findsOneWidget,
        );

        // Slide up to lock Hands-Free Mode -> release -> tap ribbon to stage Voice Capsule Chip!
        await rimHold.moveBy(const Offset(0, -80));
        await tester.pump();
        await rimHold.up();
        await tester.pump();
        expect(rig.bridge.stopRecordingCalls, 0);

        await tester.tap(islandFinder);
        await tester.pumpAndSettle();

        expect(rig.bridge.stopRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('staged-voice-capsule-chip')),
          findsOneWidget,
        );

        // Toggle preview playback on the staged Voice Capsule Chip.
        await tester.tap(
          find.byKey(const ValueKey<String>('staged-voice-play-button')),
        );
        await tester.pump();
        expect(rig.bridge.playAudioCalls, 1);

        // Swipe left to pair a photo attachment with the staged voice clip + companion text!
        await tester.drag(islandFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('attach-shard-photos')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsOneWidget,
        );

        // Swipe right to send voice + photo + companion text together in ONE multimodal turn!
        var voicePersisted = false;
        void onVoicePersisted() {
          if (rig.controller.voiceStore.allRecords.isNotEmpty) {
            voicePersisted = true;
          }
        }
        rig.controller.voiceStore.addListener(onVoicePersisted);
        addTearDown(
          () => rig.controller.voiceStore.removeListener(onVoicePersisted),
        );

        final sendSwipe = await tester.startGesture(
          tester.getCenter(islandFinder) - const Offset(60, 0),
        );
        for (var i = 0; i < 5; i++) {
          await sendSwipe.moveBy(const Offset(20, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await sendSwipe.up();
        await pumpUntil(
          tester,
          () =>
              voicePersisted &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty,
          reason: 'multimodal voice turn did not finish persisting and settling',
        );
        await tester.pumpAndSettle();

        final promptSend = rig.harness.sent.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        final wireAttachments =
            (promptSend.payload['attachments'] as List<Object?>?) ??
            const <Object?>[];
        expect(wireAttachments, hasLength(2));
        expect(
          wireAttachments.any(
            (a) => (a! as Map<Object?, Object?>)['displayName'] == 'frame.png',
          ),
          isTrue,
        );
        expect(
          wireAttachments.any(
            (a) => (a! as Map<Object?, Object?>)['mimeType'] == 'audio/mp4',
          ),
          isTrue,
        );
        expect(promptSend.payload['prompt'], contains('Typing note'));
        expect(
          find.byKey(const ValueKey<String>('staged-voice-capsule-chip')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Hardening: live PCM ticks cause zero ChatScreen timeline rebuilds, Stop Pebble preserves state across isRunning toggle, and failed staged voice send preserves file & chip',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createSoloRig(sessionId: 'sess-hardening');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) {
            try {
              rig.dir.deleteSync(recursive: true);
            } on FileSystemException {
              // Ignore transient Windows file lock during test temp cleanup.
            }
          }
        });

        await tester.pumpWidget(
          _wrapSoloChatApp(
            controller: rig.controller,
            sessionId: 'sess-hardening',
          ),
        );
        await tester.pumpAndSettle();

        // 1. Stop Pebble state instance stays mounted across idle <-> running toggle.
        final pebbleStateBefore = tester.state(find.byType(SkyIslandStopPebble));
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-hardening',
            seq: 2,
            status: 'running',
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          identical(
            tester.state(find.byType(SkyIslandStopPebble)),
            pebbleStateBefore,
          ),
          isTrue,
        );

        // Return to idle for voice test.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-hardening',
            seq: 3,
            status: 'idle',
          ),
        );
        await tester.pumpAndSettle();

        // 2. Live PCM waveform frames rebuild ONLY composer (0 timeline rebuilds).
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final hold = await tester.startGesture(tester.getCenter(islandFinder));
        await tester.pump(const Duration(milliseconds: 210));
        expect(rig.bridge.startRecordingCalls, 1);

        final timelineBuildsDuringVoice = ChatScreen.debugTimelineBuildCount;
        for (var i = 1; i <= 6; i++) {
          rig.bridge.emitPcm(
            VoicePcmFrame(
              pcm: Uint8List.fromList(const <int>[0, 1, 2, 3]),
              peak: 30 + i * 10,
              elapsedMs: i * 500,
            ),
          );
          await tester.pump(const Duration(milliseconds: 32));
        }
        expect(ChatScreen.debugTimelineBuildCount, timelineBuildsDuringVoice);

        // Lock hands-free -> tap to stage voice clip.
        await hold.moveBy(const Offset(0, -80));
        await tester.pump();
        await hold.up();
        await tester.pump();
        await tester.tap(islandFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('staged-voice-capsule-chip')),
          findsOneWidget,
        );

        // 3. Transient send failure preserves BOTH the staged chip and backing audio file.
        final clipPath = rig.bridge.stopRecordingArtifact!.localPath;
        expect(File(clipPath).existsSync(), isTrue);
        rig.harness.customHandler = (env) {
          if (env.type == HubMessageType.promptSend) {
            rig.harness.emit(<String, Object?>{
              'version': 1,
              'id': 'err_${env.id}',
              'type': HubMessageType.error,
              'timestamp': DateTime.now().toUtc().toIso8601String(),
              'nodeId': kLocalPhoneNodeId,
              'correlationId': env.id,
              'payload': const <String, Object?>{
                'code': 'transient_error',
                'message': 'simulated_transient_error',
              },
            });
          }
        };

        await tester.tap(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
        );
        await pumpUntil(
          tester,
          () =>
              rig.harness.sent.any((e) => e.type == HubMessageType.promptSend) &&
              find.byType(CircularProgressIndicator).evaluate().isEmpty,
          reason: 'failed staged voice send did not finish error rollback',
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('staged-voice-capsule-chip')),
          findsOneWidget,
        );
        expect(File(clipPath).existsSync(), isTrue);
      },
    );
  });

  group('Pillar 3 · Narrow 360x792 Light & Dark Gate (1.35x Text Scale & Reduced Motion)', () {
    for (final brightness in const <Brightness>[Brightness.light, Brightness.dark]) {
      for (final uiMode in const <String>[PdaSettings.uiModeRoom, PdaSettings.uiModeStudio]) {
        testWidgets(
          '360x792 ${brightness.name} $uiMode gate passes zero overflow, airy resting opacity, and zero idle tickers',
          (tester) async {
            useNarrowPhoneViewport(tester);
            final rig = await _createSoloRig(
              sessionId: 'sess-gate-${brightness.name}-$uiMode',
              uiMode: uiMode,
              status: 'running',
            );
            addTearDown(() {
              PaintingBinding.instance.imageCache.clear();
              rig.controller.dispose();
              rig.bridge.dispose();
              rig.harness.dispose();
              if (rig.dir.existsSync()) {
                try {
                  rig.dir.deleteSync(recursive: true);
                } on FileSystemException {
                  // Ignore transient Windows file lock during test temp cleanup.
                }
              }
            });

            await tester.pumpWidget(
              _wrapSoloChatApp(
                controller: rig.controller,
                sessionId: 'sess-gate-${brightness.name}-$uiMode',
                brightness: brightness,
                disableAnimations: true,
                textScale: 1.35,
              ),
            );
            await tester.pumpAndSettle();

            final islandSurface = tester.widget<SkyIslandSurface>(
              find.byKey(const ValueKey<String>('solo-composer-island')),
            );
            expect(
              islandSurface.opacity,
              brightness == Brightness.dark
                  ? SkyIslandTokens.surfaceOpacityCrownDark
                  : SkyIslandTokens.surfaceOpacityCrownLight,
            );
            expect(
              find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            expect(tester.binding.transientCallbackCount, 0);
          },
        );
      }
    }
  });
}
