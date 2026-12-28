import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'room_style.dart';

final RegExp _windowsDrivePathRe = RegExp(r'^[a-zA-Z]:[\\/]');
final RegExp _windowsFileUriDriveRe = RegExp(r'^/[a-zA-Z]:/');
final RegExp _uriSchemePrefixRe = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');
final RegExp _trailingTitleRe = RegExp(r'''\s+(?:"[^"]*"|'[^']*')\s*$''');
final RegExp _encodedNulRe = RegExp(r'%00', caseSensitive: false);

bool _isUncOrDevicePrefix(String value) {
  if (value.contains('\u0000') || _encodedNulRe.hasMatch(value)) return true;
  return value.startsWith('//') ||
      value.startsWith(r'\\') ||
      value.startsWith(r'\/') ||
      value.startsWith(r'/\') ||
      value.startsWith(r'\??\');
}

/// Resolves a Markdown image source into a local filesystem path when it
/// targets an absolute POSIX path, an absolute Windows path, or a `file://`
/// URI.
///
/// Returns `null` for `http://`, `https://`, `data:`, UNC/device paths,
/// relative paths, or malformed URIs. Never throws.
String? resolveLocalMarkdownImagePath(String rawSource) =>
    resolveMarkdownImagePath(rawSource, allowRelative: false);

/// Resolves a Markdown image source into a filesystem path for either local
/// absolute paths or (when [allowRelative] is true) workspace-relative paths.
///
/// Rejects network, UNC/protocol-relative (`//`, `\\`), Win32 device, and
/// non-file URI schemes (`http:`, `https:`, `data:`, `mailto:`, etc.)
/// structurally while preserving Windows drive paths and local `file://` URIs.
/// Never throws.
String? resolveMarkdownImagePath(
  String rawSource, {
  bool allowRelative = false,
}) {
  var source = rawSource.trim();
  if (source.isEmpty) return null;

  // Strip optional trailing Markdown title if passed directly (e.g.
  // `/tmp/photo.png "Caption"`).
  source = source.replaceFirst(_trailingTitleRe, '').trim();

  // Strip optional surrounding angle brackets (`![alt](</path/with spaces.png>)`).
  if (source.startsWith('<') && source.endsWith('>') && source.length > 2) {
    source = source.substring(1, source.length - 1).trim();
  }
  if (source.isEmpty || _isUncOrDevicePrefix(source)) return null;

  final lower = source.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('data:')) {
    return null;
  }

  if (lower.startsWith('file://')) {
    final rawRemainder = source.substring('file://'.length);
    if (_isUncOrDevicePrefix(rawRemainder) ||
        rawRemainder.startsWith(r'/\\') ||
        rawRemainder.startsWith('/?') ||
        rawRemainder.startsWith('/.')) {
      return null;
    }
    try {
      final uri = Uri.parse(source);
      if (uri.scheme.toLowerCase() != 'file') return null;
      final hostLower = uri.host.toLowerCase();
      if (hostLower.isNotEmpty && hostLower != 'localhost') {
        return null;
      }
      final cleanUri = Uri(
        scheme: 'file',
        host: '',
        pathSegments: uri.pathSegments,
      );
      final isWinUri = _windowsFileUriDriveRe.hasMatch(cleanUri.path);
      final decoded = cleanUri.toFilePath(windows: isWinUri);
      final trimmed = decoded.trim();
      if (trimmed.isEmpty || _isUncOrDevicePrefix(trimmed)) return null;
      final normalized = isWinUri ? trimmed.replaceAll('\\', '/') : trimmed;
      return _isUncOrDevicePrefix(normalized) ? null : normalized;
    } catch (_) {
      // Fallback for unencoded spaces or malformed escapes inside file:// paths.
      var remainder = rawRemainder;
      final qIdx = remainder.indexOf('?');
      final hIdx = remainder.indexOf('#');
      var cut = remainder.length;
      if (qIdx >= 0 && qIdx < cut) cut = qIdx;
      if (hIdx >= 0 && hIdx < cut) cut = hIdx;
      remainder = remainder.substring(0, cut);
      if (remainder.toLowerCase().startsWith('localhost/')) {
        remainder = remainder.substring('localhost'.length);
      }
      if (!remainder.startsWith('/') || _isUncOrDevicePrefix(remainder)) {
        return null;
      }
      try {
        remainder = Uri.decodeFull(remainder);
      } catch (_) {
        // Keep raw remainder if percent sequence is malformed.
      }
      if (_isUncOrDevicePrefix(remainder)) return null;
      if (_windowsFileUriDriveRe.hasMatch(remainder)) {
        final winPath = remainder.substring(1);
        return _isUncOrDevicePrefix(winPath) ? null : winPath;
      }
      if (remainder.startsWith('/')) {
        return remainder;
      }
      return null;
    }
  }

  if (source.startsWith('/') || _windowsDrivePathRe.hasMatch(source)) {
    return source;
  }

  if (!allowRelative) {
    return null;
  }

  // Reject fragment-only references, single-leading-backslash root-relative
  // Windows/NT paths, and any other URI scheme (mailto:, tel:, custom
  // protocols) while permitting workspace-relative file paths.
  if (source.startsWith('#') ||
      source.startsWith(r'\') ||
      _uriSchemePrefixRe.hasMatch(source)) {
    return null;
  }

  var rel = source;
  final qIdx = rel.indexOf('?');
  final hIdx = rel.indexOf('#');
  var cut = rel.length;
  if (qIdx >= 0 && qIdx < cut) cut = qIdx;
  if (hIdx >= 0 && hIdx < cut) cut = hIdx;
  rel = rel.substring(0, cut).trim();
  if (rel.isEmpty) return null;
  if (rel.contains('%')) {
    try {
      rel = Uri.decodeFull(rel);
    } catch (_) {
      // Keep raw path when percent sequence is malformed.
    }
  }
  rel = rel.trim();
  if (rel.isEmpty ||
      _isUncOrDevicePrefix(rel) ||
      rel.startsWith('/') ||
      rel.startsWith(r'\') ||
      rel.startsWith('#') ||
      _windowsDrivePathRe.hasMatch(rel) ||
      _uriSchemePrefixRe.hasMatch(rel)) {
    return null;
  }
  return rel;
}

/// Renders an inline local Markdown image (`![alt](/abs/path.jpg)` or
/// `![alt](file:///abs/path.jpg)`) with aspect-safe rounded framing, graceful
/// missing-file fallback, and tap-to-open full-screen lightbox.
final class InlineLocalImageCard extends StatefulWidget {
  const InlineLocalImageCard({
    super.key,
    required this.localPath,
    this.alt = '',
    this.roomStyle,
    this.isRoomMode = false,
  });

  final String localPath;
  final String alt;
  final RoomStyle? roomStyle;
  final bool isRoomMode;

  @override
  State<InlineLocalImageCard> createState() => _InlineLocalImageCardState();
}

final class _InlineLocalImageCardState extends State<InlineLocalImageCard> {
  File? _file;
  bool _exists = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _syncFileCache();
  }

  @override
  void didUpdateWidget(covariant InlineLocalImageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localPath != widget.localPath) {
      _syncFileCache();
    }
  }

  void _syncFileCache() {
    _loadFailed = false;
    if (kIsWeb) {
      _file = null;
      _exists = false;
      return;
    }
    final nextFile = File(widget.localPath);
    var exists = false;
    try {
      exists = nextFile.existsSync() && nextFile.lengthSync() > 0;
    } catch (_) {
      exists = false;
    }
    _file = nextFile;
    _exists = exists;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final cardBg = widget.isRoomMode ? style.cardBg : colors.bgSubtle;
    final borderColor = widget.isRoomMode
        ? style.hairlineColor
        : colors.borderSubtle;
    final mutedColor = widget.isRoomMode ? style.inkMuted : colors.textMuted;
    final radius = widget.isRoomMode ? style.cardRadius : 12.0;

    final file = _file;
    final trimmedAlt = widget.alt.trim();
    final fallbackLabel = trimmedAlt.isNotEmpty
        ? trimmedAlt
        : p.basename(widget.localPath);

    if (file == null || !_exists) {
      return _buildFallbackCard(
        cardBg: cardBg,
        borderColor: borderColor,
        mutedColor: mutedColor,
        radius: radius,
        label: fallbackLabel,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            image: true,
            button: true,
            label: trimmedAlt.isNotEmpty
                ? '$trimmedAlt, tap to view full screen'
                : 'Inline image, tap to view full screen',
            child: GestureDetector(
              key: ValueKey<String>('inline-local-image-${widget.localPath}'),
              onTap: () {
                if (_loadFailed) return;
                showInlineImageLightbox(
                  context,
                  file: file,
                  alt: trimmedAlt,
                );
              },
              child: Container(
                constraints: const BoxConstraints(
                  maxHeight: 280,
                  maxWidth: 520,
                ),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: borderColor),
                ),
                clipBehavior: Clip.antiAlias,
                child: Image.file(
                  file,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) {
                    _loadFailed = true;
                    return _buildFallbackInner(
                      mutedColor: mutedColor,
                      label: fallbackLabel,
                    );
                  },
                ),
              ),
            ),
          ),
          if (trimmedAlt.isNotEmpty && trimmedAlt != widget.localPath)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 2),
              child: Text(
                trimmedAlt,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  mutedColor,
                  size: 11.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFallbackCard({
    required Color cardBg,
    required Color borderColor,
    required Color mutedColor,
    required double radius,
    required String label,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        key: ValueKey<String>('inline-local-image-missing-${widget.localPath}'),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: borderColor),
        ),
        child: _buildFallbackInner(mutedColor: mutedColor, label: label),
      ),
    );
  }

  Widget _buildFallbackInner({
    required Color mutedColor,
    required String label,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            size: 17,
            color: mutedColor,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label.isNotEmpty ? label : 'Image unavailable',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(mutedColor, size: 12),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens a smooth full-screen dark [InteractiveViewer] lightbox for [file].
///
/// When [fullResLoader] is supplied (for remote thumbnails), displays [file]
/// immediately and upgrades smoothly to the full-resolution file once ready.
Future<void> showInlineImageLightbox(
  BuildContext context, {
  required File file,
  String alt = '',
  Future<File> Function()? fullResLoader,
}) {
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: const Color(0xEE0A0908),
      transitionDuration: const Duration(milliseconds: 260),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, _, _) => InlineImageLightbox(
        file: file,
        alt: alt,
        fullResLoader: fullResLoader,
      ),
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutQuart,
        );
        return FadeTransition(opacity: curved, child: child);
      },
    ),
  );
}

