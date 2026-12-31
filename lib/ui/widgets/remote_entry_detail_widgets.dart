import 'dart:async';
import 'dart:io' show File;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_remote_catalog_state.dart';
import 'remote_media_image.dart';

/// Formats a byte count into a compact human-readable pill (`"420 B"`,
/// `"18.4 KiB"`, `"1.2 MiB"`).
String formatCatalogByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
}

/// Compact collapsed-row catalog metadata pills (`+add/-del` and detail byte
/// size) rendered strictly from catalog metadata with **0** detail fetches.
final class RemoteCatalogCompactBadges extends StatelessWidget {
  const RemoteCatalogCompactBadges({
    super.key,
    required this.meta,
    this.showDiffCounts = true,
    this.showByteSize = false,
  });

  final PdaRemoteCatalogEntryMeta meta;
  final bool showDiffCounts;
  final bool showByteSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final added = meta.totalAddedLines;
    final removed = meta.totalRemovedLines;
    final hasDiffDelta = showDiffCounts && (added > 0 || removed > 0);
    final totalBytes = meta.totalDetailBytes;
    final showSize = showByteSize && totalBytes > 0;
    if (!hasDiffDelta && !showSize) return const SizedBox.shrink();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasDiffDelta) ...[
          if (added > 0)
            Text(
              '+$added',
              style: PolyglotTypography.monoBadge(colors.statusOk, size: 10),
            ),
          if (added > 0 && removed > 0) const SizedBox(width: 3),
          if (removed > 0)
            Text(
              '-$removed',
              style: PolyglotTypography.monoBadge(
                colors.statusDanger,
                size: 10,
              ),
            ),
        ],
        if (showSize) ...[
          if (hasDiffDelta) const SizedBox(width: 6),
          KbdBadge(label: formatCatalogByteSize(totalBytes)),
        ],
      ],
    );
  }
}

/// Non-destructive status strip rendered inside an expanded remote card
/// (`thought`, `tool_call`, `local_shell`).
///
/// Always sits above any retained rendered body so snapshot resyncs,
/// disconnects, timeouts, or mid-pagination drift **never** silently blank
/// content that was already on screen (`ADR 0007 §2.4`).
final class RemoteEntryDetailStatusBanner extends StatelessWidget {
  const RemoteEntryDetailStatusBanner({
    super.key,
    required this.entryId,
    required this.meta,
    required this.hasRenderedBody,
    this.onRetry,
  });

  final String entryId;
  final PdaRemoteCatalogEntryMeta meta;
  final bool hasRenderedBody;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final errorText = meta.detailError?.trim();
    final hasError = errorText != null && errorText.isNotEmpty;

    if (meta.isDetailLoading) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          key: ValueKey<String>('remote-detail-loading-$entryId'),
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: colors.accentPrimary,
              ),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                hasRenderedBody ? 'Refreshing details…' : 'Loading details…',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ),
          ],
        ),
      );
    }

    if (hasError) {
      final label = meta.detailTimedOut
          ? 'Timed out loading details'
          : errorText;
      return _buildNoticeStrip(
        context,
        key: ValueKey<String>('remote-detail-error-$entryId'),
        tint: colors.statusDanger,
        icon: Icons.error_outline_rounded,
        label: label,
        actionLabel: 'Retry',
      );
    }

    if (meta.isDetailStale) {
      return _buildNoticeStrip(
        context,
        key: ValueKey<String>('remote-detail-stale-$entryId'),
        tint: colors.accentSecondary,
        icon: Icons.sync_problem_rounded,
        label: hasRenderedBody
            ? 'Cached content may be outdated'
            : 'Details need refresh',
        actionLabel: 'Retry',
      );
    }

    if (meta.isDetailIncomplete) {
      return _buildNoticeStrip(
        context,
        key: ValueKey<String>('remote-detail-incomplete-$entryId'),
        tint: colors.accentSecondary,
        icon: Icons.info_outline_rounded,
        label: 'Content partially shown',
        actionLabel: 'Retry',
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildNoticeStrip(
    BuildContext context, {
    required Key key,
    required Color tint,
    required IconData icon,
    required String label,
    required String actionLabel,
  }) {
    final colors = context.colors;
    return Container(
      key: key,
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: tint.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: tint),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textSecondary, size: 11),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: 6),
            InkWell(
              key: ValueKey<String>('remote-detail-retry-$entryId'),
              borderRadius: BorderRadius.circular(5),
              onTap: onRetry,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                child: Text(
                  actionLabel,
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Compact indicator surfaced below a prose entry when multi-page UTF-8 slice
/// reassembly detected missing pages or an integrity gap (`ADR 0007 §4.2`).
final class RemoteProseIncompleteBanner extends StatelessWidget {
  const RemoteProseIncompleteBanner({super.key, required this.entryId});

  final String entryId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        key: ValueKey<String>('remote-prose-incomplete-$entryId'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 13,
            color: colors.accentSecondary,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              'Content partially shown',
              style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
            ),
          ),
        ],
      ),
    );
  }
}

