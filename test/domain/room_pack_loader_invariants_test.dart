import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Room pack loader, atomic coalescing, symlinks & stroke geometry', () {
    test('obeys priority, validates partial overrides, tracks symlink edits/retargets/dangling links, and fails safe on bad JSON/UTF-8', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_room_pack_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final runtimeHome = Directory(p.join(tmp.path, 'runtime', 'home'))
        ..createSync(recursive: true);
      final supportDir = Directory(p.join(tmp.path, 'support'))
        ..createSync(recursive: true);

      final loader = PdaRoomPackLoader(
        runtimeHomeDirProvider: () => runtimeHome.path,
        supportDirProvider: () async => supportDir,
      );
      expect(await loader.reloadIfChanged(), isFalse);
      expect(loader.currentPack, isNull);

      File(p.join(supportDir.path, 'room_pack.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'colors': <String, Object?>{'accentWarm': '#D8A373', 'paperBg': 'not-a-hex'},
          'strings': <String, Object?>{'room.input_placeholder': 'Speak softly…', 'quote.action_ask': '  '},
          'ambientWhisper': 'quiet evening',
          'footerStrokes': <Object?>[
            <String, Object?>{'d': 'M 4 12 L 16 4 L 28 12', 'color': '#CFA97C', 'smooth': true},
            <String, Object?>{'d': 'M4,12 L16,4 M24,12 L36,4', 'color': '#8EA6D8'},
            <String, Object?>{'d': 'M4,12 C10,2 14,2 20,12'},
          ],
        }),
      );
      expect(await loader.reloadIfChanged(), isTrue);
      expect(await loader.reloadIfChanged(), isFalse);

      final darkStyle = RoomStyle.fromPack(loader.currentPack, brightness: Brightness.dark);
      expect(darkStyle.accentWarm, const Color(0xFFD8A373));
      expect(darkStyle.paperBg, RoomStyle.editorialNight.paperBg);
      expect(darkStyle.text('room.input_placeholder', fallback: 'Write…'), 'Speak softly…');
      expect(darkStyle.text('quote.action_ask', fallback: 'Quote'), 'Quote');
      expect(darkStyle.footerStrokes, hasLength(3));
      expect(darkStyle.footerStrokes.first.smooth, isTrue);

      // Smooth Bezier spline differs geometrically from angular polyline.
      final smoothPath = RoomFooterPainter.buildStrokePath(darkStyle.footerStrokes.first, const Size(100, 100));
      final angularPath = RoomFooterPainter.buildStrokePath(
        RoomFooterStroke(
          points: darkStyle.footerStrokes.first.points,
          color: darkStyle.footerStrokes.first.color,
          smooth: false,
        ),
        const Size(100, 100),
      );
      final sm = smoothPath.computeMetrics().single;
      final am = angularPath.computeMetrics().single;
      expect(
        sm.getTangentForOffset(sm.length / 2)!.position.dy,
        greaterThan(am.getTangentForOffset(am.length / 2)!.position.dy),
      );

      // Runtime home pack overrides supportDir; symlink in-place edits, retargets & dangling recovery degrade safely.
      final polyglotDir = Directory(p.join(runtimeHome.path, '.polyglot'))
        ..createSync(recursive: true);
      final targetA = File(p.join(runtimeHome.path, 'theme_a.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'from runtime A'}));
      final targetB = File(p.join(runtimeHome.path, 'theme_b.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'from runtime B'}));
      final runtimePackPath = p.join(polyglotDir.path, 'room_pack.json');
      var usingSymlink = false;
      try {
        Link(runtimePackPath).createSync(p.join('..', 'theme_a.json'));
        usingSymlink = true;
      } on FileSystemException {
        File(runtimePackPath).writeAsStringSync(targetA.readAsStringSync());
      }

      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack?.ambientWhisper, 'from runtime A');

      if (usingSymlink) {
        // Retarget symlink from theme_a.json -> theme_b.json.
        Link(runtimePackPath).updateSync(p.join('..', 'theme_b.json'));
        expect(await loader.reloadIfChanged(), isTrue);
        expect(loader.currentPack?.ambientWhisper, 'from runtime B');
      }

      final activeFile = usingSymlink ? targetB : File(runtimePackPath);
      activeFile.writeAsStringSync('{ broken json');
      activeFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));
      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack, isNull);

      activeFile.writeAsBytesSync(<int>[0xFF, 0xFE, 0x80]);
      activeFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 4)));
      expect(await loader.reloadIfChanged(), isFalse);
      expect(loader.currentPack, isNull);

      // Restore valid pack, then verify dangling symlink (or deleted file) clears cleanly without throwing.
      activeFile.writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'restored'}));
      activeFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 6)));
      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack?.ambientWhisper, 'restored');

      // Remove fallback support pack so dangling symlink / missing runtime pack clears to null.
      File(p.join(supportDir.path, 'room_pack.json')).deleteSync();
      activeFile.deleteSync();
      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack, isNull);
    });

    test('single-flight coalescing prevents stale pass clobbering, avoids A -> B -> A tear, and catches up external loads', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_room_race_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final packA = File(p.join(tmp.path, 'a.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'pack-A'}));
      final packB = File(p.join(tmp.path, 'b.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'pack-B'}));

      // Case 1: Slow stale pass 1 (empty) overlapped by trailing calls must NOT clobber pass 2's newer pack.
      final pass1Started = Completer<void>();
      final pass1Gate = Completer<List<File>>();
      var callIndex = 0;
      final staleRaceLoader = PdaRoomPackLoader(
        candidateFilesOverride: () {
          callIndex++;
          if (callIndex == 1) {
            if (!pass1Started.isCompleted) pass1Started.complete();
            return pass1Gate.future;
          }
          return Future<List<File>>.value(<File>[packA]);
        },
      );
      final staleRaceController = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        roomPackLoader: staleRaceLoader,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(staleRaceController.dispose);
      var staleNotifications = 0;
      staleRaceController.settingsListenable.addListener(() => staleNotifications++);

      final r1 = staleRaceController.refreshRoomPack();
      await pass1Started.future;
      final r2 = staleRaceController.refreshRoomPack();
      final r3 = staleRaceController.refreshRoomPack();
      pass1Gate.complete(const <File>[]);

      expect(await Future.wait<bool>(<Future<bool>>[r1, r2, r3]), <bool>[true, true, true]);
      expect(staleRaceController.roomPack?.ambientWhisper, 'pack-A');
      expect(staleNotifications, 1);

      // Case 2: External loader update followed by controller catch-up + pack deletion -> null.
      final externalPack = File(p.join(tmp.path, 'ext.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'external-pack'}));
      final extLoader = PdaRoomPackLoader(
        candidateFilesOverride: () async => <File>[externalPack],
      );
      final extController = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        roomPackLoader: extLoader,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(extController.dispose);
      var extNotifications = 0;
      extController.settingsListenable.addListener(() => extNotifications++);

      expect(await extLoader.reloadIfChanged(), isTrue);
      expect(extNotifications, 0);
      expect(await extController.refreshRoomPack(), isTrue);
      expect(extNotifications, 1);
      expect(extController.roomPack?.ambientWhisper, 'external-pack');

      externalPack.deleteSync();
      expect(await extController.refreshRoomPack(), isTrue);
      expect(extNotifications, 2);
      expect(extController.roomPack, isNull);

      // Case 3: A -> B -> A coalescing never tears to intermediate B or double-notifies.
      final pass2Reached = Completer<void>();
      final pass2Gate = Completer<List<File>>();
      var stage = 0;
      final abaLoader = PdaRoomPackLoader(
        candidateFilesOverride: () {
          stage++;
          if (stage == 1) return Future<List<File>>.value(<File>[packA]);
          if (stage == 2) return Future<List<File>>.value(<File>[packB]);
          if (!pass2Reached.isCompleted) pass2Reached.complete();
          return pass2Gate.future;
        },
      );
      final abaController = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        roomPackLoader: abaLoader,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(abaController.dispose);
      var abaNotifications = 0;
      abaController.settingsListenable.addListener(() => abaNotifications++);

      expect(await abaController.refreshRoomPack(), isTrue);
      expect(abaNotifications, 1);

      final f1 = abaController.refreshRoomPack();
      final f2 = abaController.refreshRoomPack();
      await pass2Reached.future;
      expect(abaController.roomPack?.ambientWhisper, 'pack-A');

      pass2Gate.complete(<File>[packA]);
      expect(await Future.wait<bool>(<Future<bool>>[f1, f2]), <bool>[false, false]);
      expect(abaNotifications, 1);
      expect(abaController.roomPack?.ambientWhisper, 'pack-A');
    });

    test('RoomFooterPainter.partitionStrokeGroups and PolyglotSurfaceTheme.lerp invariants', () {
      final strokes = RoomStyle.fromPack(
        const PdaRoomPackData(
          footerStrokes: <PdaRoomStrokeData>[
            PdaRoomStrokeData(points: <({double x, double y})>[(x: 6, y: 14), (x: 11, y: 3), (x: 16, y: 14)]),
            PdaRoomStrokeData(points: <({double x, double y})>[(x: 30, y: 14), (x: 35, y: 3), (x: 40, y: 14)]),
          ],
        ),
      ).footerStrokes;
      final part = RoomFooterPainter.partitionStrokeGroups(strokes, const Size(46, 16));
      expect(part.leftStrokes, hasLength(1));
      expect(part.rightStrokes, hasLength(1));
      expect(part.leftPivot.dx, closeTo(11.0, 0.5));
      expect(part.rightPivot.dx, closeTo(35.0, 0.5));

      final studioColors = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ).extension<PolyglotColors>()!;
      final room = PolyglotSurfaceTheme.room(RoomStyle.editorialNight);
      final studio = PolyglotSurfaceTheme.studio(studioColors);
      final mid = room.lerp(studio, 0.5);
      expect(mid.paperBackground, Color.lerp(room.paperBackground, studio.paperBackground, 0.5));
      expect(mid.modeBlend, closeTo(0.5, 1e-6));
    });
  });
}
