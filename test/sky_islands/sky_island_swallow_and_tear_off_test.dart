import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/home/home_omnibar.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_composer_intake.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tear_off_chip.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/widgets/composer_attachments.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';

Widget _wrapHarness({
  required Widget child,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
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
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          disableAnimations: disableAnimations,
        ),
        child: inner!,
      ),
      home: Scaffold(body: child),
    ),
  );
}

PdaStagedVoiceClip _sampleVoiceClip({String id = 'staged-v1'}) =>
    PdaStagedVoiceClip(
      previewVoiceId: id,
      artifact: const VoiceRecordingArtifact(
        localPath: '/tmp/sample.m4a',
        codec: 'aac',
        mimeType: 'audio/mp4',
        durationMs: 3200,
        byteSize: 1024,
        sha256: 'deadbeef',
        waveformPeaks: <int>[25, 65, 85, 50, 35],
      ),
      transcript: 'Voice check',
      transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
    );

WorkspaceCardItem _sampleSessionRef({
  String id = 'node-1::sess-1::ref',
  String title = 'Alpha Session',
}) => WorkspaceCardItem(
  id: id,
  nodeId: 'node-1',
  sessionId: 'sess-1',
  sessionTitle: title,
  entryId: 'ref',
  role: 'session',
  title: title,
  preview: 'Session summary',
  fullText: 'Session summary',
  kind: WorkspaceCardKind.session,
);

PdaPendingAttachment _sampleAttachment({
  required String id,
  String kind = 'image',
  String name = 'photo.png',
  PdaAttachmentUploadStatus status = PdaAttachmentUploadStatus.ready,
}) => PdaPendingAttachment(
  id: id,
  kind: kind,
  displayName: name,
  mimeType: kind == 'image' ? 'image/png' : 'application/pdf',
  byteSize: 2048,
  localPath: '',
  uploadStatus: status,
);