/// Renders expanded tool-call image assets (`DetailKind.image`) fetched lazily
/// over HTTP (`sourceKind=entry_asset`) via `PdaRemoteMediaCache` (`ADR 0007 §4.6`).
final class RemoteEntryImageAssetsStrip extends StatelessWidget {
  const RemoteEntryImageAssetsStrip({
    super.key,
    required this.entryId,
    required this.assets,
    required this.remoteMediaContext,
  });

  final String entryId;
  final List<PdaRemoteImageAssetRef> assets;
  final PdaRemoteMediaContext? remoteMediaContext;

  @override
  Widget build(BuildContext context) {
    if (assets.isEmpty || remoteMediaContext == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final asset in assets)
            _RemoteEntryAssetImageTile(
              key: ValueKey<String>(
                'remote-entry-asset-$entryId-${asset.assetId}',
              ),
              asset: asset,
              remoteMediaContext: remoteMediaContext!,
            ),
        ],
      ),
    );
  }
}

final class _RemoteEntryAssetImageTile extends StatefulWidget {
  const _RemoteEntryAssetImageTile({
    super.key,
    required this.asset,
    required this.remoteMediaContext,
  });

  final PdaRemoteImageAssetRef asset;
  final PdaRemoteMediaContext remoteMediaContext;

  @override
  State<_RemoteEntryAssetImageTile> createState() =>
      _RemoteEntryAssetImageTileState();
}

final class _RemoteEntryAssetImageTileState
    extends State<_RemoteEntryAssetImageTile> {
  File? _file;
  bool _loading = true;
  String? _error;
  int _loadEpoch = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _RemoteEntryAssetImageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset != widget.asset ||
        oldWidget.remoteMediaContext.nodeId !=
            widget.remoteMediaContext.nodeId) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    final src = widget.asset.source;
    try {
      final loaded = await widget.remoteMediaContext.cache.fetchEntryAsset(
        nodeId: widget.remoteMediaContext.nodeId,
        sessionId: src.sessionId,
        entryId: src.entryId,
        assetId: src.assetId,
        traceEntryId: src.traceEntryId,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _file = loaded.file;
        _loading = false;
      });
    } catch (err) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loading = false;
        _error = err.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (_file != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260, maxHeight: 200),
          child: Image.file(
            _file!,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) =>
                _buildFallbackBox(colors, 'Invalid image'),
          ),
        ),
      );
    }
    if (_loading) {
      return Container(
        width: 120,
        height: 76,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.accentPrimary,
          ),
        ),
      );
    }
    return _buildFallbackBox(
      colors,
      _error != null ? 'Image failed' : 'Image unavailable',
    );
  }

  Widget _buildFallbackBox(PolyglotColors colors, String label) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => unawaited(_load()),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, size: 15, color: colors.textMuted),
            const SizedBox(width: 6),
            Text(
              '$label · Retry',
              style: PolyglotTypography.uiLabel(colors.textSecondary, size: 11),
            ),
          ],
        ),
      ),
    );
  }
}
