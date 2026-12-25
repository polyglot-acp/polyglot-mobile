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
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial.dart';
import 'package:polyglot_mobile/ui/widgets/assistant_markdown_blocks.dart';
import 'package:polyglot_mobile/ui/widgets/inline_image_lightbox.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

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
                  'type': kWireAssistantMessage,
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

        // Room Mode active by default:
        // Standalone CoT button & legacy RoomCurtainThread are retired (TD-006).
        expect(find.byType(SkyIslandTopArcDial), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('chat-toggle-cot')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('room-curtain-thread')),
          findsNothing,
        );
        // Calm placeholder from room_pack.json overlay.
        expect(find.text('Write something quiet…'), findsOneWidget);
        // Optional footer mark and whisper render cleanly.
        expect(
          find.byKey(const ValueKey<String>('room-footer-strokes')),
          findsOneWidget,
        );
        expect(find.text('quiet note'), findsOneWidget);
        // Developer config pills, speaker headers, and quiet read-only tools
        // are hidden in Room Mode.
        expect(
          find.byKey(const ValueKey<String>('composer-cfg-model')),
          findsNothing,
        );
        expect(find.text('Polyglot PDA'), findsNothing);
        expect(find.text('Gemini Neon'), findsNothing);
        expect(find.text('quiet_read_file'), findsNothing);
        expect(find.byType(ActivityStepGroupCard), findsNothing);
        // ROOM completely hides CoT (sole cognitive mode switch).
        expect(find.text('Thought'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('thought-pill-th-1')),
          findsNothing,
        );
        // SAFETY INVARIANT: pending approvals remain visible and whitelisted
        // high-impact / approval / failed actions surface via RoomActionStatusPill.
        expect(find.text('Permission Required'), findsOneWidget);
        expect(find.text('Allow once'), findsOneWidget);
        final actionPill = find.byKey(
          const ValueKey<String>('room-action-pill-tc-quiet-2'),
        );
        expect(actionPill, findsOneWidget);
        await tester.tap(actionPill);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Opaque runner step'), findsOneWidget);
        expect(find.text('camel_permission_check'), findsOneWidget);
        expect(find.text('deploy_check_failed'), findsOneWidget);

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

        // Stage-1 drag on SkyIslandTopArcDial switches ROOM -> STUDIO with ZERO snackbar toast.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.byType(SnackBar), findsNothing);
        expect(controller.isStudioMode, isTrue);
        // Permanent composer pill stack is gone (TD-005); CoT button is retired (TD-006).
        expect(
          find.byKey(const ValueKey<String>('chat-toggle-cot')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('composer-cfg-model')),
          findsNothing,
        );
        expect(find.byType(ActivityStepGroupCard), findsOneWidget);
        expect(find.text('Polyglot PDA'), findsOneWidget);

        // Stage-1 drag again returns STUDIO -> ROOM with zero toast.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.byType(SnackBar), findsNothing);
        expect(controller.isRoomMode, isTrue);
        expect(find.byType(ActivityStepGroupCard), findsNothing);
        expect(find.text('Permission Required'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('room-action-pill-tc-quiet-2')),
          findsOneWidget,
        );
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
                  'type': kWireAssistantMessage,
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
        expect(find.byType(SkyIslandTopArcDial), findsOneWidget);
        expect(
          find.textContaining('Readable warm paper contrast in daylight.', findRichText: true),
          findsWidgets,
        );
      },
    );
  });

  group('Quoted prompt formatting & link taps (TD-007)', () {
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
      'retires legacy tap-a-paragraph quote bar while preserving inline Markdown link taps',
      (tester) async {
        String? openedUrl;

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
            browserChannel,
            null,
          );
        });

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
                  'type': kWireAssistantMessage,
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

        // Tapping a paragraph must NOT open the retired legacy quote bar.
        await tester.tap(
          find.byKey(const ValueKey<String>('assistant-paragraph-a-quote::0')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('room-paragraph-action-bar')),
          findsNothing,
        );
        expect(find.text('Quote & ask'), findsNothing);

        // Tapping the inline Markdown link still opens the URL directly.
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
                  'type': kWireAssistantMessage,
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
