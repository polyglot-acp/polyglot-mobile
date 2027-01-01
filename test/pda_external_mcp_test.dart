import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_external_mcp_controller.dart';
import 'package:polyglot_mobile/state/pda_keyring_channel.dart';
import 'package:polyglot_mobile/ui/settings/external_mcp_settings_section.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';


final class _FakeKeyringGatewayClient implements KeyringGatewayClient {
  _FakeKeyringGatewayClient({
    this.vaultAvailable = true,
    this.securityLevel = KeyringSecurityLevel.androidStrongbox,
    List<KeyringConnectorSummary>? initialConnectors,
  }) : _connectors = List<KeyringConnectorSummary>.of(
         initialConnectors ?? const <KeyringConnectorSummary>[],
       );

  bool vaultAvailable;
  KeyringSecurityLevel securityLevel;
  final List<KeyringConnectorSummary> _connectors;

  final List<String> controlOps = <String>[];
  final List<String> dataOps = <String>[];
  final List<KeyringCallerContext> recordedCallers = <KeyringCallerContext>[];
  final List<({String connectorId, String apiKey})> submittedApiKeys =
      <({String connectorId, String apiKey})>[];
  final List<({String state, String code, String? iss})> manualCallbacks =
      <({String state, String code, String? iss})>[];

  KeyringOAuthFlowStatus nextOAuthStatus = KeyringOAuthFlowStatus.pending;
  int oauthPollCount = 0;
  int? completeAfterPolls;
  bool requireApprovalOnCall = false;
  bool closed = false;