void main() {
  group('Composer & Home Omnibar Swallow-In Mouth Dilation', () {
    testWidgets(
      'SkyIslandSoloComposer dilates upward when armed and runs swallow rebound across all 4 intake paths with zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playback.dispose();
        });

        var isDropArmed = false;
        var swallowEpoch = 0;
        var hasPendingAttachments = false;
        var hasContextStrips = false;
        PdaStagedVoiceClip? stagedVoice;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapHarness(
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                final roomStyle = RoomStyle.fromPack(
                  null,
                  brightness: Theme.of(context).brightness,
                );
                final surface = context.surfaceThemeFor(
                  isRoomMode: false,
                  roomStyle: roomStyle,
                );
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: SkyIslandSoloComposer(
                    surface: surface,
                    roomStyle: roomStyle,
                    isRoomMode: false,
                    textController: textController,
                    focusNode: focusNode,
                    isFocused: false,
                    isRunning: false,
                    isSending: false,
                    isPickingAttachment: false,
                    hasPendingAttachments: hasPendingAttachments,
                    inSideBranch: false,
                    inShellMode: false,
                    shellMode: PdaComposerShellMode.none,
                    hintText: 'Ask anything…',
                    voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playback,
                    stagedVoiceClip: stagedVoice,
                    hasContextStrips: hasContextStrips,
                    isDropTargetArmed: isDropArmed,
                    swallowPulseEpoch: swallowEpoch,
                    onPickAttachmentSource: (_) {},
                    onSend: ({dispatchModeOverride}) {},
                    onStop: () {},
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () {},
                    onVoiceSend: () {},
                    onVoiceStageClip: () {},
                    onVoiceLockHandsFree: () {},
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final restingHeight = tester.getSize(islandFinder).height;
        final composerState = tester.state<SkyIslandComposerIntakeState>(
          find.descendant(
            of: find.byType(SkyIslandSoloComposer),
            matching: find.byType(SkyIslandComposerIntake),
          ),
        );
        expect(composerState.mouthOpenProgressForTesting, 0.0);
        expect(composerState.isAnyTickerActiveForTesting, isFalse);

        // Arm drop target -> mouth dilates upward (+16dp lip & bottomCenter scale).
        setHostState(() => isDropArmed = true);
        await tester.pumpAndSettle();

        final armedHeight = tester.getSize(islandFinder).height;
        expect(
          armedHeight - restingHeight,
          closeTo(SkyIslandTokens.composerMouthDilationPadTop, 1.5),
        );
        expect(composerState.mouthOpenProgressForTesting, 1.0);
        expect(composerState.isAnyTickerActiveForTesting, isFalse);

        final scaleTransform = tester.widget<Transform>(
          find.byKey(const ValueKey<String>('composer-intake-scale-transform')),
        );
        expect(scaleTransform.alignment, Alignment.bottomCenter);
        expect(
          scaleTransform.transform.storage[0],
          closeTo(SkyIslandTokens.composerMouthDilationScaleX, 0.01),
        );
        expect(
          scaleTransform.transform.storage[5],
          closeTo(SkyIslandTokens.composerMouthDilationScaleY, 0.01),
        );

        // Path 1: Floating quote card lands (drop disarms + quote strip + epoch).
        setHostState(() {
          isDropArmed = false;
          hasContextStrips = true;
          swallowEpoch++;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(composerState.isSwallowAnimatingForTesting, isTrue);
        expect(composerState.swallowTriggerCountForTesting, 1);
        await tester.pumpAndSettle();
        expect(composerState.isAnyTickerActiveForTesting, isFalse);

        // Path 2: Newly picked attachment lands.
        setHostState(() {
          hasPendingAttachments = true;
          swallowEpoch++;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(composerState.isSwallowAnimatingForTesting, isTrue);
        expect(composerState.swallowTriggerCountForTesting, 2);
        await tester.pumpAndSettle();
        expect(composerState.isAnyTickerActiveForTesting, isFalse);

        // Path 3: Newly staged voice clip lands.
        setHostState(() {
          stagedVoice = _sampleVoiceClip();
          swallowEpoch++;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(composerState.isSwallowAnimatingForTesting, isTrue);
        expect(composerState.swallowTriggerCountForTesting, 3);
        await tester.pumpAndSettle();
        expect(composerState.isAnyTickerActiveForTesting, isFalse);

        // Path 4: Restored draft dropped back into composer.
        setHostState(() => swallowEpoch++);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(composerState.isSwallowAnimatingForTesting, isTrue);
        expect(composerState.swallowTriggerCountForTesting, 4);
        await tester.pumpAndSettle();
        expect(composerState.isAnyTickerActiveForTesting, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'HomeOmnibar dilates upward when armed and runs swallow rebound on session-ref & voice intake with zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final searchController = TextEditingController();
        final searchFocusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          searchController.dispose();
          searchFocusNode.dispose();
          playback.dispose();
        });

        var isDropArmed = false;
        var swallowEpoch = 0;
        var refs = <WorkspaceCardItem>[];
        PdaStagedVoiceClip? stagedVoice;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapHarness(
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                final roomStyle = RoomStyle.fromPack(
                  null,
                  brightness: Theme.of(context).brightness,
                );
                final surface = context.surfaceThemeFor(
                  isRoomMode: false,
                  roomStyle: roomStyle,
                );
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: HomeOmnibar(
                    surface: surface,
                    roomStyle: roomStyle,
                    isRoomMode: false,
                    nodes: const <HubNodeInfo>[],
                    target: null,
                    textController: textController,
                    focusNode: focusNode,
                    isFocused: false,
                    isSending: false,
                    isSearchMode: false,
                    searchController: searchController,
                    searchFocusNode: searchFocusNode,
                    isTargetConstellationOpen: false,
                    attachedSessionRefs: refs,
                    voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playback,
                    stagedVoiceClip: stagedVoice,
                    isDropTargetArmed: isDropArmed,
                    swallowPulseEpoch: swallowEpoch,
                    onSend: () {},
                    onEnterSearchMode: () {},
                    onExitSearchMode: () {},
                    onSearchChanged: (_) {},
                    onToggleTargetConstellation: (_) {},
                    onSelectTarget: (_) {},
                    onManageProjects: () {},
                    onRemoveAttachedRef: (_) {},
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () {},
                    onVoiceSend: () {},
                    onVoiceStageClip: () {},
                    onVoiceLockHandsFree: () {},
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final restingHeight = tester.getSize(islandFinder).height;
        final omnibarState = tester.state<SkyIslandComposerIntakeState>(
          find.descendant(
            of: find.byType(HomeOmnibar),
            matching: find.byType(SkyIslandComposerIntake),
          ),
        );
        expect(omnibarState.mouthOpenProgressForTesting, 0.0);

        setHostState(() => isDropArmed = true);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(islandFinder).height - restingHeight,
          closeTo(SkyIslandTokens.composerMouthDilationPadTop, 1.5),
        );
        expect(omnibarState.isAnyTickerActiveForTesting, isFalse);

        // Session-ref dropped -> swallow rebound fires and settles cleanly.
        setHostState(() {
          isDropArmed = false;
          refs = <WorkspaceCardItem>[_sampleSessionRef()];
          swallowEpoch++;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(omnibarState.isSwallowAnimatingForTesting, isTrue);
        expect(omnibarState.swallowTriggerCountForTesting, 1);
        await tester.pumpAndSettle();
        expect(omnibarState.isAnyTickerActiveForTesting, isFalse);

        // Staged voice clip arrives -> swallow rebound fires again cleanly.
        setHostState(() {
          stagedVoice = _sampleVoiceClip(id: 'home-v1');
          swallowEpoch++;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(omnibarState.isSwallowAnimatingForTesting, isTrue);
        expect(omnibarState.swallowTriggerCountForTesting, 2);
        await tester.pumpAndSettle();
        expect(omnibarState.isAnyTickerActiveForTesting, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'FreeFloatingIslandCard contracts (~0.90) and leans downward while over armed composer mouth',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final body = SkyIslandBody(
          id: 'float-1',
          card: _sampleSessionRef(id: 'float-1', title: 'Dragged Card'),
          position: const Offset(160, 420),
        )
          ..scale = 1.0
          ..isDragging = true;

        var armed = false;
        late StateSetter setHostState;
        await tester.pumpWidget(
          _wrapHarness(
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                final roomStyle = RoomStyle.fromPack(
                  null,
                  brightness: Theme.of(context).brightness,
                );
                final surface = context.surfaceThemeFor(
                  isRoomMode: false,
                  roomStyle: roomStyle,
                );
                return Center(
                  child: FreeFloatingIslandCard(
                    body: body,
                    surface: surface,
                    isDark: true,
                    isPlayingVoice: false,
                    isComposerDropArmed: armed,
                    onToggleVoice: null,
                    onTapToggleExpand: () {},
                    onDragStart: (_) {},
                    onDragUpdate: (_) {},
                    onDragEnd: (_) {},
                    onDoubleTap: () {},
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final beforeTransforms = tester
            .widgetList<Transform>(
              find.descendant(
                of: find.byType(FreeFloatingIslandCard),
                matching: find.byType(Transform),
              ),
            )
            .toList();
        expect(beforeTransforms.last.transform.storage[0], closeTo(1.0, 0.01));

        setHostState(() => armed = true);
        await tester.pumpAndSettle();

        final afterTransforms = tester
            .widgetList<Transform>(
              find.descendant(
                of: find.byType(FreeFloatingIslandCard),
                matching: find.byType(Transform),
              ),
            )
            .toList();
        // Suction contracts scale to ~0.90 and applies perspective pitch lean.
        expect(afterTransforms.last.transform.storage[0], closeTo(0.90, 0.02));
        expect(afterTransforms.last.transform.storage[11], greaterThan(0.0));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Unified Elastic Tear-Off Dismiss (ZERO Visual × Buttons)', () {
    testWidgets(
      'QuotedContextPill has zero close icons, preserves tap expand/collapse, rebounds short pulls, tears off >= 44dp, and exposes semantic dismiss',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var dismissCount = 0;
        const segments = <QuotedPromptSegment>[
          QuotedPromptSegment(
            source: 'Assistant',
            title: 'Architecture note',
            body: 'Full expanded quote passage for verification.',
          ),
        ];

        await tester.pumpWidget(
          _wrapHarness(
            child: Center(
              child: Builder(
                builder: (context) => QuotedContextPill(
                  segments: segments,
                  isRoomMode: false,
                  roomStyle: RoomStyle.fromPack(
                    null,
                    brightness: Theme.of(context).brightness,
                  ),
                  onDismiss: () => dismissCount++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Zero visual × close buttons.
        expect(find.byIcon(Icons.close), findsNothing);
        expect(find.byIcon(Icons.close_rounded), findsNothing);

        // Tap still expands & collapses preview natively.
        await tester.tap(find.byType(QuotedContextPill));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-expanded-body')),
          findsOneWidget,
        );
        await tester.tap(find.byType(QuotedContextPill));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-expanded-body')),
          findsNothing,
        );

        // Short pull (< 24dp) rebounds without dismissing & leaves zero idle tickers.
        final tearOffFinder = find.byKey(
          const ValueKey<String>('quoted-context-pill-tear-off'),
        );
        final shortDrag = await tester.startGesture(
          tester.getCenter(tearOffFinder),
        );
        await shortDrag.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(const ValueKey<String>('tear-off-release-cue')),
          findsNothing,
        );
        await shortDrag.up();
        await tester.pumpAndSettle();
        expect(dismissCount, 0);
        expect(
          tester
              .state<SkyIslandTearOffChipState>(tearOffFinder)
              .isTickerActiveForTesting,
          isFalse,
        );

        // Pull >= 44dp arms RELEASE TO REMOVE and fires onDismiss on release.
        final dismissDrag = await tester.startGesture(
          tester.getCenter(tearOffFinder),
        );
        await dismissDrag.moveBy(const Offset(0, -52));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(const ValueKey<String>('tear-off-release-cue')),
          findsOneWidget,
        );
        expect(find.text('RELEASE TO REMOVE'), findsOneWidget);
        await dismissDrag.up();
        await tester.pumpAndSettle();
        expect(dismissCount, 1);

        // Accessibility CustomSemanticsAction dismisses cleanly too.
        final semanticsHandle = tester.ensureSemantics();
        try {
          final node = tester.getSemantics(tearOffFinder);
          final customActionIds = node.getSemanticsData().customSemanticsActionIds;
          expect(customActionIds, isNotNull);
          expect(customActionIds, isNotEmpty);
          final owner = tester.renderObject(tearOffFinder).owner!.semanticsOwner!;
          owner.performAction(
            node.id,
            SemanticsAction.customAction,
            customActionIds!.first,
          );
          await tester.pumpAndSettle();
          expect(dismissCount, 2);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'ComposerAttachmentStrip has zero close icons, keeps horizontal scrolling + retry tap intact, and tears off photo & file chips >= 44dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final removed = <String>[];
        final retried = <String>[];
        final items = <PdaPendingAttachment>[
          _sampleAttachment(
            id: 'img-1',
            kind: 'image',
            name: 'shot.png',
            status: PdaAttachmentUploadStatus.failed,
          ),
          _sampleAttachment(
            id: 'file-1',
            kind: 'file',
            name: 'spec.pdf',
          ),
          _sampleAttachment(
            id: 'file-2',
            kind: 'file',
            name: 'architecture-notes-long.pdf',
          ),
          _sampleAttachment(
            id: 'file-3',
            kind: 'file',
            name: 'diagnostics-bundle-extra.pdf',
          ),
        ];

        await tester.pumpWidget(
          _wrapHarness(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: ComposerAttachmentStrip(
                  attachments: items,
                  onRemove: removed.add,
                  onRetry: retried.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.close), findsNothing);
        expect(find.byIcon(Icons.close_rounded), findsNothing);

        // Tap failed image chip still triggers retry cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('retry-attachment-img-1')),
        );
        await tester.pump();
        expect(retried, <String>['img-1']);

        // Purely horizontal drag scrolls the strip instead of tearing off.
        final listFinder = find.byKey(
          const ValueKey<String>('composer-attachment-strip'),
        );
        final listView = tester.widget<ListView>(listFinder);
        expect(listView.scrollDirection, Axis.horizontal);
        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-file-1')),
          const Offset(-140, 0),
        );
        await tester.pumpAndSettle();
        expect(removed, isEmpty);

        // Scroll back to start so img-1 and file-1 are visible, then tear off both.
        await tester.drag(listFinder, const Offset(140, 0));
        await tester.pumpAndSettle();

        // Short pull (< 24dp) on image chip rebounds without dismissing.
        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-img-1')),
          const Offset(0, -18),
        );
        await tester.pumpAndSettle();
        expect(removed, isEmpty);

        // Tear-off >= 44dp on image chip & file chip dismisses cleanly.
        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-img-1')),
          const Offset(0, -56),
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-file-1')),
          const Offset(0, -56),
        );
        await tester.pumpAndSettle();
        expect(removed, <String>['img-1', 'file-1']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SkyIslandStagedVoiceChip has zero close icons, keeps play/pause tap intact, rebounds short pulls, and tears off >= 44dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(playback.dispose);
        var playToggles = 0;
        var removeCount = 0;

        await tester.pumpWidget(
          _wrapHarness(
            child: Center(
              child: SkyIslandStagedVoiceChip(
                clip: _sampleVoiceClip(),
                accentColor: SkyIslandPalette.dark.studioAccent,
                playbackListenable: playback,
                onTogglePlay: () => playToggles++,
                onRemove: () => removeCount++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.close), findsNothing);
        expect(find.byIcon(Icons.close_rounded), findsNothing);

        // Tap toggles play/pause natively.
        await tester.tap(
          find.byKey(const ValueKey<String>('staged-voice-capsule-chip')),
        );
        await tester.pump();
        expect(playToggles, 1);

        // Short pull (< 24dp) does not remove.
        final tearOffFinder = find.byKey(
          const ValueKey<String>('staged-voice-tear-off'),
        );
        await tester.drag(tearOffFinder, const Offset(0, -18));
        await tester.pumpAndSettle();
        expect(removeCount, 0);

        // Tear-off >= 44dp removes cleanly.
        await tester.drag(tearOffFinder, const Offset(0, -54));
        await tester.pumpAndSettle();
        expect(removeCount, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'HomeOmnibar attached session-ref chips have zero close icons, rebound short pulls, and tear off >= 44dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final searchController = TextEditingController();
        final searchFocusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          searchController.dispose();
          searchFocusNode.dispose();
          playback.dispose();
        });

        final removedIds = <String>[];
        final refs = <WorkspaceCardItem>[
          _sampleSessionRef(id: 'ref-a', title: 'Roadmap'),
          _sampleSessionRef(id: 'ref-b', title: 'Incident'),
        ];

        await tester.pumpWidget(
          _wrapHarness(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Builder(
                builder: (context) {
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: Theme.of(context).brightness,
                  );
                  return HomeOmnibar(
                    surface: context.surfaceThemeFor(
                      isRoomMode: false,
                      roomStyle: roomStyle,
                    ),
                    roomStyle: roomStyle,
                    isRoomMode: false,
                    nodes: const <HubNodeInfo>[],
                    target: null,
                    textController: textController,
                    focusNode: focusNode,
                    isFocused: false,
                    isSending: false,
                    isSearchMode: false,
                    searchController: searchController,
                    searchFocusNode: searchFocusNode,
                    isTargetConstellationOpen: false,
                    attachedSessionRefs: refs,
                    voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playback,
                    onSend: () {},
                    onEnterSearchMode: () {},
                    onExitSearchMode: () {},
                    onSearchChanged: (_) {},
                    onToggleTargetConstellation: (_) {},
                    onSelectTarget: (_) {},
                    onManageProjects: () {},
                    onRemoveAttachedRef: removedIds.add,
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () {},
                    onVoiceSend: () {},
                    onVoiceStageClip: () {},
                    onVoiceLockHandsFree: () {},
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('home-omnibar-session-refs-strip'),
            ),
            matching: find.byIcon(Icons.close_rounded),
          ),
          findsNothing,
        );

        final chipA = find.byKey(
          const ValueKey<String>('home-omnibar-ref-tear-off-ref-a'),
        );
        await tester.drag(chipA, const Offset(0, -18));
        await tester.pumpAndSettle();
        expect(removedIds, isEmpty);

        await tester.drag(chipA, const Offset(0, -56));
        await tester.pumpAndSettle();
        expect(removedIds, <String>['ref-a']);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('360x792 Light & Dark Viewport Zero-Overflow Gate', () {
    for (final brightness in <Brightness>[Brightness.dark, Brightness.light]) {
      testWidgets(
        'Armed composer & omnibar with all staged chips render with zero overflow in ${brightness.name} mode',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final chatCtrl = TextEditingController();
          final chatFocus = FocusNode();
          final homeCtrl = TextEditingController();
          final homeFocus = FocusNode();
          final searchCtrl = TextEditingController();
          final searchFocus = FocusNode();
          final playback = ValueNotifier<PdaVoicePlaybackState>(
            PdaVoicePlaybackState.idle,
          );
          addTearDown(() {
            chatCtrl.dispose();
            chatFocus.dispose();
            homeCtrl.dispose();
            homeFocus.dispose();
            searchCtrl.dispose();
            searchFocus.dispose();
            playback.dispose();
          });

          await tester.pumpWidget(
            _wrapHarness(
              brightness: brightness,
              child: Builder(
                builder: (context) {
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: brightness,
                  );
                  final surface = context.surfaceThemeFor(
                    isRoomMode: false,
                    roomStyle: roomStyle,
                  );
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      HomeOmnibar(
                        surface: surface,
                        roomStyle: roomStyle,
                        isRoomMode: false,
                        nodes: const <HubNodeInfo>[],
                        target: null,
                        textController: homeCtrl,
                        focusNode: homeFocus,
                        isFocused: false,
                        isSending: false,
                        isSearchMode: false,
                        searchController: searchCtrl,
                        searchFocusNode: searchFocus,
                        isTargetConstellationOpen: false,
                        attachedSessionRefs: <WorkspaceCardItem>[
                          _sampleSessionRef(),
                        ],
                        voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                        isVoiceStarting: false,
                        voicePlaybackListenable: playback,
                        stagedVoiceClip: _sampleVoiceClip(id: 'gate-home-v'),
                        isDropTargetArmed: true,
                        onSend: () {},
                        onEnterSearchMode: () {},
                        onExitSearchMode: () {},
                        onSearchChanged: (_) {},
                        onToggleTargetConstellation: (_) {},
                        onSelectTarget: (_) {},
                        onManageProjects: () {},
                        onRemoveAttachedRef: (_) {},
                        onVoiceHoldStart: (_) {},
                        onVoicePointerMove: (_) {},
                        onVoicePointerUp: (_) {},
                        onVoicePointerCancel: (_) {},
                        onVoiceCancel: () {},
                        onVoiceSend: () {},
                        onVoiceStageClip: () {},
                        onVoiceLockHandsFree: () {},
                      ),
                      SkyIslandSoloComposer(
                        surface: surface,
                        roomStyle: roomStyle,
                        isRoomMode: false,
                        textController: chatCtrl,
                        focusNode: chatFocus,
                        isFocused: false,
                        isRunning: false,
                        isSending: false,
                        isPickingAttachment: false,
                        hasPendingAttachments: true,
                        inSideBranch: false,
                        inShellMode: false,
                        shellMode: PdaComposerShellMode.none,
                        hintText: 'Ask anything…',
                        voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                        isVoiceStarting: false,
                        voicePlaybackListenable: playback,
                        stagedVoiceClip: _sampleVoiceClip(id: 'gate-chat-v'),
                        hasContextStrips: true,
                        isDropTargetArmed: true,
                        topAccessorySlots: <Widget>[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                            child: QuotedContextPill(
                              segments: const <QuotedPromptSegment>[
                                QuotedPromptSegment(
                                  source: 'Assistant',
                                  title: 'Summary quote',
                                  body: 'Detailed quote body text.',
                                ),
                              ],
                              isRoomMode: false,
                              roomStyle: roomStyle,
                              onDismiss: () {},
                            ),
                          ),
                        ],
                        attachmentStripSlot: ComposerAttachmentStrip(
                          attachments: <PdaPendingAttachment>[
                            _sampleAttachment(id: 'gate-img'),
                            _sampleAttachment(
                              id: 'gate-file',
                              kind: 'file',
                              name: 'report.pdf',
                            ),
                          ],
                          onRemove: (_) {},
                        ),
                        onPickAttachmentSource: (_) {},
                        onSend: ({dispatchModeOverride}) {},
                        onStop: () {},
                        onVoiceHoldStart: (_) {},
                        onVoicePointerMove: (_) {},
                        onVoicePointerUp: (_) {},
                        onVoicePointerCancel: (_) {},
                        onVoiceCancel: () {},
                        onVoiceSend: () {},
                        onVoiceStageClip: () {},
                        onVoiceLockHandsFree: () {},
                      ),
                    ],
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byIcon(Icons.close), findsNothing);
          expect(find.byIcon(Icons.close_rounded), findsNothing);
          expect(
            tester
                .state<SkyIslandComposerIntakeState>(
                  find.descendant(
                    of: find.byType(SkyIslandSoloComposer),
                    matching: find.byType(SkyIslandComposerIntake),
                  ),
                )
                .isAnyTickerActiveForTesting,
            isFalse,
          );
          expect(
            tester
                .state<SkyIslandComposerIntakeState>(
                  find.descendant(
                    of: find.byType(HomeOmnibar),
                    matching: find.byType(SkyIslandComposerIntake),
                  ),
                )
                .isAnyTickerActiveForTesting,
            isFalse,
          );
        },
      );
    }
  });
}
