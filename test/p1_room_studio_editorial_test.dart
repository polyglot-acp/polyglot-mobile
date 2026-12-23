import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/assistant_markdown_blocks.dart';
import 'package:polyglot_mobile/ui/widgets/inline_image_lightbox.dart';
import 'package:polyglot_mobile/ui/widgets/room_quote_strip.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Minimal valid 1x1 transparent PNG payload for deterministic local image tests.
final List<int> _kTinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Widget _wrapApp(Widget home, {Brightness brightness = Brightness.dark}) {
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
      home: home,
    ),
  );
}

void main() {
  group('Per-session Room / Studio UI mode', () {
    test(
      'smart defaults pick studio for remote workspace sessions and room for local or general sessions, with isolated persistence',
      () async {
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: 'This Phone',
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'local-code',
                nodeId: kLocalPhoneNodeId,
                title: 'Local Workspace',
                agentId: 'agy',
                workspacePath: '/data/workspaces/app',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'local-chat',
                nodeId: kLocalPhoneNodeId,
                title: 'Local Chat',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
          HubNodeInfo(
            nodeId: 'remote-dev-1',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'remote-code',
                nodeId: 'remote-dev-1',
                title: 'Repo Session',
                agentId: 'agy',
                workspacePath: '/home/dev/repo',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'remote-general',
                nodeId: 'remote-dev-1',
                title: 'General Session',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
        ]);

        // Unset smart defaults:
        expect(
          controller.sessionUiMode('remote-dev-1', 'remote-code'),
          PdaSettings.uiModeStudio,
        );
        expect(
          controller.sessionUiMode('remote-dev-1', 'remote-general'),
          PdaSettings.uiModeRoom,
        );
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'local-code'),
          PdaSettings.uiModeRoom,
        );
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'local-chat'),
          PdaSettings.uiModeRoom,
        );

        // Explicit per-session override isolates cleanly without affecting siblings.
        await controller.setSessionUiMode(
          kLocalPhoneNodeId,
          'local-chat',
          PdaSettings.uiModeStudio,
        );
        await controller.setSessionUiMode(
          'remote-dev-1',
          'remote-code',
          PdaSettings.uiModeRoom,
        );
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'local-chat'),
          PdaSettings.uiModeStudio,
        );
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'local-code'),
          PdaSettings.uiModeRoom,
        );
        expect(
          controller.sessionUiMode('remote-dev-1', 'remote-code'),
          PdaSettings.uiModeRoom,
        );

        // Persisted JSON round-trip preserves valid modes and drops invalid ones.
        final rawJson = Map<String, Object?>.of(store.current.toJson());
        final mutatedModes = Map<String, Object?>.from(
          rawJson['sessionUiModes']! as Map,
        )..['remote-dev-1::bogus'] = 'invalid-mode';
        rawJson['sessionUiModes'] = mutatedModes;

        final restored = PdaSettings.fromJson(rawJson);
        expect(
          restored.storedSessionUiMode(kLocalPhoneNodeId, 'local-chat'),
          PdaSettings.uiModeStudio,
        );
        expect(
          restored.storedSessionUiMode('remote-dev-1', 'remote-code'),
          PdaSettings.uiModeRoom,
        );
        expect(restored.storedSessionUiMode('remote-dev-1', 'bogus'), isNull);

        // Deleting a session cleans up its stored UI mode override.
        await controller.deleteSession(
          nodeId: 'remote-dev-1',
          sessionId: 'remote-code',
        );
        expect(
          store.current.storedSessionUiMode('remote-dev-1', 'remote-code'),
          isNull,
        );
      },
    );
  });

  group('RoomStyle & PdaRoomPackLoader', () {
    test(
      'PdaRoomPackLoader applies partial overrides, obeys priority order, reloads on change, and fails safe on malformed JSON',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'pda_room_pack_test_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) {
            tempRoot.deleteSync(recursive: true);
          }
        });

        final runtimeHome = Directory(p.join(tempRoot.path, 'runtime', 'home'))
          ..createSync(recursive: true);
        final supportDir = Directory(p.join(tempRoot.path, 'support'))
          ..createSync(recursive: true);

        final loader = PdaRoomPackLoader(
          runtimeHomeDirProvider: () => runtimeHome.path,
          supportDirProvider: () async => supportDir,
        );

        // Missing files -> silent fallback to null pack / Editorial Night defaults.
        expect(await loader.reloadIfChanged(), isFalse);
        expect(loader.currentPack, isNull);
        final defaultStyle = RoomStyle.fromPack(loader.currentPack);
        expect(defaultStyle.paperBg, RoomStyle.editorialNight.paperBg);
        expect(defaultStyle.footerStrokes, isEmpty);
        expect(defaultStyle.ambientWhisper, isNull);
        expect(
          defaultStyle.text(
            'room.input_placeholder',
            fallback: 'Write a message…',
          ),
          'Write a message…',
        );

        // Support dir fallback works when runtime home pack is absent.
        final supportPack = File(p.join(supportDir.path, 'room_pack.json'));
        supportPack.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{
              'accentWarm': '#D8A373',
              'paperBg': 'not-a-hex',
            },
            'strings': <String, Object?>{
              'room.input_placeholder': 'Speak softly…',
              'quote.action_ask': '  ',
            },
            'ambientWhisper': 'quiet evening',
            'footerStrokes': <Object?>[
              <String, Object?>{
                'd': 'M 4 12 L 16 4 L 28 12',
                'color': '#CFA97C',
                'strokeWidth': 1.4,
              },
              <String, Object?>{
                'd': 'M4,12 L16,4 M24,12 L36,4',
                'color': '#8EA6D8',
              },
              <String, Object?>{
                'points': <Object?>[
                  <num>[30, 12],
                  <num>[42, 6],
                ],
              },
              <String, Object?>{'d': 'M4,12 C10,2 14,2 20,12'},
              <String, Object?>{'d': 'Z invalid path'},
            ],
            'unknownKey': 'ignored',
          }),
        );

        expect(await loader.reloadIfChanged(), isTrue);
        expect(await loader.reloadIfChanged(), isFalse); // mtime unchanged

        final darkStyle = RoomStyle.fromPack(
          loader.currentPack,
          brightness: Brightness.dark,
        );
        expect(darkStyle.accentWarm, const Color(0xFFD8A373));
        // Invalid hex falls back cleanly to default paperBg.
        expect(darkStyle.paperBg, RoomStyle.editorialNight.paperBg);
        expect(
          darkStyle.text(
            'room.input_placeholder',
            fallback: 'Write a message…',
          ),
          'Speak softly…',
        );
        // Blank string override falls back safely.
        expect(
          darkStyle.text('quote.action_ask', fallback: 'Quote & ask'),
          'Quote & ask',
        );
        expect(darkStyle.ambientWhisper, 'quiet evening');
        // 1 from first `d`, 2 split subpaths from compact multi-M `d`, 1 from `points`
        // (cubic bezier `C` and `Z` paths are safely rejected).
        expect(darkStyle.footerStrokes, hasLength(4));
        expect(darkStyle.footerStrokes[0].points, hasLength(3));
        expect(darkStyle.footerStrokes[1].points, hasLength(2));
        expect(darkStyle.footerStrokes[2].points, hasLength(2));
        expect(darkStyle.footerStrokes[2].points.first, const Offset(24, 12));

        // Light mode stays readable (does not inherit dark palette colors).
        final lightStyle = RoomStyle.fromPack(
          loader.currentPack,
          brightness: Brightness.light,
        );
        expect(lightStyle.paperBg, RoomStyle.editorialLight.paperBg);
        expect(lightStyle.inkPrimary, RoomStyle.editorialLight.inkPrimary);
        expect(
          lightStyle.text(
            'room.input_placeholder',
            fallback: 'Write a message…',
          ),
          'Speak softly…',
        );

        // Runtime home `.polyglot/room_pack.json` takes priority over supportDir.
        final runtimePolyglotDir = Directory(
          p.join(runtimeHome.path, '.polyglot'),
        )..createSync(recursive: true);
        final runtimePack = File(
          p.join(runtimePolyglotDir.path, 'room_pack.json'),
        );
        runtimePack.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'strings': <String, Object?>{
              'room.input_placeholder': 'From runtime home…',
            },
          }),
        );

        expect(await loader.reloadIfChanged(), isTrue);
        final overrideStyle = RoomStyle.fromPack(loader.currentPack);
        expect(
          overrideStyle.text(
            'room.input_placeholder',
            fallback: 'Write a message…',
          ),
          'From runtime home…',
        );

        // Malformed JSON fails safe without throwing and reverts to defaults.
        runtimePack.writeAsStringSync('{ broken json');
        expect(await loader.reloadIfChanged(), isTrue);
        expect(loader.currentPack, isNull);
        expect(
          RoomStyle.fromPack(loader.currentPack).paperBg,
          RoomStyle.editorialNight.paperBg,
        );

        // PdaRoomPackData value equality & hashCode contract must be stable
        // across calls and equal instances even when maps are populated.
        final packA = PdaRoomPackData.tryParseJsonString(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'paperBg': '#111111', 'accentWarm': '#CFA97C'},
            'lightColors': <String, Object?>{'paperBg': '#F6F2EB'},
            'strings': <String, Object?>{'room.input_placeholder': 'Hello…'},
          }),
        );
        final packB = PdaRoomPackData.tryParseJsonString(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'accentWarm': '#CFA97C', 'paperBg': '#111111'},
            'lightColors': <String, Object?>{'paperBg': '#F6F2EB'},
            'strings': <String, Object?>{'room.input_placeholder': 'Hello…'},
          }),
        );
        expect(packA, isNotNull);
        expect(packA, equals(packB));
        expect(packA.hashCode, equals(packA.hashCode));
        expect(packA.hashCode, equals(packB.hashCode));
      },
    );

    test(
      'PdaRoomPackLoader single-flight coalescing serializes concurrent reloads so stale pass never clobbers newer pack',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'pda_room_pack_race_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) {
            tempRoot.deleteSync(recursive: true);
          }
        });

        final newerPack = File(p.join(tempRoot.path, 'newer.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'strings': <String, Object?>{
                'room.input_placeholder': 'Freshly loaded…',
              },
            }),
          );

        final firstCallCompleter = Completer<List<File>>();
        var callCount = 0;
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () {
            callCount++;
            if (callCount == 1) {
              // Slow early pass resolving to empty/stale candidates.
              return firstCallCompleter.future;
            }
            // Coalesced trailing pass resolving with the newly written pack.
            return Future<List<File>>.value(<File>[newerPack]);
          },
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          roomPackLoader: loader,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        var settingsNotifications = 0;
        controller.settingsListenable.addListener(() {
          settingsNotifications++;
        });

        final firstFuture = controller.refreshRoomPack();
        final secondFuture = controller.refreshRoomPack();
        final thirdFuture = controller.refreshRoomPack();
        // Overlap coalesces into one trailing pass once pass 1 finishes.
        expect(callCount, 1);

        firstCallCompleter.complete(const <File>[]);
        final results = await Future.wait<bool>(<Future<bool>>[
          firstFuture,
          secondFuture,
          thirdFuture,
        ]);
        expect(results, <bool>[true, true, true]);
        expect(callCount, 2);
        expect(settingsNotifications, 1);
        expect(
          controller.roomPack?.strings['room.input_placeholder'],
          'Freshly loaded…',
        );
      },
    );

    test(
      'PdaRoomPackLoader stages coalesced A -> B -> A oscillation atomically without exposing intermediate pack, and fails safe on invalid UTF-8',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'pda_room_pack_oscillate_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });

        final packA = File(p.join(tempRoot.path, 'a.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{'ambientWhisper': 'pack-A'}),
          );
        final packB = File(p.join(tempRoot.path, 'b.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{'ambientWhisper': 'pack-B'}),
          );
        final invalidUtf8 = File(p.join(tempRoot.path, 'bad_utf8.json'))
          ..writeAsBytesSync(<int>[0xFF, 0xFE, 0x80]);

        final pass2Gate = Completer<List<File>>();
        var stage = 0;
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () {
            stage++;
            if (stage == 1) return Future<List<File>>.value(<File>[packA]);
            if (stage == 2) return Future<List<File>>.value(<File>[packB]);
            if (stage == 3) return pass2Gate.future;
            return Future<List<File>>.value(<File>[invalidUtf8]);
          },
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          roomPackLoader: loader,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        var notifications = 0;
        controller.settingsListenable.addListener(() => notifications++);

        // Initial load -> A.
        expect(await controller.refreshRoomPack(), isTrue);
        expect(notifications, 1);
        expect(controller.roomPack?.ambientWhisper, 'pack-A');

        // Start Pass 1 (loads B) and overlap with Pass 2 (suspended on gate).
        final f1 = controller.refreshRoomPack();
        final f2 = controller.refreshRoomPack();
        // Wait for Pass 1 to finish and Pass 2 to suspend at pass2Gate.
        while (stage < 3) {
          await Future<void>.delayed(Duration.zero);
        }
        // Mid-flight: currentPack must STILL be A (never torn to B!).
        expect(controller.roomPack?.ambientWhisper, 'pack-A');

        // Pass 2 reverts to A -> net-zero change, 0 extra notifications.
        pass2Gate.complete(<File>[packA]);
        final results = await Future.wait<bool>(<Future<bool>>[f1, f2]);
        expect(results, <bool>[false, false]);
        expect(notifications, 1);
        expect(controller.roomPack?.ambientWhisper, 'pack-A');

        // Invalid UTF-8 fails safe to null (default style) and caches stat.
        expect(await controller.refreshRoomPack(), isTrue);
        expect(notifications, 2);
        expect(controller.roomPack, isNull);
        expect(await controller.refreshRoomPack(), isFalse);
        expect(notifications, 2);
      },
    );

    test(
      'PdaController.refreshRoomPack catches up when an injected loader finishes externally',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'pda_room_pack_external_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });

        final packFile = File(p.join(tempRoot.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{'ambientWhisper': 'external-load'}),
          );
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () async => <File>[packFile],
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          roomPackLoader: loader,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        var notifications = 0;
        controller.settingsListenable.addListener(() => notifications++);

        // Loader advances externally while controller already holds it.
        expect(await loader.reloadIfChanged(), isTrue);
        expect(notifications, 0);

        // Next controller refresh catches up and notifies once.
        expect(await controller.refreshRoomPack(), isTrue);
        expect(notifications, 1);
        expect(controller.roomPack?.ambientWhisper, 'external-load');

        // Deleting the file afterwards notifies cleanly back to null.
        packFile.deleteSync();
        expect(await controller.refreshRoomPack(), isTrue);
        expect(notifications, 2);
        expect(controller.roomPack, isNull);
      },
    );

    test(
      'refreshRoomPack follows relative symlinks to detect target edits and retargeted links without spurious reloads',
      () async {
        final tempRoot = Directory.systemTemp.createTempSync(
          'pda_room_pack_symlink_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) {
            tempRoot.deleteSync(recursive: true);
          }
        });

        final runtimeHome = Directory(p.join(tempRoot.path, 'runtime', 'home'))
          ..createSync(recursive: true);
        final polyglotDir = Directory(p.join(runtimeHome.path, '.polyglot'))
          ..createSync(recursive: true);
        final targetsDir = Directory(p.join(runtimeHome.path, 'themes'))
          ..createSync(recursive: true);

        final targetA = File(p.join(targetsDir.path, 'theme_a.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'colors': <String, Object?>{'accentWarm': '#CFA97C'},
              'ambientWhisper': 'initial theme',
            }),
          );
        final targetB = File(p.join(targetsDir.path, 'theme_b.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'colors': <String, Object?>{'accentWarm': '#9BC2A5'},
              'ambientWhisper': 'retargeted theme',
            }),
          );

        final packLinkPath = p.join(polyglotDir.path, 'room_pack.json');
        var usingSymlink = false;
        try {
          // Relative symlink: .polyglot/room_pack.json -> ../themes/theme_a.json
          Link(packLinkPath).createSync(p.join('..', 'themes', 'theme_a.json'));
          usingSymlink = true;
        } on FileSystemException {
          // Fallback on Windows hosts without symlink privilege: edit file in place.
          File(packLinkPath).writeAsStringSync(targetA.readAsStringSync());
        }

        final loader = PdaRoomPackLoader(
          runtimeHomeDirProvider: () => runtimeHome.path,
          supportDirProvider: () async => tempRoot,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          roomPackLoader: loader,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        var settingsNotifications = 0;
        controller.settingsListenable.addListener(() {
          settingsNotifications++;
        });

        expect(await controller.refreshRoomPack(), isTrue);
        expect(settingsNotifications, 1);
        expect(
          RoomStyle.fromPack(controller.roomPack).ambientWhisper,
          'initial theme',
        );

        // No change on disk -> fast-path false, zero listener notifications.
        expect(await controller.refreshRoomPack(), isFalse);
        expect(settingsNotifications, 1);

        // Edit the underlying target file behind the relative symlink (or in-place file).
        final activeTarget = usingSymlink ? targetA : File(packLinkPath);
        activeTarget.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'accentWarm': '#E2B488'},
            'ambientWhisper': 'edited behind symlink',
          }),
        );
        // Ensure mtime advances even on coarse filesystem clocks.
        activeTarget.setLastModifiedSync(
          DateTime.now().add(const Duration(seconds: 2)),
        );

        expect(await controller.refreshRoomPack(), isTrue);
        expect(settingsNotifications, 2);
        final updated = RoomStyle.fromPack(controller.roomPack);
        expect(updated.accentWarm, const Color(0xFFE2B488));
        expect(updated.ambientWhisper, 'edited behind symlink');

        if (usingSymlink) {
          // Retargeting the symlink to another file also refreshes immediately.
          Link(packLinkPath).updateSync(p.join('..', 'themes', 'theme_b.json'));
          expect(await controller.refreshRoomPack(), isTrue);
          expect(settingsNotifications, 3);
          final retargeted = RoomStyle.fromPack(controller.roomPack);
          expect(retargeted.accentWarm, const Color(0xFF9BC2A5));
          expect(retargeted.ambientWhisper, 'retargeted theme');

          // Dangling symlink (deleted target) fails safe back to default style.
          targetB.deleteSync();
          expect(await controller.refreshRoomPack(), isTrue);
          expect(settingsNotifications, 4);
          expect(controller.roomPack, isNull);
        }
      },
    );

    testWidgets(
      'active ChatScreen hot-reloads RoomStyle live on tool completion and idle turn deltas without backgrounding',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_room_live_delta_',
        );
        addTearDown(() {
          try {
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          } catch (_) {}
        });

        final packFile = File(p.join(tempDir.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'colors': <String, Object?>{'paperBg': '#0D0C0B'},
              'ambientWhisper': 'before tool edit',
            }),
          );
        var loaderChecks = 0;
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () async {
            loaderChecks++;
            return <File>[packFile];
          },
        );

        final localAcpd = LocalAcpdService(testEnvelopeSender: (_) async {});
        localAcpd.setMcpServersProvider((_) async => const []);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          roomPackLoader: loader,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.refreshRoomPack();
        });

        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'snap-live-1',
          'type': HubMessageType.sessionSnapshot,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-pack',
            'seq': 1,
            'header': <String, Object?>{
              'id': 'sess-live-pack',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Live Theme Chat',
              'agentId': 'agy',
              'status': 'working',
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc-edit-1',
                'type': 'tool_call',
                'toolCallId': 'call-edit-pack',
                'title': 'edit_file',
                'status': 'in_progress',
                'timestamp': '2026-12-24T00:10:00Z',
              },
              <String, Object?>{
                'id': 'a-live-1',
                'type': 'agent_message',
                'text': 'Updating local palette now.',
                'timestamp': '2026-12-24T00:10:01Z',
              },
            ],
          },
        });

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-live-pack',
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(
          controller.mirrorFor(kLocalPhoneNodeId, 'sess-live-pack')?.entries,
          isNotEmpty,
        );
        expect(controller.roomPack?.ambientWhisper, 'before tool edit');
        expect(find.text('before tool edit'), findsOneWidget);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          const Color(0xFF0D0C0B),
        );

        Future<void> flushRealIo() async {
          for (var i = 0; i < 8; i++) {
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)),
            );
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }

        // Drain initial snapshot-triggered check before testing streaming delta.
        await flushRealIo();
        final checksBeforeStreaming = loaderChecks;

        // Hot streaming text deltas must NOT trigger filesystem stat checks.
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'delta-stream-text',
          'type': HubMessageType.sessionDelta,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-pack',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-live-1',
                'delta': ' Still streaming…',
              },
            ],
          },
        });
        await flushRealIo();
        expect(loaderChecks, checksBeforeStreaming);
        expect(
          controller
              .mirrorFor(kLocalPhoneNodeId, 'sess-live-pack')
              ?.entries
              .last
              .text,
          contains('Still streaming…'),
        );

        // Agent edits room_pack.json mid-turn and completes its tool call.
        packFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'paperBg': '#141218'},
            'ambientWhisper': 'after tool completion',
          }),
        );
        packFile.setLastModifiedSync(
          DateTime.now().add(const Duration(seconds: 2)),
        );
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'delta-tool-done',
          'type': HubMessageType.sessionDelta,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-pack',
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'toolCallId': 'call-edit-pack',
                'status': 'completed',
              },
            ],
          },
        });
        await flushRealIo();

        expect(
          controller.mirrorFor(kLocalPhoneNodeId, 'sess-live-pack')?.lastSeq,
          3,
        );
        expect(controller.roomPack?.ambientWhisper, 'after tool completion');
        expect(find.text('after tool completion'), findsOneWidget);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          const Color(0xFF141218),
        );

        // Second edit applied when the session returns to idle at turn end.
        packFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'paperBg': '#101417'},
            'ambientWhisper': 'after turn idle',
          }),
        );
        packFile.setLastModifiedSync(
          DateTime.now().add(const Duration(seconds: 4)),
        );
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'delta-turn-idle',
          'type': HubMessageType.sessionDelta,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-pack',
            'seq': 4,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        });
        await flushRealIo();

        expect(find.text('after turn idle'), findsOneWidget);
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          const Color(0xFF101417),
        );
      },
    );
  });

  group('Room Mode declutter, safety invariant & curtain thread', () {
    testWidgets(
      'Room mode hides developer chrome and quiet tools while ALWAYS keeping pending approvals and failed tool cards visible',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_room_widget_test_',
        );
        addTearDown(() {
          try {
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          } catch (_) {}
        });
        final packFile = File(p.join(tempDir.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'strings': <String, Object?>{
                'room.input_placeholder': 'Write something quiet…',
              },
              'ambientWhisper': 'quiet note',
              'footerStrokes': <Object?>[
                <String, Object?>{
                  'd': 'M 4 10 L 20 6 L 40 10',
                  'color': '#CFA97C',
                },
              ],
            }),
          );
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () async => <File>[packFile],
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          roomPackLoader: loader,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.reloadRoomPack();
        });

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-room-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-room-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Evening Notes',
                'agentId': 'agy',
                'status': 'needsPermission',
                'currentModelLabel': 'Gemini Neon',
              },
              'configOptions': <Object?>[
                <String, Object?>{
                  'id': 'model',
                  'name': 'Model',
                  'category': 'model',
                  'currentValue': 'gemini-neon',
                  'options': <Object?>[
                    <String, Object?>{
                      'value': 'gemini-neon',
                      'name': 'Gemini Neon',
                    },
                  ],
                },
              ],
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-1',
                  'type': 'user_prompt',
                  'text': 'Check the garden',
                  'senderDeviceName': 'Polyglot PDA',
                  'timestamp': '2026-12-23T22:00:00Z',
                },
                <String, Object?>{
                  'id': 'tc-quiet-1',
                  'type': 'tool_call',
                  'title': 'quiet_read_file',
                  'status': 'completed',
                  'timestamp': '2026-12-23T22:00:01Z',
                },
                <String, Object?>{
                  'id': 'tc-quiet-2',
                  'type': 'tool_call',
                  'kind': 'run_command',
                  'title': 'completed_history_run',
                  'status': 'completed',
                  'timestamp': '2026-12-23T22:00:02Z',
                },
                <String, Object?>{
                  'id': 'tc-approval-by-id',
                  'type': 'tool_call',
                  'toolCallId': 'call-pending-99',
                  'title': 'Opaque runner step',
                  'status': 'pending',
                  'timestamp': '2026-12-23T22:00:02Z',
                },
                <String, Object?>{
                  'id': 'tc-camel-perm',
                  'type': 'tool_call',
                  'title': 'camel_permission_check',
                  'status': 'needsPermission',
                  'timestamp': '2026-12-23T22:00:02Z',
                },
                <String, Object?>{
                  'id': 'tc-failed',
                  'type': 'tool_call',
                  'title': 'deploy_check_failed',
                  'status': 'failed',
                  'timestamp': '2026-12-23T22:00:03Z',
                },
                <String, Object?>{
                  'id': 'th-1',
                  'type': 'thought',
                  'text': 'Internal planning step hidden behind curtain.',
                  'timestamp': '2026-12-23T22:00:03Z',
                },
                <String, Object?>{
                  'id': 'a-1',
                  'type': 'agent_message',
                  'text': 'Everything is ready except one failing check.',
                  'modelLabel': 'Gemini Neon',
                  'timestamp': '2026-12-23T22:00:04Z',
                },
              ],
              'pendingApprovals': <Object?>[
                <String, Object?>{
                  'approvalId': 'appr-room-1',
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': 'sess-room-1',
                  'kind': 'permission',
                  'permission': <String, Object?>{
                    'toolCallId': 'call-pending-99',
                    'toolName': 'run_command',
                    'title': 'Approve shell action',
                    'options': <Object?>[
                      <String, Object?>{
                        'optionId': 'allow_once',
                        'name': 'Allow once',
                        'kind': 'allow_once',
                      },
                    ],
                  },
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-room-1',
            ),
          ),
        );
        // Approval status dot pulses continuously; pump past finite animations.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Room Mode active by default on local session:
        expect(find.byType(RoomCurtainThread), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('chat-toggle-cot')), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
          findsOneWidget,
        );
        // Calm placeholder from room_pack.json overlay.
        expect(find.text('Write something quiet…'), findsOneWidget);
        // Optional footer mark and whisper render cleanly.
        expect(
          find.byKey(const ValueKey<String>('room-footer-strokes')),
          findsOneWidget,
        );
        expect(find.text('quiet note'), findsOneWidget);
        // Developer config pills, speaker headers, and completed quiet tools
        // (including completed historical tools sharing an approval toolName)
        // are hidden.
        expect(find.byKey(const ValueKey<String>('composer-cfg-model')), findsNothing);
        expect(find.text('Polyglot PDA'), findsNothing);
        expect(find.text('Gemini Neon'), findsNothing);
        expect(find.text('quiet_read_file'), findsNothing);
        expect(find.text('completed_history_run'), findsNothing);
        expect(find.byType(ActivityStepGroupCard), findsNothing);
        // Thought entry starts visible (default CoT on) and toggles cleanly via
        // RoomCurtainThread.
        expect(controller.showChainOfThoughtForSession('sess-room-1'), isTrue);
        expect(find.text('Thought'), findsOneWidget);
        // SAFETY INVARIANT: pending approvals, toolCallId-matched pending tool,
        // camelCase needsPermission tool, and failed tool card remain visible!
        expect(find.text('Permission Required'), findsOneWidget);
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('Opaque runner step'), findsOneWidget);
        expect(find.text('camel_permission_check'), findsOneWidget);
        expect(find.text('deploy_check_failed'), findsOneWidget);

        // Tap RoomCurtainThread -> hides CoT for this session.
        await tester.tap(find.byKey(const ValueKey<String>('chat-toggle-cot')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(controller.showChainOfThoughtForSession('sess-room-1'), isFalse);
        expect(find.text('Thought'), findsNothing);

        // Tap RoomCurtainThread again -> reveals CoT for this session.
        await tester.tap(find.byKey(const ValueKey<String>('chat-toggle-cot')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(controller.showChainOfThoughtForSession('sess-room-1'), isTrue);
        expect(find.text('Thought'), findsOneWidget);

        // Live reload on app resume updates RoomStyle strings & whisper without rebuild.
        await tester.runAsync(() async {
          packFile.writeAsStringSync(
            jsonEncode(<String, Object?>{
              'strings': <String, Object?>{
                'room.input_placeholder': 'Updated after resume…',
              },
              'ambientWhisper': 'refreshed whisper',
            }),
          );
          controller.handleAppResumed();
          // Give the unawaited reloadRoomPack microtask/IO a brief turn.
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Updated after resume…'), findsOneWidget);
        expect(find.text('refreshed whisper'), findsOneWidget);

        // Toggle to Studio mode -> expands developer chrome with ZERO snackbar toast.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(SnackBar), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('composer-cfg-model')),
          findsOneWidget,
        );
        expect(find.byType(ActivityStepGroupCard), findsOneWidget);
        expect(find.text('Polyglot PDA'), findsOneWidget);

        // Return transition Studio -> Room restores calm Room chrome symmetrically with zero toast.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(SnackBar), findsNothing);
        expect(find.byType(RoomCurtainThread), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('composer-cfg-model')), findsNothing);
        expect(find.byType(ActivityStepGroupCard), findsNothing);
        expect(find.text('Permission Required'), findsOneWidget);
        expect(find.text('deploy_check_failed'), findsOneWidget);
      },
    );

    testWidgets(
      'Room mode adapts cleanly to Brightness.light with warm paper surface',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
        });

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-light-room',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-light-room',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Daylight Room',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a-light',
                  'type': 'agent_message',
                  'text': 'Readable warm paper contrast in daylight.',
                  'timestamp': '2026-12-23T12:00:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-light-room',
            ),
            brightness: Brightness.light,
          ),
        );
        await tester.pumpAndSettle();

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(scaffold.backgroundColor, RoomStyle.editorialLight.paperBg);
        expect(find.byType(RoomCurtainThread), findsOneWidget);
        expect(
          find.textContaining('Readable warm paper contrast in daylight.', findRichText: true),
          findsWidgets,
        );
      },
    );
  });

  group('Paragraph tap-to-quote', () {
    test('formatPromptWithQuote builds clean Markdown blockquotes and skips shell/compact', () {
      expect(
        formatPromptWithQuote('Can you expand on this?', 'First line\nSecond line'),
        '> First line\n> Second line\n\nCan you expand on this?',
      );
      expect(formatPromptWithQuote('Plain ask', null), 'Plain ask');
      expect(formatPromptWithQuote('Plain ask', '   '), 'Plain ask');
      expect(formatPromptWithQuote('! git status', 'Quoted text'), '! git status');
      expect(formatPromptWithQuote('/compact', 'Quoted text'), '/compact');
    });

    testWidgets(
      'tapping paragraph marks it, supports quote & ask prefixing on send, and preserves link taps',
      (tester) async {
        final sentEnvelopes = <HubEnvelope>[];
        String? copiedClipboardText;
        String? openedUrl;

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedClipboardText =
                  (call.arguments as Map?)?['text'] as String?;
            }
            return null;
          },
        );
        const browserChannel = MethodChannel(
          'dev.polyglot.polyglot_mobile/browser',
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          browserChannel,
          (call) async {
            if (call.method == 'openUrl') {
              openedUrl = (call.arguments as Map?)?['url'] as String?;
              return true;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            browserChannel,
            null,
          );
        });

        late final LocalAcpdService localAcpd;
        localAcpd = LocalAcpdService(
          testEnvelopeSender: (env) async {
            sentEnvelopes.add(env);
            scheduleMicrotask(() {
              localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                'v': 1,
                'id': 'ack-${env.id}',
                'type': HubMessageType.ack,
                'ts': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': const <String, Object?>{'ok': true},
              });
            });
          },
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
        );
        localAcpd.setMcpServersProvider((_) async => const []);
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.reloadRoomPack();
        });

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-quote-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-quote-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Quote Test',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a-quote',
                  'type': 'agent_message',
                  'text':
                      'First quiet paragraph about architecture.\n\nSecond paragraph with [Docs](https://example.com/docs) link.',
                  'timestamp': '2026-12-23T22:05:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-quote-1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap first paragraph -> reveals Quote & ask and Copy.
        await tester.tap(
          find.byKey(const ValueKey<String>('assistant-paragraph-a-quote::0')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('room-paragraph-action-bar')),
          findsOneWidget,
        );
        expect(find.text('Quote & ask'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);

        // Tap Copy -> copies text to clipboard and dismisses action bar cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('room-paragraph-copy-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          copiedClipboardText,
          'First quiet paragraph about architecture.',
        );
        expect(
          find.byKey(const ValueKey<String>('room-paragraph-action-bar')),
          findsNothing,
        );

        // Tap first paragraph again, then tap Quote & ask -> pins RoomQuoteStrip.
        await tester.tap(
          find.byKey(const ValueKey<String>('assistant-paragraph-a-quote::0')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('room-paragraph-quote-btn')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('room-quote-strip')),
          findsOneWidget,
        );

        // Enter question and send -> prefixes with Markdown blockquote and clears strip.
        await tester.enterText(find.byType(TextField), 'Why this design?');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.pumpAndSettle();

        final promptEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(
          promptEnv.payload['prompt'],
          '> First quiet paragraph about architecture.\n\nWhy this design?',
        );
        expect(
          find.byKey(const ValueKey<String>('room-quote-strip')),
          findsNothing,
        );

        // Tapping the inline Markdown link opens the URL directly and does NOT
        // open the paragraph quote action bar.
        final secondParagraphFinder = find.byKey(
          const ValueKey<String>('assistant-paragraph-a-quote::1'),
        );
        final linkRichTextFinder = find.descendant(
          of: secondParagraphFinder,
          matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('Docs'),
          ),
        );
        expect(linkRichTextFinder, findsOneWidget);
        final renderObj = tester.renderObject(linkRichTextFinder);
        final plain = tester.widget<RichText>(linkRichTextFinder).text.toPlainText();
        final docsStart = plain.indexOf('Docs');
        final dynamic paragraphRender = renderObj;
        final boxes = paragraphRender.getBoxesForSelection(
          TextSelection(baseOffset: docsStart, extentOffset: docsStart + 4),
        ) as List<TextBox>;
        expect(boxes, isNotEmpty);
        final linkCenter =
            tester.getTopLeft(linkRichTextFinder) + boxes.first.toRect().center;
        await tester.tapAt(linkCenter);
        await tester.pumpAndSettle();

        expect(openedUrl, 'https://example.com/docs');
        expect(
          find.byKey(const ValueKey<String>('room-paragraph-action-bar')),
          findsNothing,
        );
      },
    );
  });

  group('Inline local Markdown images & lightbox', () {
    test('resolveLocalMarkdownImagePath handles POSIX, Windows, file://, percent encoding, and rejects remote/relative/invalid', () {
      expect(
        resolveLocalMarkdownImagePath('/tmp/photo.jpg'),
        '/tmp/photo.jpg',
      );
      expect(
        resolveLocalMarkdownImagePath('file:///tmp/my%20photo.jpg'),
        '/tmp/my photo.jpg',
      );
      expect(
        resolveLocalMarkdownImagePath('file:///tmp/photo.jpg?v=1#preview'),
        '/tmp/photo.jpg',
      );
      expect(
        resolveLocalMarkdownImagePath('file://localhost/tmp/photo.jpg?cache=2'),
        '/tmp/photo.jpg',
      );
      expect(
        resolveLocalMarkdownImagePath(r'C:\Users\demo\pic.png'),
        r'C:\Users\demo\pic.png',
      );
      expect(
        resolveLocalMarkdownImagePath('file:///C:/Users/demo/my%20pic.png?v=1'),
        'C:/Users/demo/my pic.png',
      );
      expect(
        resolveLocalMarkdownImagePath('</var/tmp/with spaces.png>'),
        '/var/tmp/with spaces.png',
      );
      expect(
        resolveLocalMarkdownImagePath('/tmp/chart_(1).png "Annual chart"'),
        '/tmp/chart_(1).png',
      );
      expect(resolveLocalMarkdownImagePath('https://example.com/a.png'), isNull);
      expect(resolveLocalMarkdownImagePath('http://example.com/a.png'), isNull);
      expect(resolveLocalMarkdownImagePath('data:image/png;base64,abc'), isNull);
      expect(resolveLocalMarkdownImagePath('images/relative.png'), isNull);
      expect(resolveLocalMarkdownImagePath('file://[::bad'), isNull);
    });

    test('parseAssistantMarkdownBlocks enforces CommonMark fences, inline code, math, parens/titles, and reference links', () {
      final blocks = parseAssistantMarkdownBlocks(
        'Intro text.\n\n![Night sky](/tmp/sky.png)\n\n```md\n![Inside fence](/tmp/ignored.png)\n```\n\nClosing line.',
      );
      expect(blocks, hasLength(4));
      expect(blocks[0], isA<AssistantProseBlock>());
      expect(blocks[1], isA<AssistantImageBlock>());
      expect((blocks[1] as AssistantImageBlock).localPath, '/tmp/sky.png');
      expect((blocks[1] as AssistantImageBlock).alt, 'Night sky');
      expect(blocks[2], isA<AssistantCodeBlock>());
      expect(blocks[3], isA<AssistantProseBlock>());

      // Inline backticks starting a line must NOT open a fenced code block.
      final inlineBacktickBlocks = parseAssistantMarkdownBlocks(
        '```inline``` followed by text.\n\nSecond normal paragraph.',
      );
      expect(inlineBacktickBlocks, hasLength(2));
      expect(inlineBacktickBlocks[0], isA<AssistantProseBlock>());
      expect(inlineBacktickBlocks[1], isA<AssistantProseBlock>());

      // Inline code & escaped image markers must NOT be extracted as images.
      final codeImageBlocks = parseAssistantMarkdownBlocks(
        r'Use `![alt](/tmp/code.png)` or \![alt](/tmp/escaped.png) safely.',
      );
      expect(codeImageBlocks, hasLength(1));
      expect(codeImageBlocks.single, isA<AssistantProseBlock>());

      // Balanced parentheses + optional Markdown title in image destinations.
      final parenTitleBlocks = parseAssistantMarkdownBlocks(
        '![Chart](/tmp/img_(1).png "Annual chart")',
      );
      expect(parenTitleBlocks, hasLength(1));
      expect(parenTitleBlocks.single, isA<AssistantImageBlock>());
      final imgBlock = parenTitleBlocks.single as AssistantImageBlock;
      expect(imgBlock.alt, 'Chart');
      expect(imgBlock.localPath, '/tmp/img_(1).png');

      // Multi-line $$ display math with blank line stays intact in one block.
      final mathBlocks = parseAssistantMarkdownBlocks(
        '\$\$\na = 1\n\nb = 2\n\$\$',
      );
      expect(mathBlocks, hasLength(1));
      expect(mathBlocks.single, isA<AssistantProseBlock>());

      // Reference-style links remain resolvable across split paragraphs without
      // polluting quoteText or emitting standalone definition blocks.
      final refBlocks = parseAssistantMarkdownBlocks(
        'Read [Docs][docs] first.\n\nPlain second paragraph.\n\n[docs]: https://example.com/docs',
      );
      expect(refBlocks, hasLength(2));
      final firstRef = refBlocks[0] as AssistantProseBlock;
      expect(firstRef.rawMarkdown, contains('[docs]: https://example.com/docs'));
      expect(firstRef.quoteText, 'Read [Docs][docs] first.');
      final secondRef = refBlocks[1] as AssistantProseBlock;
      expect(secondRef.rawMarkdown, 'Plain second paragraph.');

      // Linked local images must stay intact inside prose (never split `[` / `](url)`).
      final linkedImgBlocks = parseAssistantMarkdownBlocks(
        '[![Thumb](/tmp/a.png)](https://example.com)',
      );
      expect(linkedImgBlocks, hasLength(1));
      expect(linkedImgBlocks.single, isA<AssistantProseBlock>());

      // List and blockquote local images must NOT emit dangling `-` or `>` prose blocks.
      final listImgBlocks = parseAssistantMarkdownBlocks(
        '- ![Before](/tmp/a.png)\n- ![After](/tmp/b.png)\n\n> ![Shot](/tmp/c.png)',
      );
      expect(listImgBlocks, hasLength(3));
      expect(listImgBlocks.every((b) => b is AssistantImageBlock), isTrue);

      // Table rows containing local images stay intact in prose.
      final tableImgBlocks = parseAssistantMarkdownBlocks(
        '| Label | Preview |\n| --- | --- |\n| Item | ![img](/tmp/a.png) |',
      );
      expect(tableImgBlocks, hasLength(1));
      expect(tableImgBlocks.single, isA<AssistantProseBlock>());
    });

    testWidgets(
      'renders existing local image with tap-to-open lightbox and gracefully falls back for missing files',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_inline_img_test_',
        );
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final existingFile = File(p.join(tempDir.path, 'sample.png'))
          ..writeAsBytesSync(_kTinyPngBytes, flush: true);
        final zeroByteFile = File(p.join(tempDir.path, 'empty.png'))
          ..writeAsBytesSync(const <int>[], flush: true);
        final missingPath = p.join(tempDir.path, 'does_not_exist.png');
        final existingUri = Uri.file(existingFile.path).toString();
        final zeroByteUri = Uri.file(zeroByteFile.path).toString();

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.reloadRoomPack();
        });

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-img-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-img-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Gallery Note',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a-img',
                  'type': 'agent_message',
                  'text':
                      'Here is the snapshot:\n\n![Sample frame]($existingUri)\n\n![Empty frame]($zeroByteUri)\n\n![Missing frame]($missingPath)',
                  'timestamp': '2026-12-23T22:10:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-img-1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final resolvedExisting = resolveLocalMarkdownImagePath(existingUri)!;
        final resolvedZeroByte = resolveLocalMarkdownImagePath(zeroByteUri)!;
        final imageCardFinder = find.byKey(
          ValueKey<String>('inline-local-image-$resolvedExisting'),
        );
        expect(imageCardFinder, findsOneWidget);
        expect(
          find.byKey(
            ValueKey<String>('inline-local-image-missing-$resolvedZeroByte'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('inline-local-image-missing-$missingPath'),
          ),
          findsOneWidget,
        );
        expect(find.text('Empty frame'), findsOneWidget);
        expect(find.text('Missing frame'), findsOneWidget);

        // Tap valid inline image -> opens full-screen dark InteractiveViewer lightbox.
        await tester.tap(imageCardFinder);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('inline-image-lightbox')),
          findsOneWidget,
        );
        expect(find.byType(InteractiveViewer), findsOneWidget);

        // Close lightbox cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('inline-image-lightbox-close')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('inline-image-lightbox')),
          findsNothing,
        );
      },
    );
  });
}