  void _ensureAvailable() {
    if (!vaultAvailable) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'libkeyring_ffi.so is not bundled in this build.',
      );
    }
  }

  @override
  Future<KeyringVaultStatus> vaultStatus() async {
    controlOps.add('vault.status');
    _ensureAvailable();
    return KeyringVaultStatus(
      backendId: 'android-keystore',
      securityLevel: securityLevel,
      keyId: 'kek-example-01',
      connectorCount: _connectors.length,
    );
  }

  @override
  Future<List<KeyringConnectorSummary>> listConnectors() async {
    controlOps.add('connector.list');
    _ensureAvailable();
    return List<KeyringConnectorSummary>.unmodifiable(_connectors);
  }

  @override
  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    controlOps.add('connector.upsert');
    _ensureAvailable();
    final now = DateTime.utc(2027, 1, 1, 12, 0);
    final summary = KeyringConnectorSummary(
      config: KeyringConnectorConfig(
        id: request.id,
        name: request.name,
        endpointUrl: request.endpointUrl,
        authMode: request.authMode,
        policy: request.policy,
        apiKeyHeaderName: request.apiKeyHeaderName,
        apiKeyPrefix: request.apiKeyPrefix,
        oauthScopes: request.oauthScopes,
        staticClientId: request.staticClientId,
        credentialEpoch: 1,
        createdAt: now,
        updatedAt: now,
      ),
      authStatus: KeyringAuthStatus.unauthenticated,
      cachedToolCount: 0,
    );
    final idx = _connectors.indexWhere((c) => c.config.id == request.id);
    if (idx >= 0) {
      _connectors[idx] = summary;
    } else {
      _connectors.add(summary);
    }
    return KeyringUpsertConnectorResult(
      connector: summary,
      credentialsInvalidated: idx >= 0,
    );
  }

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    controlOps.add('connector.delete');
    _ensureAvailable();
    final before = _connectors.length;
    _connectors.removeWhere((c) => c.config.id == connectorId);
    return KeyringDeleteConnectorResult(
      connectorId: connectorId,
      deleted: _connectors.length < before,
      remoteRevoked: true,
    );
  }

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    controlOps.add('connector.set_policy');
    _ensureAvailable();
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    if (idx < 0) {
      throw KeyringGatewayException.coded(
        'connector_not_found',
        'Connector "$connectorId" not found.',
      );
    }
    final old = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: KeyringConnectorConfig(
        id: old.config.id,
        name: old.config.name,
        endpointUrl: old.config.endpointUrl,
        authMode: old.config.authMode,
        policy: policy,
        credentialEpoch: old.config.credentialEpoch,
        createdAt: old.config.createdAt,
        updatedAt: DateTime.utc(2027, 1, 1, 12, 5),
      ),
      authStatus: old.authStatus,
      expiresAt: old.expiresAt,
      cachedToolCount: old.cachedToolCount,
    );
    _connectors[idx] = updated;
    return updated;
  }

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    controlOps.add('connector.set_api_key');
    _ensureAvailable();
    submittedApiKeys.add((connectorId: connectorId, apiKey: apiKey));
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    if (idx < 0) {
      throw KeyringGatewayException.coded(
        'connector_not_found',
        'Connector "$connectorId" not found.',
      );
    }
    final old = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: old.config,
      authStatus: KeyringAuthStatus.authorized,
      cachedToolCount: old.cachedToolCount,
    );
    _connectors[idx] = updated;
    return updated;
  }

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) async {
    controlOps.add('connector.start_oauth');
    _ensureAvailable();
    return KeyringOAuthStartResult(
      connectorId: connectorId,
      authorizeUrl: 'https://auth.example.com/authorize?state=st-example-1',
      redirectUri: 'http://127.0.0.1:43123/callback',
      state: 'st-example-1',
    );
  }

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) async {
    controlOps.add('connector.oauth_status');
    _ensureAvailable();
    oauthPollCount++;
    final status =
        (completeAfterPolls != null && oauthPollCount >= completeAfterPolls!)
        ? KeyringOAuthFlowStatus.completed
        : nextOAuthStatus;
    final target = _connectors.isNotEmpty ? _connectors.first : null;
    if (status == KeyringOAuthFlowStatus.completed && target != null) {
      _connectors[0] = KeyringConnectorSummary(
        config: target.config,
        authStatus: KeyringAuthStatus.authorized,
        cachedToolCount: target.cachedToolCount,
      );
    }
    return KeyringOAuthStatusResult(
      state: state,
      connectorId: target?.config.id ?? 'acme-docs',
      status: status,
      connector: status == KeyringOAuthFlowStatus.completed
          ? (_connectors.isNotEmpty ? _connectors.first : null)
          : null,
    );
  }

  @override
  Future<KeyringConnectorSummary> completeOAuthCallback({
    required String state,
    required String code,
    String? iss,
  }) async {
    controlOps.add('connector.complete_oauth_callback');
    _ensureAvailable();
    manualCallbacks.add((state: state, code: code, iss: iss));
    final idx = _connectors.isNotEmpty ? 0 : -1;
    if (idx < 0) {
      throw KeyringGatewayException.coded(
        'connector_not_found',
        'No connector registered.',
      );
    }
    final old = _connectors[idx];
    final updated = KeyringConnectorSummary(
      config: old.config,
      authStatus: KeyringAuthStatus.authorized,
      cachedToolCount: old.cachedToolCount,
    );
    _connectors[idx] = updated;
    return updated;
  }

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    controlOps.add('connector.revoke');
    _ensureAvailable();
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    if (idx >= 0) {
      final old = _connectors[idx];
      _connectors[idx] = KeyringConnectorSummary(
        config: old.config,
        authStatus: KeyringAuthStatus.unauthenticated,
        cachedToolCount: 0,
      );
    }
    return KeyringRevokeOutcome(
      connectorId: connectorId,
      localCleared: true,
      remoteRevoked: true,
    );
  }

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    controlOps.add('connector.sync_catalog');
    _ensureAvailable();
    final idx = _connectors.indexWhere((c) => c.config.id == connectorId);
    final tool = KeyringToolDescriptor(
      connectorId: connectorId,
      connectorName: idx >= 0 ? _connectors[idx].config.name : connectorId,
      name: 'list_records',
      description: 'List synthetic example records',
      inputSchema: const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
      annotations: const KeyringToolAnnotations(readOnlyHint: true),
    );
    if (idx >= 0) {
      final old = _connectors[idx];
      _connectors[idx] = KeyringConnectorSummary(
        config: old.config,
        authStatus: old.authStatus,
        expiresAt: old.expiresAt,
        cachedToolCount: 1,
      );
    }
    return KeyringSyncCatalogResult(
      connectorId: connectorId,
      toolCount: 1,
      tools: <KeyringToolDescriptor>[tool],
    );
  }

  @override
  Future<String> issueApprovalToken(String bindingDigest) async {
    controlOps.add('approval.issue');
    _ensureAvailable();
    return 'tok-approved-$bindingDigest';
  }

  @override
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  ) async {
    dataOps.add('external_mcp.search');
    recordedCallers.add(request.caller);
    _ensureAvailable();
    return KeyringSearchToolsResult(
      tools: <KeyringToolDescriptor>[
        KeyringToolDescriptor(
          connectorId: request.connectorId ?? 'acme-docs',
          connectorName: 'Acme Docs',
          name: 'search_notes',
          description: 'Search workspace notes',
          inputSchema: const <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'q': <String, Object?>{'type': 'string'},
            },
          },
          annotations: const KeyringToolAnnotations(readOnlyHint: true),
        ),
      ],
      totalMatched: 1,
    );
  }

  @override
  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    dataOps.add('external_mcp.call');
    recordedCallers.add(caller);
    _ensureAvailable();
    if (requireApprovalOnCall &&
        (caller.approvalToken == null || caller.approvalToken!.isEmpty)) {
      return KeyringCallToolApprovalRequired(
        challenge: KeyringApprovalChallenge(
          connectorId: connectorId,
          toolName: toolName,
          destructive: true,
          summary: 'Write operation on $connectorId/$toolName',
          bindingDigest: 'sha256:example-digest-01',
        ),
      );
    }
    return KeyringCallToolCompleted(
      content: <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': 'Executed $connectorId/$toolName',
        },
      ],
      isError: false,
    );
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

