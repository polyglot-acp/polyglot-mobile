part of 'pda_mcp_server.dart';

/// `polyglot_phone_use` (`/pu`) JSON-RPC dispatch and tool schemas for
/// [PdaMcpServer].
extension _PdaMcpPhoneUse on PdaMcpServer {
  Future<Map<String, Object?>> _dispatchPhoneUseRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
  }) async {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': PdaMcpServer.phoneUseServerName,
              'version': delegate.appVersion,
            },
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{
            'tools': _phoneUseToolDefinitions,
          },
        };

      case 'tools/call':
        final pu = phoneUseService;
        if (pu == null) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': const <String, Object?>{
              'isError': true,
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'text',
                  'text': '{"ok":false,"error":"Phone Use service is unavailable."}',
                },
              ],
            },
          };
        }
        final name = (params['name'] as String?)?.trim() ?? '';
        final args = params['arguments'] is Map<Object?, Object?>
            ? (params['arguments']! as Map<Object?, Object?>)
                  .cast<String, Object?>()
            : const <String, Object?>{};
        final sw = Stopwatch()..start();
        final payload = await _executePhoneUseTool(pu, name, args);
        sw.stop();
        final isError = payload['ok'] == false;
        if (isError) {
          PdaDiagnosticsLog.instance.warn(
            'pu',
            'MCP $name returned error (${sw.elapsedMilliseconds}ms): ${payload['error'] ?? 'unknown'}',
          );
        }

        final imageBase64 = payload[PhoneUseService.imageBase64Key] as String?;
        final imageMimeType =
            payload[PhoneUseService.imageMimeTypeKey] as String? ??
            'image/jpeg';
        final textPayload = Map<String, Object?>.of(payload)
          ..remove(PhoneUseService.imageBase64Key)
          ..remove(PhoneUseService.imageMimeTypeKey);

        final content = <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': jsonEncode(textPayload)},
          if (imageBase64 != null && imageBase64.isNotEmpty)
            <String, Object?>{
              'type': 'image',
              'data': imageBase64,
              'mimeType': imageMimeType,
            },
        ];

        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'isError': isError, 'content': content},
        };

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  Future<Map<String, Object?>> _executePhoneUseTool(
    PhoneUseService pu,
    String toolName,
    Map<String, Object?> args, {
    bool forceInlineImage = false,
  }) async {
    int? asInt(String key) {
      final v = args[key];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim());
      return null;
    }

    String? asString(String key) {
      final v = args[key];
      if (v is String) {
        final t = v.trim();
        return t.isEmpty ? null : t;
      }
      return null;
    }

    bool? asBool(String key) {
      final v = args[key];
      if (v is bool) return v;
      return null;
    }

    double? asDouble(String key) {
      final v = args[key];
      if (v is double) return v;
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v.trim());
      return null;
    }

    final inlineImage = forceInlineImage ? true : asBool('inlineImage');
    final returnScreenshot = asBool('returnScreenshot') ?? false;
    final screenshotMaxWidth = asInt('screenshotMaxWidth') ?? 720;
    final screenshotQuality = asInt('screenshotQuality') ?? 75;

    switch (toolName) {
      case 'pu_batch':
        final rawSteps = args['steps'];
        final steps = <Map<String, Object?>>[];
        if (rawSteps is List) {
          for (final item in rawSteps) {
            if (item is Map<Object?, Object?>) {
              steps.add(
                item.map((k, v) => MapEntry(k.toString(), v)),
              );
            }
          }
        }
        return pu.mcpBatch(
          steps: steps,
          stepDelayMs:
              asInt('stepDelayMs') ?? PhoneUseService.defaultBatchStepDelayMs,
          stopOnError: asBool('stopOnError') ?? true,
          stopOnWindowChange: asBool('stopOnWindowChange') ?? true,
          returnUiTree: asBool('returnUiTree') ?? true,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_status':
        return pu.mcpStatus();
      case 'pu_ui_tree':
        return pu.mcpInspectUiTree(
          maxNodes: asInt('maxNodes') ?? 160,
          maxDepth: asInt('maxDepth') ?? 18,
        );
      case 'pu_screenshot':
        return pu.mcpScreenshot(
          maxWidth: asInt('maxWidth') ?? 720,
          quality: asInt('quality') ?? 75,
          inlineImage: inlineImage,
        );
      case 'pu_click':
        return pu.mcpClick(
          elementId: asString('elementId'),
          viewId: asString('viewId'),
          text: asString('text'),
          desc: asString('desc'),
          contains: asString('contains'),
          index: asInt('index') ?? 0,
          x: asInt('x'),
          y: asInt('y'),
          normX: asDouble('normX'),
          normY: asDouble('normY'),
          longPress: args['longPress'] == true,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_swipe':
        return pu.mcpSwipe(
          fromX: asInt('fromX'),
          fromY: asInt('fromY'),
          toX: asInt('toX'),
          toY: asInt('toY'),
          direction: asString('direction'),
          durationMs: asInt('durationMs') ?? 320,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_type':
        final text = args['text'] is String ? args['text']! as String : '';
        return pu.mcpTypeText(
          text: text,
          elementId: asString('elementId'),
          viewId: asString('viewId'),
          targetText: asString('targetText'),
          desc: asString('desc'),
          contains: asString('contains'),
          index: asInt('index') ?? 0,
          clearFirst: args['clearFirst'] == true,
          submit: args['submit'] == true,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_key':
        return pu.mcpKey(
          asString('action') ?? '',
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_list_apps':
        return pu.mcpListApps(
          query: asString('query'),
          limit: asInt('limit') ?? 60,
        );
      case 'pu_open_app':
        return pu.mcpOpenApp(
          packageName: asString('packageName'),
          appName: asString('appName'),
          returnUiTree: asBool('returnUiTree') ?? true,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      default:
        return <String, Object?>{
          'ok': false,
          'error': 'Unknown Phone Use tool: $toolName',
        };
    }
  }

  static const List<Map<String, Object?>> _phoneUseToolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': 'pu_batch',
          'description':
              'Execute an ordered sequence of 1..20 Android UI actions in one round trip (click, type, swipe, key, open_app, wait) with default 100ms step delay, Kill-Switch & unexpected window-change protection, and automatic post-settle uiTree. Prefer live selectors (viewId/text/desc/contains) over numeric elementId inside multi-step batches.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['steps'],
            'properties': <String, Object?>{
              'steps': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 20,
                'description': 'Ordered list of actions to run sequentially.',
                'items': <String, Object?>{
                  'type': 'object',
                  'required': <String>['op'],
                  'properties': <String, Object?>{
                    'op': <String, Object?>{
                      'type': 'string',
                      'enum': <String>[
                        'click',
                        'type',
                        'swipe',
                        'key',
                        'open_app',
                        'wait',
                      ],
                    },
                    'elementId': <String, Object?>{'type': 'string'},
                    'viewId': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Android resource viewId (full or short suffix, e.g. "digit_4").',
                    },
                    'text': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Exact element text for click, or text to enter for type.',
                    },
                    'targetText': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Exact text/hint selector for finding the input box in type steps.',
                    },
                    'desc': <String, Object?>{
                      'type': 'string',
                      'description': 'Exact contentDescription selector.',
                    },
                    'contains': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Case-insensitive substring match against text or contentDescription.',
                    },
                    'index': <String, Object?>{
                      'type': 'integer',
                      'description': '0-based match index when selector matches multiple nodes.',
                    },
                    'x': <String, Object?>{'type': 'integer'},
                    'y': <String, Object?>{'type': 'integer'},
                    'normX': <String, Object?>{
                      'type': 'number',
                      'description':
                          'Normalized horizontal screen position 0.0..1.0 (resolution-independent).',
                    },
                    'normY': <String, Object?>{
                      'type': 'number',
                      'description':
                          'Normalized vertical screen position 0.0..1.0 (resolution-independent).',
                    },
                    'longPress': <String, Object?>{'type': 'boolean'},
                    'clearFirst': <String, Object?>{'type': 'boolean'},
                    'submit': <String, Object?>{
                      'type': 'boolean',
                      'description':
                          'Press IME Enter/Search/Send after typing (Android 11+).',
                    },
                    'direction': <String, Object?>{
                      'type': 'string',
                      'enum': <String>['up', 'down', 'left', 'right'],
                    },
                    'fromX': <String, Object?>{'type': 'integer'},
                    'fromY': <String, Object?>{'type': 'integer'},
                    'toX': <String, Object?>{'type': 'integer'},
                    'toY': <String, Object?>{'type': 'integer'},
                    'durationMs': <String, Object?>{'type': 'integer'},
                    'action': <String, Object?>{
                      'type': 'string',
                      'enum': <String>[
                        'back',
                        'home',
                        'recents',
                        'notifications',
                        'quick_settings',
                      ],
                    },
                    'packageName': <String, Object?>{'type': 'string'},
                    'appName': <String, Object?>{'type': 'string'},
                    'ms': <String, Object?>{
                      'type': 'integer',
                      'description': 'Sleep duration in milliseconds for wait op (0..5000).',
                    },
                    'waitForPackage': <String, Object?>{
                      'type': 'string',
                      'description': 'Event-driven wait until this package becomes foreground.',
                    },
                    'settleMs': <String, Object?>{'type': 'integer'},
                    'waitTimeoutMs': <String, Object?>{'type': 'integer'},
                    'delayAfterMs': <String, Object?>{'type': 'integer'},
                  },
                },
              },
              'stepDelayMs': <String, Object?>{
                'type': 'integer',
                'description': 'Default delay between consecutive steps in ms (default 100, range 0..2000).',
              },
              'stopOnError': <String, Object?>{
                'type': 'boolean',
                'description': 'Halt remaining steps on first step error (default true).',
              },
              'stopOnWindowChange': <String, Object?>{
                'type': 'boolean',
                'description': 'Halt if foreground app changes unexpectedly mid-batch (default true).',
              },
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Attach post-settle uiTree to the batch response (default true).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Capture a post-settle screenshot and save it to a rotating cache file (returns screenshotPath for fast read_file without an extra pu_screenshot turn).',
              },
              'screenshotMaxWidth': <String, Object?>{
                'type': 'integer',
                'description': 'Max width for returnScreenshot (default 720, range 240..1440).',
              },
              'screenshotQuality': <String, Object?>{
                'type': 'integer',
                'description': 'JPEG quality for returnScreenshot (default 75, range 35..95).',
              },
              'inlineImage': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Force including/omitting an inline MCP image block when returnScreenshot is true (defaults to omitting base64 when screenshotPath is written locally).',
              },
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Post-batch settle wait before reading uiTree/screenshot (default 300ms).',
              },
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_status',
          'description':
              'Check Android Phone Use readiness, AccessibilityService status, screenOn/deviceLocked state, screen dimensions, foreground app package, and Kill-Switch state.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
        },
        <String, Object?>{
          'name': 'pu_ui_tree',
          'description':
              'Inspect the active Android window accessibility tree with compact element IDs (e1, e2...), viewId, text, content descriptions, bounds, and center coordinates.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'maxNodes': <String, Object?>{
                'type': 'integer',
                'description': 'Max meaningful nodes to return (default 160, range 10..400).',
              },
              'maxDepth': <String, Object?>{
                'type': 'integer',
                'description': 'Max tree depth to traverse (default 18, range 2..32).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'pu_screenshot',
          'description':
              'Capture a compressed screenshot of the Android display via AccessibilityService (Android 11+, FLAG_SECURE protected). Also saves to a rotating cache file and returns screenshotPath for direct read_file inspection. Tip: for visual loops after actions, pass returnScreenshot:true on pu_batch/pu_click/pu_swipe/pu_type to save a round trip.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'maxWidth': <String, Object?>{
                'type': 'integer',
                'description': 'Max scaled width in pixels (default 720, range 240..1440).',
              },
              'quality': <String, Object?>{
                'type': 'integer',
                'description': 'JPEG compression quality (default 75, range 35..95).',
              },
              'inlineImage': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Include native MCP image block alongside screenshotPath (default true; pass false to return only screenshotPath metadata).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'pu_click',
          'description':
              'Tap or long-press a UI element by live selector (viewId/text/desc/contains), elementId from pu_ui_tree, normalized coordinates normX/normY (0.0..1.0), or explicit physical screen coordinates (x, y). Optionally wait/settle and return the updated uiTree.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'elementId': <String, Object?>{
                'type': 'string',
                'description': 'Element ID from the latest pu_ui_tree call (e.g. "e4").',
              },
              'viewId': <String, Object?>{
                'type': 'string',
                'description': 'Live Android resource ID selector (full or short suffix, e.g. "digit_4").',
              },
              'text': <String, Object?>{
                'type': 'string',
                'description': 'Live exact text match selector (drift-resistant).',
              },
              'desc': <String, Object?>{
                'type': 'string',
                'description': 'Live exact contentDescription selector.',
              },
              'contains': <String, Object?>{
                'type': 'string',
                'description': 'Live case-insensitive substring match against text or desc.',
              },
              'index': <String, Object?>{
                'type': 'integer',
                'description': '0-based match index when selector matches multiple nodes (default 0).',
              },
              'x': <String, Object?>{'type': 'integer'},
              'y': <String, Object?>{'type': 'integer'},
              'normX': <String, Object?>{
                'type': 'number',
                'description':
                    'Normalized horizontal coordinate 0.0..1.0 (recommended when clicking from pu_screenshot).',
              },
              'normY': <String, Object?>{
                'type': 'number',
                'description':
                    'Normalized vertical coordinate 0.0..1.0 (recommended when clicking from pu_screenshot).',
              },
              'longPress': <String, Object?>{
                'type': 'boolean',
                'description': 'Hold for 650ms instead of a short tap (default false).',
              },
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Settle briefly and attach refreshed uiTree (default false).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Settle briefly and capture a post-action screenshot to screenshotPath (default false).',
              },
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Settle delay in ms before reading uiTree/screenshot (default 300ms).',
              },
              'waitForPackage': <String, Object?>{
                'type': 'string',
                'description': 'Event-driven wait for a target package before reading uiTree.',
              },
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_swipe',
          'description':
              'Swipe/scroll the Android screen either by named direction (up|down|left|right) or explicit pixel coordinates. Optionally settle and attach refreshed uiTree.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'direction': <String, Object?>{
                'type': 'string',
                'enum': <String>['up', 'down', 'left', 'right'],
                'description': 'Convenience swipe direction (up scrolls down a feed).',
              },
              'fromX': <String, Object?>{'type': 'integer'},
              'fromY': <String, Object?>{'type': 'integer'},
              'toX': <String, Object?>{'type': 'integer'},
              'toY': <String, Object?>{'type': 'integer'},
              'durationMs': <String, Object?>{
                'type': 'integer',
                'description': 'Gesture duration in milliseconds (default 320, range 60..2000).',
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_type',
          'description':
              'Enter Unicode/ASCII text using a 3-tier input chain: (1) Accessibility ACTION_SET_TEXT with refresh verification, (2) Android 13+ AccessibilityService direct IME commitText (works even in empty-UI-tree apps like WeChat once the input box is focused), (3) Android ClipboardManager paste/staging fallback. Supports live selectors, optional submit, returnUiTree, and returnScreenshot.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['text'],
            'properties': <String, Object?>{
              'text': <String, Object?>{'type': 'string'},
              'elementId': <String, Object?>{
                'type': 'string',
                'description': 'Optional editable elementId from pu_ui_tree; defaults to focused input.',
              },
              'viewId': <String, Object?>{
                'type': 'string',
                'description': 'Live Android resource ID selector for the input field.',
              },
              'targetText': <String, Object?>{
                'type': 'string',
                'description': 'Live exact current text/hint selector for the input field.',
              },
              'desc': <String, Object?>{
                'type': 'string',
                'description': 'Live exact contentDescription selector for the input field.',
              },
              'contains': <String, Object?>{
                'type': 'string',
                'description': 'Live case-insensitive substring selector for the input field.',
              },
              'index': <String, Object?>{'type': 'integer'},
              'clearFirst': <String, Object?>{
                'type': 'boolean',
                'description': 'Replace existing field text instead of appending (default false).',
              },
              'submit': <String, Object?>{
                'type': 'boolean',
                'description': 'Trigger IME Enter/Search/Send after typing (default false).',
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_key',
          'description':
              'Perform an Android system navigation action: back, home, recents, notifications, or quick_settings. Optionally settle and attach refreshed uiTree or screenshotPath.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['action'],
            'properties': <String, Object?>{
              'action': <String, Object?>{
                'type': 'string',
                'enum': <String>[
                  'back',
                  'home',
                  'recents',
                  'notifications',
                  'quick_settings',
                ],
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_list_apps',
          'description':
              'List installed launchable Android apps (optionally filtered by name or package substring).',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'query': <String, Object?>{'type': 'string'},
              'limit': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_open_app',
          'description':
              'Launch an installed Android app by exact packageName or human-readable appName (sensitive banking/payment apps are blocked). Waits for the launched package to settle and returns uiTree by default.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'packageName': <String, Object?>{'type': 'string'},
              'appName': <String, Object?>{'type': 'string'},
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Wait for app window to settle and attach uiTree (default true).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Wait for app window to settle and save a screenshot to screenshotPath (default false).',
              },
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Post-launch settle delay in ms (default 450ms).',
              },
              'waitTimeoutMs': <String, Object?>{
                'type': 'integer',
                'description': 'Max ms to wait for launched package to enter foreground (default 3000ms).',
              },
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
      ];
}
