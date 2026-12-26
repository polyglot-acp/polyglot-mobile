import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// ADR 0012 architectural governance ratchet for `polyglot-mobile`.
///
/// Enforces:
/// 1. `lib/state/` stays free of Flutter widget and UI-kit imports.
/// 2. `package:flutter/services.dart` in `lib/state/` is confined to explicit
///    platform-channel bridge files.
/// 3. Shrink-only line-count ceilings on `lib/**/*.dart` (`<= 1,000` LOC) and
///    `android/app/src/main/kotlin/**/*.kt` (`<= 1,000` LOC).
/// 4. Release `AndroidManifest.xml` never sets `usesCleartextTraffic="true"`.
/// 5. Chronological wave/phase archaeology test filenames matching
///    `^(wave\d|p\d_|td\d).*_test\.dart$` are forbidden under `test/`.
/// 6. Domain invariant suites and helpers under `test/domain/` forbid
///    `Future.delayed` wall-clock sleeps (deterministic synchronization only).
/// 7. `lib/state/local_session_store.dart` forbids synchronous file writes
///    (`writeAsStringSync`) to keep the UI isolate non-blocking.
const Set<String> _stateServicesAllowlist = <String>{
  'lib/state/local_acpd_service.dart',
  'lib/state/pda_attachments.dart',
  'lib/state/pda_keep_alive_coordinator.dart',
  'lib/state/pda_secret_store.dart',
  'lib/state/pda_self_updater.dart',
  'lib/state/pda_voice_audio_bridge.dart',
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
const int _kotlinFileLineCeiling = 1000;

/// Shrink-only ceilings for files currently exceeding [_defaultFileLineCeiling].
/// All legacy monoliths were decomposed below 1,000 LOC in ADR 0012 Wave 3D;
/// keep this map empty so no new monoliths can regress back into the codebase.
const Map<String, int> _legacyMonolithLineCeilings = <String, int>{};

final RegExp _importPattern = RegExp(
  r'''^\s*import\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

final RegExp _forbiddenArchaeologyTestPattern = RegExp(
  r'^(wave\d|p\d_|td\d).*_test\.dart$',
  caseSensitive: false,
);

final RegExp _futureDelayedPattern = RegExp(
  r'\bFuture(?:\s*<[^>]*>)?\s*\.\s*delayed\s*\(',
);

final RegExp _writeAsStringSyncPattern = RegExp(
  r'\bwriteAsStringSync\s*\(',
);

/// Strips Dart `//` line comments and `/* ... */` block comments (respecting
/// single/double quoted string literals) while preserving newlines so match
/// offsets map 1:1 to original 1-based line numbers.
String _stripDartComments(String source) {
  final out = StringBuffer();
  var i = 0;
  final n = source.length;
  var inSingle = false;
  var inDouble = false;
  var inLineComment = false;
  var blockDepth = 0;

  while (i < n) {
    final c = source[i];
    final next = i + 1 < n ? source[i + 1] : '';

    if (inLineComment) {
      if (c == '\n') {
        inLineComment = false;
        out.write('\n');
      } else {
        out.write(' ');
      }
      i++;
      continue;
    }

    if (blockDepth > 0) {
      if (c == '/' && next == '*') {
        blockDepth++;
        out.write('  ');
        i += 2;
      } else if (c == '*' && next == '/') {
        blockDepth--;
        out.write('  ');
        i += 2;
      } else {
        out.write(c == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }

    if (inSingle) {
      out.write(c);
      if (c == r'\' && i + 1 < n) {
        out.write(next);
        i += 2;
        continue;
      }
      if (c == "'") inSingle = false;
      i++;
      continue;
    }

    if (inDouble) {
      out.write(c);
      if (c == r'\' && i + 1 < n) {
        out.write(next);
        i += 2;
        continue;
      }
      if (c == '"') inDouble = false;
      i++;
      continue;
    }

    if (c == '/' && next == '/') {
      inLineComment = true;
      out.write('  ');
      i += 2;
      continue;
    }
    if (c == '/' && next == '*') {
      blockDepth = 1;
      out.write('  ');
      i += 2;
      continue;
    }
    if (c == "'") {
      inSingle = true;
      out.write(c);
      i++;
      continue;
    }
    if (c == '"') {
      inDouble = true;
      out.write(c);
      i++;
      continue;
    }

    out.write(c);
    i++;
  }
  return out.toString();
}

int _lineNumberAtOffset(String content, int offset) =>
    '\n'.allMatches(content.substring(0, offset)).length + 1;

String _normalizePath(String path) => path.replaceAll('\\', '/');

List<File> _sourceFilesUnder(String root, String extension) {
  final dir = Directory(root);
  if (!dir.existsSync()) {
    fail('Expected directory $root to exist');
  }
  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith(extension))
      .toList()
    ..sort((a, b) => _normalizePath(a.path).compareTo(_normalizePath(b.path)));
  return files;
}

List<File> _dartFilesUnder(String root) => _sourceFilesUnder(root, '.dart');

List<File> _kotlinFilesUnder(String root) => _sourceFilesUnder(root, '.kt');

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

    test('android/app/src/main/kotlin/**/*.kt files obey 1,000 LOC ceiling', () {
      final violations = <String>[];
      for (final file in _kotlinFilesUnder('android/app/src/main/kotlin')) {
        final relPath = _normalizePath(file.path);
        final lineCount = file.readAsLinesSync().length;
        if (lineCount > _kotlinFileLineCeiling) {
          violations.add(
            '$relPath has $lineCount lines (ceiling: $_kotlinFileLineCeiling)',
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

    test(
      'test/ forbids wave/phase archaeology filenames (^(wave\\d|p\\d_|td\\d))',
      () {
        final violations = <String>[];
        for (final file in _dartFilesUnder('test')) {
          final relPath = _normalizePath(file.path);
          final baseName = relPath.split('/').last;
          if (_forbiddenArchaeologyTestPattern.hasMatch(baseName)) {
            violations.add(
              '$relPath matches forbidden chronological test pattern '
              '^(wave\\d|p\\d_|td\\d); place invariants under test/domain/',
            );
          }
        }
        expect(
          violations,
          isEmpty,
          reason: violations.join('\n'),
        );
      },
    );

    test(
      'test/domain/**/*.dart forbids Future.delayed wall-clock sleeps',
      () {
        final domainFiles = _dartFilesUnder('test/domain');
        final domainTests = domainFiles
            .where((f) => _normalizePath(f.path).endsWith('_test.dart'))
            .toList();
        expect(
          domainTests,
          isNotEmpty,
          reason: 'Expected domain invariant test suites under test/domain/',
        );

        final violations = <String>[];
        for (final file in domainFiles) {
          final relPath = _normalizePath(file.path);
          final stripped = _stripDartComments(file.readAsStringSync());
          for (final match in _futureDelayedPattern.allMatches(stripped)) {
            final line = _lineNumberAtOffset(stripped, match.start);
            violations.add(
              '$relPath:$line uses Future.delayed; use Completer, '
              'pumpEventQueue(), or tester.pump() instead',
            );
          }
        }
        expect(
          violations,
          isEmpty,
          reason: violations.join('\n'),
        );
      },
    );

    test(
      'lib/state/local_session_store.dart forbids synchronous writeAsStringSync calls',
      () {
        final storeFile = File('lib/state/local_session_store.dart');
        expect(storeFile.existsSync(), isTrue);
        final stripped = _stripDartComments(storeFile.readAsStringSync());
        final matches = _writeAsStringSyncPattern.allMatches(stripped).toList();
        expect(
          matches,
          isEmpty,
          reason:
              'lib/state/local_session_store.dart must persist via AsyncFileWriteQueue '
              'instead of blocking the UI isolate with writeAsStringSync().',
        );
      },
    );
  });
}