KeyringConnectorSummary _sampleConnector({
  String id = 'acme-docs',
  String name = 'Acme Docs',
  KeyringAuthMode authMode = KeyringAuthMode.oauth21,
  KeyringPermissionPolicy policy = KeyringPermissionPolicy.standard,
  KeyringAuthStatus authStatus = KeyringAuthStatus.authorized,
  int cachedToolCount = 3,
}) {
  final ts = DateTime.utc(2027, 1, 1, 10, 0);
  return KeyringConnectorSummary(
    config: KeyringConnectorConfig(
      id: id,
      name: name,
      endpointUrl: 'https://mcp.example.com/v1',
      authMode: authMode,
      policy: policy,
      credentialEpoch: 1,
      createdAt: ts,
      updatedAt: ts,
    ),
    authStatus: authStatus,
    cachedToolCount: cachedToolCount,
  );
}

Widget _wrapMobileApp(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(
    brightness: Brightness.light,
    accentId: AccentPreset.all.first.id,
  ),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MethodChannelKeyringClient', () {
    const channel = MethodChannel(kPdaKeyringMethodChannelName);
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'openAuthorizeUrl') {
              return true;
            }
            if (call.method == 'dispose') {
              return true;
            }
            final args = (call.arguments as Map<Object?, Object?>)
                .cast<String, Object?>();
            final req =
                (jsonDecode(args['requestJson']! as String)
                        as Map<Object?, Object?>)
                    .cast<String, Object?>();
            final id = req['id'] as String?;
            final op = req['op'] as String?;
            if (call.method == 'callControlJson' && op == 'vault.status') {
              return jsonEncode(<String, Object?>{
                'version': 1,
                'id': id,
                'ok': true,
                'result': <String, Object?>{
                  'backendId': 'android-keystore',
                  'securityLevel': 'android_strongbox',
                  'keyId': 'kek-01',
                  'connectorCount': 0,
                },
              });
            }
            if (call.method == 'callDataJson' && op == 'external_mcp.search') {
              return jsonEncode(<String, Object?>{
                'version': 1,
                'id': id,
                'ok': true,
                'result': <String, Object?>{
                  'tools': const <Object?>[],
                  'totalMatched': 0,
                },
              });
            }
            return jsonEncode(<String, Object?>{
              'version': 1,
              'id': id,
              'ok': false,
              'error': const <String, Object?>{
                'code': 'vault_unavailable',
                'message': 'libkeyring_ffi.so missing',
              },
            });
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'routes control ops to callControlJson and data ops to callDataJson',
      () async {
        final client = MethodChannelKeyringClient(forceAndroidPlatform: true);
        final status = await client.vaultStatus();
        expect(status.securityLevel, KeyringSecurityLevel.androidStrongbox);
        expect(calls.last.method, 'callControlJson');

        final search = await client.searchExternalTools(
          const KeyringSearchToolsRequest(
            caller: KeyringCallerContext(
              nodeId: 'android-local',
              sessionId: 'sess-1',
            ),
            query: 'docs',
          ),
        );
        expect(search.totalMatched, 0);
        expect(calls.last.method, 'callDataJson');

        await client.close();
        expect(calls.last.method, 'dispose');
      },
    );

    test('openAuthorizeUrl enforces strict https:// scheme', () async {
      final client = MethodChannelKeyringClient(forceAndroidPlatform: true);
      final ok = await client.openAuthorizeUrl(
        'https://auth.example.com/authorize?state=abc',
      );
      expect(ok, isTrue);
      expect(calls.single.method, 'openAuthorizeUrl');

      for (final bad in <String>[
        'http://auth.example.com/authorize',
        'javascript:alert(1)',
        'intent://example.com#Intent;end',
        'https:///missing-host',
      ]) {
        await expectLater(
          () => client.openAuthorizeUrl(bad),
          throwsA(
            isA<KeyringGatewayException>().having(
              (e) => e.code,
              'code',
              'invalid_request',
            ),
          ),
        );
      }
      expect(calls.length, 1);
    });

    test('maps unavailable native library cleanly to vault_unavailable', () async {
      final client = MethodChannelKeyringClient(forceAndroidPlatform: false);
      await expectLater(
        client.vaultStatus,
        throwsA(
          isA<KeyringGatewayException>().having(
            (e) => e.code,
            'code',
            'vault_unavailable',
          ),
        ),
      );
    });
  });

  group('PdaExternalMcpController', () {
    test('polls OAuth until completed and auto-syncs tool catalog', () {
      fakeAsync((async) {
        final fakeClient = _FakeKeyringGatewayClient(
          initialConnectors: <KeyringConnectorSummary>[
            _sampleConnector(
              authStatus: KeyringAuthStatus.unauthenticated,
              cachedToolCount: 0,
            ),
          ],
        )..completeAfterPolls = 2;
        final openedUrls = <String>[];
        final controller = PdaExternalMcpController(
          client: fakeClient,
          openAuthorizeUrl: (url) async {
            openedUrls.add(url);
            return true;
          },
          oauthPollInterval: const Duration(seconds: 2),
          oauthPollTimeout: const Duration(minutes: 5),
          clock: () => async.getClock(DateTime.utc(2027, 1, 1, 12, 0)).now(),
        );

        unawaited(controller.startOAuth('acme-docs', connectorName: 'Acme Docs'));
        async.flushMicrotasks();
        expect(openedUrls, hasLength(1));
        expect(controller.hasActiveOAuth, isTrue);

        async.elapse(const Duration(seconds: 2));
        expect(fakeClient.oauthPollCount, 1);
        expect(controller.hasActiveOAuth, isTrue);

        async.elapse(const Duration(seconds: 2));
        expect(fakeClient.oauthPollCount, 2);
        expect(controller.hasActiveOAuth, isFalse);
        expect(fakeClient.controlOps, contains('connector.sync_catalog'));
        expect(controller.connectors.single.cachedToolCount, 1);

        controller.dispose();
      });
    });

    test('stops OAuth polling after 5-minute timeout', () {
      fakeAsync((async) {
        final fakeClient = _FakeKeyringGatewayClient(
          initialConnectors: <KeyringConnectorSummary>[
            _sampleConnector(authStatus: KeyringAuthStatus.unauthenticated),
          ],
        );
        final controller = PdaExternalMcpController(
          client: fakeClient,
          openAuthorizeUrl: (_) async => true,
          oauthPollInterval: const Duration(seconds: 30),
          oauthPollTimeout: const Duration(minutes: 5),
          clock: () => async.getClock(DateTime.utc(2027, 1, 1, 12, 0)).now(),
        );

        unawaited(controller.startOAuth('acme-docs', connectorName: 'Acme Docs'));
        async.flushMicrotasks();
        expect(controller.hasActiveOAuth, isTrue);

        async.elapse(const Duration(minutes: 5, seconds: 31));
        expect(controller.hasActiveOAuth, isFalse);
        expect(controller.lastError, contains('timed out'));

        final pollsAtTimeout = fakeClient.oauthPollCount;
        async.elapse(const Duration(minutes: 2));
        expect(fakeClient.oauthPollCount, pollsAtTimeout);

        controller.dispose();
      });
    });

    test('parses and completes manual OAuth callback URL fallback', () async {
      final fakeClient = _FakeKeyringGatewayClient(
        initialConnectors: <KeyringConnectorSummary>[
          _sampleConnector(authStatus: KeyringAuthStatus.unauthenticated),
        ],
      );
      final controller = PdaExternalMcpController(
        client: fakeClient,
        openAuthorizeUrl: (_) async => false,
      );

      final parsed = PdaExternalMcpController.parseManualOAuthInput(
        'http://127.0.0.1:43123/callback?code=code-123&state=st-example-1&iss=https%3A%2F%2Fauth.example.com',
      );
      expect(parsed, isNotNull);
      expect(parsed!.code, 'code-123');
      expect(parsed.state, 'st-example-1');
      expect(parsed.iss, 'https://auth.example.com');

      await controller.startOAuth('acme-docs', connectorName: 'Acme Docs');
      await controller.completeManualOAuthCallback(
        code: parsed.code,
        state: parsed.state,
        iss: parsed.iss,
      );
      expect(controller.hasActiveOAuth, isFalse);
      expect(fakeClient.manualCallbacks.single.code, 'code-123');
      expect(fakeClient.manualCallbacks.single.iss, 'https://auth.example.com');

      controller.dispose();
    });
  });

  group('ExternalMcpSettingsSection widget', () {
    testWidgets(
      'omits Add Connector button and guides users to configure via agent when empty',
      (tester) async {
        final fakeClient = _FakeKeyringGatewayClient(
          securityLevel: KeyringSecurityLevel.androidStrongbox,
        );
        final controller = PdaExternalMcpController(client: fakeClient);
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _wrapMobileApp(ExternalMcpSettingsSection(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('android_strongbox'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-refresh-btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-add-btn')),
          findsNothing,
        );
        expect(find.text('Add Connector'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-empty-state')),
          findsOneWidget,
        );
        expect(find.textContaining('Ask any agent in chat'), findsOneWidget);
        expect(find.textContaining('Authorize'), findsOneWidget);
      },
    );

    testWidgets(
      'displays vault status, toggles policy, sets obscured API key, syncs, revokes, and confirms delete',
      (tester) async {
        final fakeClient = _FakeKeyringGatewayClient(
          securityLevel: KeyringSecurityLevel.androidStrongbox,
          initialConnectors: <KeyringConnectorSummary>[
            _sampleConnector(
              id: 'acme-api',
              name: 'Acme API',
              authMode: KeyringAuthMode.apiKey,
              authStatus: KeyringAuthStatus.unauthenticated,
              cachedToolCount: 0,
            ),
          ],
        );
        final controller = PdaExternalMcpController(client: fakeClient);
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _wrapMobileApp(ExternalMcpSettingsSection(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('android_strongbox'), findsOneWidget);
        expect(find.text('Acme API'), findsOneWidget);
        expect(find.text('https://mcp.example.com/v1'), findsOneWidget);
        expect(find.text('0 tools'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-add-btn')),
          findsNothing,
        );
        expect(find.text('Add Connector'), findsNothing);

        // Toggle policy Standard -> Read Only.
        await tester.tap(find.text('Read Only'));
        await tester.pumpAndSettle();
        expect(fakeClient.controlOps, contains('connector.set_policy'));
        expect(
          controller.connectors.single.config.policy,
          KeyringPermissionPolicy.readOnly,
        );

        // Set API key via dedicated obscured dialog.
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-apikey-acme-api')),
        );
        await tester.pumpAndSettle();
        final apiKeyField = tester.widget<TextField>(
          find.byKey(const ValueKey<String>('ext-mcp-api-key-input')),
        );
        expect(apiKeyField.obscureText, isTrue);
        await tester.enterText(
          find.byKey(const ValueKey<String>('ext-mcp-api-key-input')),
          'sk-example-secret-123',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-api-key-save-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          fakeClient.submittedApiKeys.single.apiKey,
          'sk-example-secret-123',
        );
        expect(find.text('Authorized'), findsOneWidget);

        // Sync catalog.
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-sync-acme-api')),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 tool'), findsOneWidget);

        // Revoke (RFC 7009).
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-revoke-acme-api')),
        );
        await tester.pumpAndSettle();
        expect(fakeClient.controlOps, contains('connector.revoke'));
        expect(find.text('Unauthenticated'), findsOneWidget);

        // Two-step delete confirmation.
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-delete-acme-api')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('external-mcp-delete-dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-delete-confirm-btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Acme API'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-empty-state')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders cleanly on narrow 360x792 viewport and completes OAuth manual callback fallback',
      (tester) async {
        tester.view.physicalSize = const Size(360, 792);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fakeClient = _FakeKeyringGatewayClient(
          securityLevel: KeyringSecurityLevel.androidTee,
          initialConnectors: <KeyringConnectorSummary>[
            _sampleConnector(
              id: 'acme-oauth',
              name: 'Acme OAuth Workspace',
              authMode: KeyringAuthMode.oauth21,
              authStatus: KeyringAuthStatus.unauthenticated,
              cachedToolCount: 0,
            ),
          ],
        );
        final controller = PdaExternalMcpController(
          client: fakeClient,
          openAuthorizeUrl: (_) async => true,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _wrapMobileApp(ExternalMcpSettingsSection(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('android_tee'), findsOneWidget);
        expect(find.text('Acme OAuth Workspace'), findsOneWidget);
        expect(find.text('Add Connector'), findsNothing);
        expect(tester.takeException(), isNull);

        // Start OAuth and verify active banner + manual callback dialog.
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-auth-acme-oauth')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const ValueKey<String>('ext-mcp-oauth-pending-banner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-manual-oauth-btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.enterText(
          find.byKey(const ValueKey<String>('ext-mcp-manual-oauth-code')),
          'http://127.0.0.1:43123/callback?code=manual-code-9&state=st-example-1',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('ext-mcp-manual-oauth-submit-btn')),
        );
        await tester.pumpAndSettle();

        expect(fakeClient.manualCallbacks.single.code, 'manual-code-9');
        expect(controller.hasActiveOAuth, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('shows vault_unavailable cleanly when native library is missing', (
      tester,
    ) async {
      final fakeClient = _FakeKeyringGatewayClient(vaultAvailable: false);
      final controller = PdaExternalMcpController(client: fakeClient);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapMobileApp(ExternalMcpSettingsSection(controller: controller)),
      );
      await tester.pumpAndSettle();

      expect(find.text('vault_unavailable'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('ext-mcp-add-btn')),
        findsNothing,
      );
      expect(find.text('Add Connector'), findsNothing);
    });
  });
}
