import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// ADR 0012 architectural governance ratchet for `polyglot-mobile`.
///
/// Enforces:
/// 1. `lib/state/` stays free of Flutter widget and UI-kit imports.
/// 2. `package:flutter/services.dart` in `lib/state/` is confined to explicit
///    platform-channel bridge files.
/// 3. Shrink-only line-count ceilings on existing monoliths (`> 1,000` LOC)
///    and a `1,000` LOC cap on all other `lib/**/*.dart` files.
/// 4. Release `AndroidManifest.xml` never sets `usesCleartextTraffic="true"`.
const Set<String> _stateServicesAllowlist = <String>{
  'lib/state/local_acpd_service.dart',
  'lib/state/pda_attachments.dart',
  'lib/state/pda_keep_alive_coordinator.dart',
  'lib/state/pda_self_updater.dart',
  'lib/state/phone_use_service.dart',
};

const List<String> _forbiddenStateImportPrefixes = <String>[
  'package:flutter/material.dart',
  'package:flutter/widgets.dart',
  'package:flutter/cupertino.dart',
  'package:material_ui/',
  'package:polyglot_ui_kit/',
];

const int _defaultFileLineCeiling = 1000;

/// Shrink-only ceilings for files currently exceeding [_defaultFileLineCeiling].
/// Lower these values whenever a Wave decomposes or trims a monolith; never
/// raise them casually without an explicit ADR/Wave rationale.
const Map<String, int> _legacyMonolithLineCeilings = <String, int>{
  'lib/state/pda_mcp_server.dart': 2977,
  'lib/state/local_acpd_service.dart': 2904,
  'lib/ui/chat_screen.dart': 2808,
  'lib/state/pda_controller.dart': 2362,
  'lib/state/phone_use_service.dart': 2188,
  'lib/ui/sheets/settings_sheet.dart': 1963,
  'lib/ui/nodes_sessions_screen.dart': 1643,
  'lib/state/pda_session_mirror.dart': 1442,
  'lib/state/pda_relay_host_bridge.dart': 1330,
  'lib/ui/sheets/local_providers_sheet.dart': 1083,
  'lib/state/local_session_store.dart': 1026,
};

final RegExp _importPattern = RegExp(
  r'''^\s*import\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

String _normalizePath(String path) => path.replaceAll('\\', '/');

List<File> _dartFilesUnder(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) {
    fail('Expected directory $root to exist');
  }
  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => _normalizePath(a.path).compareTo(_normalizePath(b.path)));
  return files;
}

void main() {
  group('ADR 0012 architecture boundary ratchet', () {
    test('lib/state/ has zero Flutter widget or UI-kit imports', () {
      final violations = <String>[];
      for (final file in _dartFilesUnder('lib/state')) {
        final relPath = _normalizePath(file.path);
        final content = file.readAsStringSync();
        for (final match in _importPattern.allMatches(content)) {
          final uri = match.group(1)!;
          for (final forbidden in _forbiddenStateImportPrefixes) {
            if (uri == forbidden || uri.startsWith(forbidden)) {
              violations.add('$relPath imports forbidden UI library "$uri"');
            }
          }
        }
      }
      expect(
        violations,
        isEmpty,
        reason: violations.join('\n'),
      );
    });

    test('package:flutter/services.dart in lib/state/ is allowlisted', () {
      final violations = <String>[];
      for (final file in _dartFilesUnder('lib/state')) {
        final relPath = _normalizePath(file.path);
        final content = file.readAsStringSync();
        final importsServices = _importPattern
            .allMatches(content)
            .any((m) => m.group(1) == 'package:flutter/services.dart');
        if (importsServices && !_stateServicesAllowlist.contains(relPath)) {
          violations.add(
            '$relPath imports package:flutter/services.dart outside the '
            'platform-bridge allowlist',
          );
        }
      }
      expect(
        violations,
        isEmpty,
        reason: violations.join('\n'),
      );
    });

    test('lib/**/*.dart files obey shrink-only LOC ceilings', () {
      final violations = <String>[];
      final seenLegacy = <String>{};

      for (final file in _dartFilesUnder('lib')) {
        final relPath = _normalizePath(file.path);
        final lineCount = file.readAsLinesSync().length;
        final ceiling =
            _legacyMonolithLineCeilings[relPath] ?? _defaultFileLineCeiling;
        if (_legacyMonolithLineCeilings.containsKey(relPath)) {
          seenLegacy.add(relPath);
        }
        if (lineCount > ceiling) {
          violations.add(
            '$relPath has $lineCount lines (ceiling: $ceiling)',
          );
        }
      }

      for (final legacyPath in _legacyMonolithLineCeilings.keys) {
        if (!seenLegacy.contains(legacyPath)) {
          violations.add(
            'Legacy ceiling entry "$legacyPath" no longer exists; remove it '
            'from _legacyMonolithLineCeilings',
          );
        }
      }

      expect(
        violations,
        isEmpty,
        reason: violations.join('\n'),
      );
    });

    test('release AndroidManifest.xml forbids usesCleartextTraffic="true"', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml');
      expect(manifest.existsSync(), isTrue);
      final content = manifest.readAsStringSync();
      expect(
        content.contains('usesCleartextTraffic="true"'),
        isFalse,
        reason:
            'Release AndroidManifest.xml must remain HTTPS/WSS-strict '
            '(cleartext is allowed only in android/app/src/debug/).',
      );
    });
  });
}
