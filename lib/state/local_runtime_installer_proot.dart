part of 'local_runtime_installer.dart';

/// PRoot Ubuntu ARM64 `.tar.gz` agent installation and tar archive safety
/// inspection helpers for [LocalRuntimeInstaller].
extension LocalRuntimeInstallerProot on LocalRuntimeInstaller {
  /// Downloads a standalone Linux ARM64 `.tar.gz` archive (such as
  /// `claude-agent-acp-linux-arm64.tar.gz`), validates every tar entry against
  /// path traversal and symlink escapes, extracts into `<runtimeDir>/agents/<id>/`,
  /// generates PRoot wrapper shims in `<runtimeDir>/bin/`, and registers the
  /// provider with merged [LocalAgentCatalogItem.defaultEnv].
  Future<void> _installProotLinuxAgent(
    LocalAgentCatalogItem item, {
    String? apiKey,
  }) async {
    _ensureIdle();
    final service = _requireService();
    final rtDir = service.runtimeDir.trim();
    final supportDir = service.supportDirPath.trim().isNotEmpty
        ? service.supportDirPath.trim()
        : (rtDir.isNotEmpty ? Directory(rtDir).parent.path : '');
    if (rtDir.isEmpty || supportDir.isEmpty) {
      throw StateError('Runtime directory is not initialized.');
    }

    final allBinNames = <String>[
      item.binName,
      ...item.companionBinNames,
    ];
    for (final bin in allBinNames) {
      if (!LocalRuntimeInstaller._safeBinNamePattern.hasMatch(bin)) {
        throw ArgumentError.value(
          bin,
          'binName',
          'Unsupported binary name for PRoot wrapper shim.',
        );
      }
    }

    final container = service.linuxContainerStatus.isReady
        ? service.linuxContainerStatus
        : service.refreshLinuxContainerStatus();
    if (!container.isReady) {
      throw StateError(
        'Embedded Linux Container (Ubuntu 24.04) must be installed before '
        'installing ${item.name}. Open Linux Terminal to install it first.',
      );
    }

    final downloadUri = LocalRuntimeInstaller.validateSecureDownloadUri(
      item.archiveUrl,
      argName: 'archiveUrl',
    );

    final partPath = p.join(supportDir, '${item.id}-download.tar.gz.part');
    final stageDirPath = p.join(supportDir, '${item.id}_stage');

    _progress = LocalInstallProgress(
      active: true,
      taskLabel: 'Downloading ${item.name}',
      receivedBytes: 0,
      totalBytes: null,
      error: null,
      completed: false,
      logLines: LocalRuntimeInstaller._trimLogs(<String>[
        'Downloading $downloadUri',
      ]),
    );
    _notifyIfAlive();

    try {
      final parentDir = Directory(supportDir);
      if (!parentDir.existsSync()) {
        parentDir.createSync(recursive: true);
      }
      final existingPart = File(partPath);
      if (existingPart.existsSync()) {
        existingPart.deleteSync();
      }

      await _downloader(
        downloadUri,
        partPath,
        onProgress: (receivedBytes, totalBytes) {
          _progress = _progress.copyWith(
            receivedBytes: receivedBytes,
            totalBytes: totalBytes,
            clearTotalBytes: totalBytes == null,
          );
          _notifyIfAlive();
        },
      );

      _setTaskLabel('Validating ${item.name} archive');
      _appendLog('Inspecting tar.gz archive entries for path safety…');
      final entries = await validateTarGzArchiveSafety(partPath);
      _appendLog('Verified ${entries.length} archive entries.');

      final stageDir = Directory(stageDirPath);
      if (stageDir.existsSync()) {
        stageDir.deleteSync(recursive: true);
      }
      stageDir.createSync(recursive: true);

      final tarExe = (!kIsWeb && Platform.isAndroid) ? '/system/bin/tar' : 'tar';
      final tarArgs = <String>['-xzf', partPath, '-C', stageDirPath];
      _setTaskLabel('Extracting ${item.name}');
      _appendLog('Extracting archive into staging directory…');
      final tarExit = await _streamingProcessRunner(
        tarExe,
        tarArgs,
        workingDirectory: stageDirPath,
        onOutputLine: _appendLog,
      );
      if (tarExit != 0) {
        throw ProcessException(
          tarExe,
          tarArgs,
          'tar extraction failed with exit code $tarExit',
          tarExit,
        );
      }

      final payloadRoot = _resolveExtractedPayloadRoot(
        stageDirPath: stageDirPath,
        primaryBinName: item.binName,
      );
      if (payloadRoot == null) {
        throw FileSystemException(
          'Extracted binary "${item.binName}" not found in archive',
          stageDirPath,
        );
      }

      final locatedRelPaths = <String, String>{};
      for (final bin in allBinNames) {
        final relPath = _locateBinaryRelativePath(
          rootDir: payloadRoot,
          stageDir: stageDirPath,
          binName: bin,
        );
        if (relPath == null) {
          throw FileSystemException(
            'Extracted binary "$bin" not found in archive',
            payloadRoot,
          );
        }
        locatedRelPaths[bin] = relPath;
      }

      final agentsParent = Directory(p.join(rtDir, 'agents'));
      if (!agentsParent.existsSync()) {
        agentsParent.createSync(recursive: true);
      }
      final agentDirPath = p.join(agentsParent.path, item.id);
      _replaceDirectoryAtomically(
        sourceDirPath: payloadRoot,
        targetDirPath: agentDirPath,
      );

      for (final relPath in locatedRelPaths.values) {
        final absBin = p.joinAll(<String>[agentDirPath, ...relPath.split('/')]);
        await _makeExecutable(absBin);
      }

      final binDir = Directory(p.join(rtDir, 'bin'));
      if (!binDir.existsSync()) {
        binDir.createSync(recursive: true);
      }
      Directory(p.join(rtDir, 'home')).createSync(recursive: true);
      Directory(p.join(rtDir, 'tmp')).createSync(recursive: true);
      Directory(p.join(rtDir, '.ipc')).createSync(recursive: true);
      LocalLinuxContainer.ensureRootfsSystemShLink(container.rootfsDir);

      final claudeCompanionRel = locatedRelPaths['claude'];
      final wsDir = service.workspacesDir.trim();
      _setTaskLabel('Creating ${item.name} PRoot shims');
      for (final bin in allBinNames) {
        final targetRel = locatedRelPaths[bin]!;
        final shimScript = LocalLinuxContainer.buildAgentProotShim(
          status: container,
          runtimeDir: rtDir,
          workspacesDir: wsDir,
          agentId: item.id,
          targetRelativePath: targetRel,
          claudeCodeExecutableRelPath: claudeCompanionRel,
        );
        final shimPath = p.join(binDir.path, bin);
        File(shimPath).writeAsStringSync(shimScript, flush: true);
        await _makeExecutable(shimPath);
        _appendLog('Created PRoot wrapper shim: bin/$bin');
      }

      final existing = service.savedProviders
          .where((cfg) => cfg.id == item.id)
          .firstOrNull;
      final mergedEnv = mergeCatalogProviderEnv(
        item: item,
        existingEnv: existing?.env,
        apiKey: apiKey,
      );

      _setTaskLabel('Registering ${item.name} provider');
      await service.upsertProvider(
        id: item.id,
        name: item.name,
        providerKind: item.providerKind,
        command: item.binName,
        args: item.args,
        env: mergedEnv,
        persist: true,
      );
      service.refreshRuntimeStatus();
      _appendLog('${item.name} installed and registered (PRoot Ubuntu ARM64).');
      _progress = _progress.copyWith(
        active: false,
        completed: true,
        clearError: true,
      );
      _notifyIfAlive();
    } catch (err) {
      _appendLog('Error: $err');
      _progress = _progress.copyWith(
        active: false,
        completed: false,
        error: err.toString(),
      );
      _notifyIfAlive();
      rethrow;
    } finally {
      try {
        final partFile = File(partPath);
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
      } catch (_) {}
      try {
        final stageDir = Directory(stageDirPath);
        if (stageDir.existsSync()) {
          stageDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }
}

/// Merges [item.defaultEnv] with [existingEnv] without overwriting user-set
/// keys, and never injects an empty [LocalAgentCatalogItem.apiKeyEnv] value.
@visibleForTesting
Map<String, String> mergeCatalogProviderEnv({
  required LocalAgentCatalogItem item,
  Map<String, String>? existingEnv,
  String? apiKey,
}) {
  final merged = <String, String>{...item.defaultEnv};
  if (existingEnv != null) {
    for (final entry in existingEnv.entries) {
      final k = entry.key.trim();
      if (k.isEmpty) continue;
      if (k == item.apiKeyEnv && entry.value.trim().isEmpty) continue;
      merged[k] = entry.value;
    }
  }
  final trimmedKey = apiKey?.trim() ?? '';
  if (trimmedKey.isNotEmpty) {
    merged[item.apiKeyEnv] = trimmedKey;
  }
  return merged;
}

final RegExp _windowsDrivePrefixPattern = RegExp(r'^[A-Za-z]:');

/// Streams a `.tar.gz` archive through `gzip.decoder` and validates every POSIX
/// USTAR / GNU / PAX tar header against path traversal (`..`), absolute paths,
/// special device/FIFO entries, and symlinks or hardlinks escaping the target
/// extraction directory.
///
/// Returns the list of validated relative entry paths. Throws [FormatException]
/// on any unsafe or corrupt entry before extraction runs.
@visibleForTesting
Future<List<String>> validateTarGzArchiveSafety(String archivePath) async {
  final reader = _StreamingTarReader(
    File(archivePath).openRead().transform(gzip.decoder),
  );
  final validatedPaths = <String>[];
  String? nextLongName;
  String? nextLongLink;
  Map<String, String>? nextPax;

  try {
    while (true) {
      final header = await reader.readExact(512);
      if (header == null) break;
      if (_isAllZeroBlock(header)) {
        // Consume optional trailing zero block and finish.
        break;
      }

      if (!_verifyTarHeaderChecksum(header)) {
        throw const FormatException(
          'Corrupt or unsupported tar header checksum.',
        );
      }

      final rawName = _readNullTerminatedString(header, 0, 100);
      final rawLinkName = _readNullTerminatedString(header, 157, 100);
      final magic = _readNullTerminatedString(header, 257, 6);
      final prefix = magic.startsWith('ustar')
          ? _readNullTerminatedString(header, 345, 155)
          : '';
      final typeFlag = header[156];
      var size = _parseTarSize(header, 124, 12);
      if (nextPax != null && nextPax.containsKey('size')) {
        final paxSize = int.tryParse(nextPax['size']!);
        if (paxSize != null && paxSize >= 0) {
          size = paxSize;
        }
      }
      final paddedSize = ((size + 511) ~/ 512) * 512;

      if (typeFlag == 0x4C || typeFlag == 0x4B || typeFlag == 0x78) {
        // 'L' (GNU LongName), 'K' (GNU LongLink), 'x' (PAX extended header)
        if (size > 1024 * 1024) {
          throw const FormatException('Oversized tar metadata header.');
        }
        final data = size > 0
            ? (await reader.readExact(size) ??
                  (throw const FormatException('Truncated tar metadata.')))
            : const <int>[];
        final pad = paddedSize - size;
        if (pad > 0) {
          await reader.skipExact(pad);
        }
        if (typeFlag == 0x4C) {
          nextLongName = _trimTrailingNulls(utf8.decode(data, allowMalformed: true));
        } else if (typeFlag == 0x4B) {
          nextLongLink = _trimTrailingNulls(utf8.decode(data, allowMalformed: true));
        } else {
          nextPax = parsePaxRecords(data);
        }
        continue;
      }

      if (typeFlag == 0x67) {
        // 'g' (PAX global extended header)
        if (paddedSize > 0) {
          await reader.skipExact(paddedSize);
        }
        continue;
      }

      final defaultPath = prefix.isNotEmpty ? '$prefix/$rawName' : rawName;
      final entryPath = nextPax?['path'] ?? nextLongName ?? defaultPath;
      final linkTarget = nextPax?['linkpath'] ?? nextLongLink ?? rawLinkName;
      nextLongName = null;
      nextLongLink = null;
      nextPax = null;

      final normalizedSegments = _validateTarEntryPath(entryPath);

      // Reject char device ('3'), block device ('4'), FIFO ('6').
      if (typeFlag == 0x33 || typeFlag == 0x34 || typeFlag == 0x36) {
        throw FormatException(
          'Unsafe tar special device/FIFO entry: "$entryPath"',
        );
      }

      // Hardlink ('1')
      if (typeFlag == 0x31) {
        _validateTarLinkTarget(
          entryPath: entryPath,
          entrySegments: normalizedSegments,
          linkTarget: linkTarget,
          isSymlink: false,
        );
      }

      // Symlink ('2')
      if (typeFlag == 0x32) {
        _validateTarLinkTarget(
          entryPath: entryPath,
          entrySegments: normalizedSegments,
          linkTarget: linkTarget,
          isSymlink: true,
        );
      }

      if (paddedSize > 0) {
        await reader.skipExact(paddedSize);
      }
      if (normalizedSegments.isNotEmpty) {
        validatedPaths.add(normalizedSegments.join('/'));
      }
    }
  } finally {
    await reader.cancel();
  }

  return validatedPaths;
}

List<String> _validateTarEntryPath(String rawPath) {
  if (rawPath.isEmpty ||
      rawPath.contains('\x00') ||
      rawPath.contains(r'\')) {
    throw FormatException('Unsafe tar entry path: "$rawPath"');
  }
  if (rawPath.startsWith('/') || _windowsDrivePrefixPattern.hasMatch(rawPath)) {
    throw FormatException('Unsafe absolute tar entry path: "$rawPath"');
  }
  final normalized = <String>[];
  for (final seg in rawPath.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      throw FormatException(
        'Unsafe tar entry path (path traversal): "$rawPath"',
      );
    }
    normalized.add(seg);
  }
  return normalized;
}

void _validateTarLinkTarget({
  required String entryPath,
  required List<String> entrySegments,
  required String linkTarget,
  required bool isSymlink,
}) {
  if (linkTarget.isEmpty ||
      linkTarget.contains('\x00') ||
      linkTarget.contains(r'\')) {
    throw FormatException(
      'Unsafe tar link target for "$entryPath": "$linkTarget"',
    );
  }
  if (linkTarget.startsWith('/') ||
      _windowsDrivePrefixPattern.hasMatch(linkTarget)) {
    throw FormatException(
      'Unsafe absolute tar link target for "$entryPath": "$linkTarget"',
    );
  }

  if (!isSymlink) {
    for (final seg in linkTarget.split('/')) {
      if (seg == '..') {
        throw FormatException(
          'Unsafe tar hardlink escaping target directory: "$entryPath" -> "$linkTarget"',
        );
      }
    }
    return;
  }

  final stack = entrySegments.length > 1
      ? List<String>.of(entrySegments.sublist(0, entrySegments.length - 1))
      : <String>[];
  for (final seg in linkTarget.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (stack.isEmpty) {
        throw FormatException(
          'Unsafe tar symlink escaping target directory: "$entryPath" -> "$linkTarget"',
        );
      }
      stack.removeLast();
    } else {
      stack.add(seg);
    }
  }
}

bool _isAllZeroBlock(List<int> block) {
  for (final b in block) {
    if (b != 0) return false;
  }
  return true;
}

bool _verifyTarHeaderChecksum(List<int> header) {
  final rawField = _readNullTerminatedString(header, 148, 8).trim();
  if (rawField.isEmpty) return false;
  final expected = int.tryParse(rawField, radix: 8);
  if (expected == null) return false;
  var unsignedSum = 0;
  var signedSum = 0;
  for (var i = 0; i < 512; i++) {
    final byte = (i >= 148 && i < 156) ? 0x20 : header[i];
    unsignedSum += byte;
    signedSum += byte < 128 ? byte : byte - 256;
  }
  return unsignedSum == expected || signedSum == expected;
}

int _parseTarSize(List<int> header, int offset, int length) {
  if ((header[offset] & 0x80) != 0) {
    var value = header[offset] & 0x7F;
    for (var i = 1; i < length; i++) {
      value = (value << 8) | header[offset + i];
    }
    return value;
  }
  final raw = _readNullTerminatedString(header, offset, length).trim();
  if (raw.isEmpty) return 0;
  final parsed = int.tryParse(raw, radix: 8);
  if (parsed == null || parsed < 0) {
    throw FormatException('Invalid tar entry size "$raw".');
  }
  return parsed;
}

String _readNullTerminatedString(List<int> bytes, int offset, int length) {
  var end = offset;
  final limit = offset + length;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(bytes.sublist(offset, end), allowMalformed: true);
}

String _trimTrailingNulls(String value) {
  var end = value.length;
  while (end > 0 && value.codeUnitAt(end - 1) == 0) {
    end--;
  }
  return value.substring(0, end);
}

/// Parses POSIX PAX extended header records by UTF-8 byte length so multi-byte
/// non-ASCII filenames never misalign subsequent record offsets.
@visibleForTesting
Map<String, String> parsePaxRecords(List<int> data) {
  final bytes = data is Uint8List ? data : Uint8List.fromList(data);
  final out = <String, String>{};
  var idx = 0;
  while (idx < bytes.length) {
    var space = idx;
    while (space < bytes.length && bytes[space] != 0x20) {
      space++;
    }
    if (space >= bytes.length) break;
    final lenStr = ascii.decode(
      bytes.sublist(idx, space),
      allowInvalid: true,
    );
    final len = int.tryParse(lenStr);
    if (len == null || len <= (space - idx + 1) || idx + len > bytes.length) {
      break;
    }
    var end = idx + len;
    if (end > space + 1 && bytes[end - 1] == 0x0A) {
      end--;
    }
    var eq = space + 1;
    while (eq < end && bytes[eq] != 0x3D) {
      eq++;
    }
    if (eq > space + 1 && eq < end) {
      final key = utf8.decode(
        bytes.sublist(space + 1, eq),
        allowMalformed: true,
      );
      final value = utf8.decode(
        bytes.sublist(eq + 1, end),
        allowMalformed: true,
      );
      out[key] = value;
    }
    idx += len;
  }
  return out;
}

final class _StreamingTarReader {
  _StreamingTarReader(Stream<List<int>> stream)
    : _iterator = StreamIterator<List<int>>(stream);

  final StreamIterator<List<int>> _iterator;
  List<int> _current = const <int>[];
  int _offset = 0;

  Future<List<int>?> readExact(int count) async {
    final out = Uint8List(count);
    var written = 0;
    while (written < count) {
      if (_offset >= _current.length) {
        if (!await _iterator.moveNext()) {
          if (written == 0) return null;
          throw const FormatException('Unexpected EOF in tar archive.');
        }
        _current = _iterator.current;
        _offset = 0;
        continue;
      }
      final available = _current.length - _offset;
      final toCopy = (count - written) < available
          ? (count - written)
          : available;
      out.setRange(written, written + toCopy, _current, _offset);
      written += toCopy;
      _offset += toCopy;
    }
    return out;
  }

  Future<void> skipExact(int count) async {
    var remaining = count;
    while (remaining > 0) {
      if (_offset >= _current.length) {
        if (!await _iterator.moveNext()) {
          throw const FormatException('Unexpected EOF while skipping tar data.');
        }
        _current = _iterator.current;
        _offset = 0;
        continue;
      }
      final available = _current.length - _offset;
      final toSkip = remaining < available ? remaining : available;
      _offset += toSkip;
      remaining -= toSkip;
    }
  }

  Future<void> cancel() => _iterator.cancel();
}

String? _resolveExtractedPayloadRoot({
  required String stageDirPath,
  required String primaryBinName,
}) {
  if (File(p.join(stageDirPath, primaryBinName)).existsSync()) {
    return stageDirPath;
  }
  final topLevel = Directory(stageDirPath)
      .listSync(followLinks: false)
      .where((e) {
        final name = p.basename(e.path);
        return name != '.DS_Store' && name != '__MACOSX';
      })
      .toList(growable: false);
  if (topLevel.length == 1 && topLevel.single is Directory) {
    final nestedDir = topLevel.single.path;
    if (File(p.join(nestedDir, primaryBinName)).existsSync()) {
      return nestedDir;
    }
  }
  for (final entity in Directory(stageDirPath).listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is File && p.basename(entity.path) == primaryBinName) {
      return entity.parent.path;
    }
  }
  return null;
}

String? _locateBinaryRelativePath({
  required String rootDir,
  required String stageDir,
  required String binName,
}) {
  final canonicalStage = Directory(stageDir).resolveSymbolicLinksSync();
  final direct = File(p.join(rootDir, binName));
  if (direct.existsSync()) {
    final resolved = direct.resolveSymbolicLinksSync();
    if (p.isWithin(canonicalStage, resolved)) {
      return binName;
    }
    throw FileSystemException(
      'Extracted binary "$binName" resolves outside staging directory',
      direct.path,
    );
  }
  for (final entity in Directory(rootDir).listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is File && p.basename(entity.path) == binName) {
      final resolved = entity.resolveSymbolicLinksSync();
      if (!p.isWithin(canonicalStage, resolved)) {
        throw FileSystemException(
          'Extracted binary "$binName" resolves outside staging directory',
          entity.path,
        );
      }
      return p.relative(entity.path, from: rootDir).replaceAll(r'\', '/');
    }
  }
  return null;
}

void _replaceDirectoryAtomically({
  required String sourceDirPath,
  required String targetDirPath,
}) {
  final targetDir = Directory(targetDirPath);
  final backupPath = '$targetDirPath.bak';
  final backupDir = Directory(backupPath);
  if (backupDir.existsSync()) {
    backupDir.deleteSync(recursive: true);
  }
  var movedBackup = false;
  if (targetDir.existsSync()) {
    targetDir.renameSync(backupPath);
    movedBackup = true;
  }
  try {
    try {
      Directory(sourceDirPath).renameSync(targetDirPath);
    } on FileSystemException {
      _copyDirectoryRecursive(
        Directory(sourceDirPath),
        Directory(targetDirPath),
      );
    }
    if (movedBackup && backupDir.existsSync()) {
      backupDir.deleteSync(recursive: true);
    }
  } catch (_) {
    if (targetDir.existsSync()) {
      try {
        targetDir.deleteSync(recursive: true);
      } catch (_) {}
    }
    if (movedBackup && backupDir.existsSync()) {
      try {
        backupDir.renameSync(targetDirPath);
      } catch (_) {}
    }
    rethrow;
  }
}

void _copyDirectoryRecursive(Directory source, Directory dest) {
  dest.createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final targetPath = p.join(dest.path, p.basename(entity.path));
    if (entity is Link) {
      Link(targetPath).createSync(entity.targetSync());
    } else if (entity is Directory) {
      _copyDirectoryRecursive(entity, Directory(targetPath));
    } else if (entity is File) {
      entity.copySync(targetPath);
    }
  }
}
