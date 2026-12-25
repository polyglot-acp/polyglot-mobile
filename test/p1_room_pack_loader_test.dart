import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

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
  group('Unified global Room / Studio UI mode', () {
    test(
      'defaults to room globally, couples CoT visibility, persists round-trip, and migrates legacy homeMode/sessionUiModes JSON',
      () async {
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(controller.isRoomMode, isTrue);
        expect(controller.showChainOfThought, isFalse);

        // Switching to studio updates global uiMode and couples CoT default on.
        await controller.setUiMode(PdaSettings.uiModeStudio);
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(controller.isStudioMode, isTrue);
        expect(controller.showChainOfThought, isTrue);

        // Persisted JSON round-trip preserves valid uiMode and falls back safely.
        final restored = PdaSettings.fromJson(store.current.toJson());
        expect(restored.uiMode, PdaSettings.uiModeStudio);

        final invalidMode = PdaSettings.fromJson(const <String, Object?>{
          'uiMode': 'invalid-mode',
        });
        expect(invalidMode.uiMode, PdaSettings.uiModeRoom);

        // Legacy pda_settings.json with homeMode & sessionUiModes migrates cleanly.
        final migrated = PdaSettings.fromJson(const <String, Object?>{
          'homeMode': 'studio',
          'sessionUiModes': <String, Object?>{'local-phone::s1': 'room'},
        });
        expect(migrated.uiMode, PdaSettings.uiModeStudio);
        expect(migrated.showChainOfThought, isTrue);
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
                'type': kWireAssistantMessage,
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

}