/// Full-screen dark pinch-to-zoom lightbox for inspecting inline images.
final class InlineImageLightbox extends StatefulWidget {
  const InlineImageLightbox({
    super.key,
    required this.file,
    this.alt = '',
    this.fullResLoader,
  });

  /// Initial image file displayed immediately when opening the lightbox.
  final File file;

  /// Optional caption displayed along the bottom edge of the lightbox.
  final String alt;

  /// Optional asynchronous loader that fetches full-resolution remote bytes.
  final Future<File> Function()? fullResLoader;

  @override
  State<InlineImageLightbox> createState() => _InlineImageLightboxState();
}

final class _InlineImageLightboxState extends State<InlineImageLightbox> {
  late File _activeFile;
  int _imageRevision = 0;
  bool _loadingFullRes = false;

  @override
  void initState() {
    super.initState();
    _activeFile = widget.file;
    if (widget.fullResLoader != null) {
      unawaited(_upgradeToFullRes());
    }
  }

  Future<void> _upgradeToFullRes() async {
    final loader = widget.fullResLoader;
    if (loader == null) return;
    setState(() => _loadingFullRes = true);
    try {
      final fullFile = await loader();
      if (!mounted) return;
      setState(() {
        _activeFile = fullFile;
        _imageRevision++;
        _loadingFullRes = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingFullRes = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final trimmedAlt = widget.alt.trim();
    return Scaffold(
      key: const ValueKey<String>('inline-image-lightbox'),
      backgroundColor: const Color(0xF50A0908),
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => Navigator.of(context).maybePop(),
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.5,
                  child: Center(
                    child: Image.file(
                      _activeFile,
                      key: ValueKey<String>(
                        'lightbox-image-${_activeFile.path}-$_imageRevision',
                      ),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        size: 40,
                        color: Color(0xFF9E988F),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_loadingFullRes)
              Positioned(
                top: 16,
                left: 16,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey<String>(
                      'inline-image-lightbox-fullres-loading',
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xAA151412),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Color(0xFFE4DFD7),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Full resolution…',
                          style: PolyglotTypography.uiLabel(
                            const Color(0xFFE4DFD7),
                            size: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 8,
              right: 8,
              child: Semantics(
                button: true,
                label: 'Close image preview',
                child: IconButton(
                  key: const ValueKey<String>('inline-image-lightbox-close'),
                  tooltip: 'Close',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0x88151412),
                    foregroundColor: const Color(0xFFE4DFD7),
                  ),
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close_rounded, size: 22),
                ),
              ),
            ),
            if (trimmedAlt.isNotEmpty)
              Positioned(
                left: 20,
                right: 20,
                bottom: 18,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xAA151412),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        trimmedAlt,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: PolyglotTypography.uiLabel(
                          const Color(0xFFE4DFD7),
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
