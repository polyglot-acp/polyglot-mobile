import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/widgets/liquid_spring_physics.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Room pack loader, atomic coalescing, symlinks & stroke geometry', () {
    test('obeys priority, validates partial overrides, fails safe on bad JSON/UTF-8, and tracks symlinks', () async {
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

      final supportPack = File(p.join(supportDir.path, 'room_pack.json'))
        ..writeAsStringSync(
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

      // Runtime home pack overrides supportDir; symlink & bad JSON/UTF-8 degrade safely.
      final polyglotDir = Directory(p.join(runtimeHome.path, '.polyglot'))
        ..createSync(recursive: true);
      final targetA = File(p.join(runtimeHome.path, 'theme_a.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'from runtime'}));
      final runtimePackPath = p.join(polyglotDir.path, 'room_pack.json');
      var usingSymlink = false;
      try {
        Link(runtimePackPath).createSync(p.join('..', 'theme_a.json'));
        usingSymlink = true;
      } on FileSystemException {
        File(runtimePackPath).writeAsStringSync(targetA.readAsStringSync());
      }

      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack?.ambientWhisper, 'from runtime');

      final activeFile = usingSymlink ? targetA : File(runtimePackPath);
      activeFile.writeAsStringSync('{ broken json');
      activeFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));
      expect(await loader.reloadIfChanged(), isTrue);
      expect(loader.currentPack, isNull);

      activeFile.writeAsBytesSync(<int>[0xFF, 0xFE, 0x80]);
      activeFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 4)));
      expect(await loader.reloadIfChanged(), isFalse);
      expect(loader.currentPack, isNull);

      expect(supportPack.existsSync(), isTrue);
    });

    test('single-flight coalescing stages A -> B -> A atomically without exposing intermediate pack', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_room_race_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final packA = File(p.join(tmp.path, 'a.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'pack-A'}));
      final packB = File(p.join(tmp.path, 'b.json'))
        ..writeAsStringSync(jsonEncode(<String, Object?>{'ambientWhisper': 'pack-B'}));

      final pass2Reached = Completer<void>();
      final pass2Gate = Completer<List<File>>();
      var stage = 0;
      final loader = PdaRoomPackLoader(
        candidateFilesOverride: () {
          stage++;
          if (stage == 1) return Future<List<File>>.value(<File>[packA]);
          if (stage == 2) return Future<List<File>>.value(<File>[packB]);
          if (!pass2Reached.isCompleted) pass2Reached.complete();
          return pass2Gate.future;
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

      expect(await controller.refreshRoomPack(), isTrue);
      expect(notifications, 1);

      final f1 = controller.refreshRoomPack();
      final f2 = controller.refreshRoomPack();
      await pass2Reached.future;
      // Mid-flight: currentPack must never tear to intermediate B.
      expect(controller.roomPack?.ambientWhisper, 'pack-A');

      pass2Gate.complete(<File>[packA]);
      expect(await Future.wait<bool>(<Future<bool>>[f1, f2]), <bool>[false, false]);
      expect(notifications, 1);
      expect(controller.roomPack?.ambientWhisper, 'pack-A');
    });

    test('RoomFooterPainter.partitionStrokeGroups, PolyglotSurfaceTheme.lerp & LiquidSpringPhysics invariants', () {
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

      expect(LiquidSpringPhysics.rubberBand(0), 0.0);
      expect(LiquidSpringPhysics.rubberBand(-10), 0.0);
      final r20 = LiquidSpringPhysics.rubberBand(20);
      final r40 = LiquidSpringPhysics.rubberBand(40);
      expect(r40, greaterThan(r20));
      expect(r40 - r20, lessThan(r20));
      final sq = LiquidSpringPhysics.squashAndStretch(0.5);
      expect(sq.scaleX * sq.scaleY, closeTo(1.0, 0.03));
      final sim = LiquidSpringPhysics.createReboundSimulation(start: 48.0, velocity: 180.0);
      expect(sim.isDone(1.5), isTrue);
    });
  });
}
