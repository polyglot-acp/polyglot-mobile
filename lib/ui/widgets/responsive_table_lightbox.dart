import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'polyglot_surface_theme.dart';
import 'responsive_markdown_table.dart';
import 'room_style.dart';

/// Opens an Altitude-2 fullscreen table lightbox displaying [table] as a full
/// 2D horizontal+vertical grid with a sticky frozen Column 1 and sticky header.
Future<void> showResponsiveTableLightbox(
  BuildContext context, {
  required ParsedMarkdownTable table,
  bool isRoomMode = false,
  RoomStyle? roomStyle,
  void Function(String url, String title)? onTapLink,
}) {
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 240),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (_, _, _) => ResponsiveTableLightbox(
        table: table,
        isRoomMode: isRoomMode,
        roomStyle: roomStyle,
        onTapLink: onTapLink,
      ),
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutQuart,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    ),
  );
}

/// Altitude-2 fullscreen table lightbox with a sticky frozen Column 1, sticky
/// header row, smooth 2D scrolling, and tap/back dismissal.
final class ResponsiveTableLightbox extends StatefulWidget {
  const ResponsiveTableLightbox({
    super.key,
    required this.table,
    this.isRoomMode = false,
    this.roomStyle,
    this.onTapLink,
  });

  final ParsedMarkdownTable table;
  final bool isRoomMode;
  final RoomStyle? roomStyle;
  final void Function(String url, String title)? onTapLink;

  @override
  State<ResponsiveTableLightbox> createState() =>
      _ResponsiveTableLightboxState();
}

final class _ResponsiveTableLightboxState extends State<ResponsiveTableLightbox> {
  late final ScrollController _horizontalController;
  late final ValueNotifier<double> _horizontalOffset;

  @override
  void initState() {
    super.initState();
    _horizontalController = ScrollController()..addListener(_syncOffset);
    _horizontalOffset = ValueNotifier<double>(0.0);
  }

  void _syncOffset() {
    if (!_horizontalController.hasClients) return;
    final next = _horizontalController.offset.clamp(0.0, double.infinity);
    if (_horizontalOffset.value != next) {
      _horizontalOffset.value = next;
    }
  }

  @override
  void dispose() {
    _horizontalController.removeListener(_syncOffset);
    _horizontalController.dispose();
    _horizontalOffset.dispose();
    super.dispose();
  }

  static List<double> _computeColumnWidths(
    ParsedMarkdownTable table,
    double availableWidth,
  ) {
    final count = table.columnCount;
    if (count == 0) return const <double>[];

    final maxCol0 = math.max(92.0, math.min(136.0, availableWidth * 0.38));
    final widths = List<double>.filled(count, 112.0);
    for (var c = 0; c < count; c++) {
      var maxChars = table.headers[c].trim().length;
      for (final row in table.rows) {
        if (c < row.length) {
          final len = row[c].trim().length;
          if (len > maxChars) maxChars = len;
        }
      }
      final estimated = 28.0 + maxChars * 7.6;
      widths[c] = c == 0
          ? estimated.clamp(88.0, maxCol0)
          : estimated.clamp(96.0, 220.0);
    }

    final total = widths.fold<double>(0.0, (a, b) => a + b);
    if (total > 0 && total < availableWidth) {
      final scale = availableWidth / total;
      for (var c = 0; c < count; c++) {
        widths[c] *= scale;
      }
    }
    return widths;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final style =
        widget.roomStyle ??
        (isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final surface = PolyglotSurfaceTheme.resolve(
      isRoomMode: widget.isRoomMode,
      roomStyle: style,
      colors: colors,
    );
    final screenSize = MediaQuery.sizeOf(context);
    final scrimColor = isDark
        ? const Color(0xCC070709)
        : const Color(0x991A1816);
    final headerBg = surface.slipSurface;
    final evenRowBg = surface.cardSurface;
    final oddRowBg = Color.alphaBlend(
      surface.inkPrimary.withValues(alpha: isDark ? 0.035 : 0.025),
      surface.cardSurface,
    );
    final shadowColor = Colors.black.withValues(alpha: isDark ? 0.36 : 0.12);

    final headerTextStyle = PolyglotTypography.body(
      surface.inkPrimary,
      size: 12.5,
      weight: FontWeight.w600,
    ).copyWith(height: 1.35);
    final frozenColStyle = PolyglotTypography.body(
      surface.inkPrimary,
      size: 12.5,
      weight: FontWeight.w600,
    ).copyWith(height: 1.4);
    final cellTextStyle = PolyglotTypography.body(
      surface.inkPrimary,
      size: 12.5,
    ).copyWith(height: 1.4);

    final col0Name = widget.table.headers.isNotEmpty
        ? widget.table.headers.first.trim()
        : 'Col 1';

    return Scaffold(
      key: const ValueKey<String>('responsive-table-lightbox'),
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey<String>('responsive-table-lightbox-backdrop'),
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: ColoredBox(color: scrimColor),
            ),
          ),
          SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 20,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 920,
                    maxHeight: math.max(240.0, screenSize.height * 0.82),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      key: const ValueKey<String>(
                        'responsive-table-lightbox-card',
                      ),
                      decoration: BoxDecoration(
                        color: surface.paperBackground,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: surface.hairlineBorder),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.52 : 0.18,
                            ),
                            blurRadius: 28,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SelectionArea(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildTopBar(
                              context,
                              surface: surface,
                              headerBg: headerBg,
                              col0Name: col0Name,
                            ),
                            Flexible(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final availableWidth =
                                      constraints.hasBoundedWidth
                                      ? constraints.maxWidth
                                      : screenSize.width - 24;
                                  final colWidths = _computeColumnWidths(
                                    widget.table,
                                    availableWidth,
                                  );
                                  final totalWidth = colWidths.fold<double>(
                                    0.0,
                                    (a, b) => a + b,
                                  );

                                  return SingleChildScrollView(
                                    key: const ValueKey<String>(
                                      'responsive-table-lightbox-hscroll',
                                    ),
                                    controller: _horizontalController,
                                    scrollDirection: Axis.horizontal,
                                    physics: const ClampingScrollPhysics(),
                                    child: SizedBox(
                                      width: totalWidth,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          DecoratedBox(
                                            decoration: BoxDecoration(
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: surface.hairlineBorder,
                                                ),
                                              ),
                                            ),
                                            child: _StickyFirstColumnRow(
                                              key: const ValueKey<String>(
                                                'responsive-table-lightbox-header-row',
                                              ),
                                              columnWidths: colWidths,
                                              horizontalOffset:
                                                  _horizontalOffset,
                                              dividerColor:
                                                  surface.hairlineBorder,
                                              shadowColor: shadowColor,
                                              children: List<Widget>.generate(
                                                widget.table.columnCount,
                                                (col) => _buildGridCell(
                                                  rawMarkdown:
                                                      widget.table.headers[col],
                                                  style: headerTextStyle,
                                                  backgroundColor: headerBg,
                                                  borderColor:
                                                      surface.hairlineBorder,
                                                  alignment: widget
                                                      .table
                                                      .alignments[col],
                                                  showRightBorder:
                                                      col > 0 &&
                                                      col <
                                                          widget
                                                                  .table
                                                                  .columnCount -
                                                              1,
                                                  roomStyle: style,
                                                ),
                                                growable: false,
                                              ),
                                            ),
                                          ),
                                          Flexible(
                                            child: SingleChildScrollView(
                                              key: const ValueKey<String>(
                                                'responsive-table-lightbox-vscroll',
                                              ),
                                              scrollDirection: Axis.vertical,
                                              physics:
                                                  const ClampingScrollPhysics(),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  for (
                                                    var r = 0;
                                                    r <
                                                        widget
                                                            .table
                                                            .rows
                                                            .length;
                                                    r++
                                                  )
                                                    DecoratedBox(
                                                      decoration: BoxDecoration(
                                                        border:
                                                            r <
                                                                widget
                                                                        .table
                                                                        .rows
                                                                        .length -
                                                                    1
                                                            ? Border(
                                                                bottom: BorderSide(
                                                                  color: surface
                                                                      .hairlineBorder,
                                                                ),
                                                              )
                                                            : null,
                                                      ),
                                                      child: _StickyFirstColumnRow(
                                                        key: ValueKey<String>(
                                                          'responsive-table-lightbox-row-$r',
                                                        ),
                                                        columnWidths: colWidths,
                                                        horizontalOffset:
                                                            _horizontalOffset,
                                                        dividerColor: surface
                                                            .hairlineBorder,
                                                        shadowColor:
                                                            shadowColor,
                                                        children: List<Widget>.generate(
                                                          widget
                                                              .table
                                                              .columnCount,
                                                          (col) => _buildGridCell(
                                                            rawMarkdown: widget
                                                                .table
                                                                .rows[r][col],
                                                            style: col == 0
                                                                ? frozenColStyle
                                                                : cellTextStyle,
                                                            backgroundColor:
                                                                r.isEven
                                                                ? evenRowBg
                                                                : oddRowBg,
                                                            borderColor: surface
                                                                .hairlineBorder,
                                                            alignment: widget
                                                                .table
                                                                .alignments[col],
                                                            showRightBorder:
                                                                col > 0 &&
                                                                col <
                                                                    widget
                                                                            .table
                                                                            .columnCount -
                                                                        1,
                                                            roomStyle: style,
                                                          ),
                                                          growable: false,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required Color headerBg,
    required String col0Name,
  }) {
    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        decoration: BoxDecoration(
          color: headerBg,
          border: Border(bottom: BorderSide(color: surface.hairlineBorder)),
        ),
        child: Row(
          children: [
            Icon(Icons.table_chart_outlined, size: 16, color: surface.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Table View · ${widget.table.rows.length}×${widget.table.columnCount}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      surface.inkPrimary,
                      size: 12.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Frozen: $col0Name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      surface.inkMuted,
                      size: 10.5,
                    ),
                  ),
                ],
              ),
            ),
            Semantics(
              button: true,
              label: 'Close table view',
              child: IconButton(
                key: const ValueKey<String>('responsive-table-lightbox-close'),
                tooltip: 'Close',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                style: IconButton.styleFrom(
                  foregroundColor: surface.inkPrimary,
                ),
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridCell({
    required String rawMarkdown,
    required TextStyle style,
    required Color backgroundColor,
    required Color borderColor,
    required TextAlign alignment,
    required bool showRightBorder,
    required RoomStyle roomStyle,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: backgroundColor,
        border: showRightBorder
            ? Border(right: BorderSide(color: borderColor))
            : null,
      ),
      alignment: switch (alignment) {
        TextAlign.center => Alignment.center,
        TextAlign.right => Alignment.centerRight,
        _ => Alignment.centerLeft,
      },
      child: buildResponsiveMarkdownTableCell(
        rawMarkdown: rawMarkdown,
        style: style,
        isRoomMode: widget.isRoomMode,
        roomStyle: roomStyle,
        isStreaming: false,
        linkRefDefs: widget.table.linkRefDefs,
        textAlign: alignment,
        onTapLink: widget.onTapLink,
      ),
    );
  }
}

final class _StickyFirstColumnParentData
    extends ContainerBoxParentData<RenderBox> {}

/// Lays out a single table row at unified max-cell height and paints child 0
/// (Column 1) sticky-pinned at [horizontalOffset] on top of Columns `2..N`
/// using paint-only translation (zero relayout while scrolling).
final class _StickyFirstColumnRow extends MultiChildRenderObjectWidget {
  const _StickyFirstColumnRow({
    super.key,
    required this.columnWidths,
    required this.horizontalOffset,
    required this.dividerColor,
    required this.shadowColor,
    required super.children,
  });

  final List<double> columnWidths;
  final ValueListenable<double> horizontalOffset;
  final Color dividerColor;
  final Color shadowColor;

  @override
  _RenderStickyFirstColumnRow createRenderObject(BuildContext context) {
    return _RenderStickyFirstColumnRow(
      columnWidths,
      horizontalOffset,
      dividerColor,
      shadowColor,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStickyFirstColumnRow renderObject,
  ) {
    renderObject
      ..columnWidths = columnWidths
      ..horizontalOffset = horizontalOffset
      ..dividerColor = dividerColor
      ..shadowColor = shadowColor;
  }
}

final class _RenderStickyFirstColumnRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _StickyFirstColumnParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _StickyFirstColumnParentData
        > {
  _RenderStickyFirstColumnRow(
    this._columnWidths,
    this._horizontalOffset,
    this._dividerColor,
    this._shadowColor,
  );

  List<double> _columnWidths;
  ValueListenable<double> _horizontalOffset;
  Color _dividerColor;
  Color _shadowColor;

  set columnWidths(List<double> value) {
    if (_columnWidths.length == value.length) {
      var same = true;
      for (var i = 0; i < value.length; i++) {
        if ((_columnWidths[i] - value[i]).abs() > 0.01) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    _columnWidths = value;
    markNeedsLayout();
  }

  set horizontalOffset(ValueListenable<double> value) {
    if (identical(_horizontalOffset, value)) return;
    if (attached) {
      _horizontalOffset.removeListener(_onHorizontalScroll);
    }
    _horizontalOffset = value;
    if (attached) {
      _horizontalOffset.addListener(_onHorizontalScroll);
    }
    markNeedsPaint();
  }

  set dividerColor(Color value) {
    if (_dividerColor == value) return;
    _dividerColor = value;
    markNeedsPaint();
  }

  set shadowColor(Color value) {
    if (_shadowColor == value) return;
    _shadowColor = value;
    markNeedsPaint();
  }

  void _onHorizontalScroll() => markNeedsPaint();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _horizontalOffset.addListener(_onHorizontalScroll);
  }

  @override
  void detach() {
    _horizontalOffset.removeListener(_onHorizontalScroll);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _StickyFirstColumnParentData) {
      child.parentData = _StickyFirstColumnParentData();
    }
  }

  double get _clampedStickyDx {
    final first = firstChild;
    if (first == null) return 0.0;
    final maxDx = math.max(0.0, size.width - first.size.width);
    return _horizontalOffset.value.clamp(0.0, maxDx);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _columnWidths.fold<double>(0.0, (a, b) => a + b);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      computeMinIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) {
    var maxH = 0.0;
    var child = firstChild;
    var index = 0;
    while (child != null) {
      final w = index < _columnWidths.length ? _columnWidths[index] : 100.0;
      maxH = math.max(maxH, child.getMinIntrinsicHeight(w));
      child = childAfter(child);
      index++;
    }
    return maxH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    var maxH = 0.0;
    var child = firstChild;
    var index = 0;
    while (child != null) {
      final w = index < _columnWidths.length ? _columnWidths[index] : 100.0;
      maxH = math.max(maxH, child.getMaxIntrinsicHeight(w));
      child = childAfter(child);
      index++;
    }
    return maxH;
  }

  @override
  void performLayout() {
    var totalWidth = 0.0;
    var maxHeight = 0.0;
    var child = firstChild;
    var index = 0;

    while (child != null) {
      final w = index < _columnWidths.length ? _columnWidths[index] : 100.0;
      child.layout(BoxConstraints.tightFor(width: w), parentUsesSize: true);
      totalWidth += w;
      if (child.size.height > maxHeight) maxHeight = child.size.height;
      child = childAfter(child);
      index++;
    }

    var x = 0.0;
    child = firstChild;
    index = 0;
    while (child != null) {
      final w = index < _columnWidths.length ? _columnWidths[index] : 100.0;
      if ((child.size.height - maxHeight).abs() > 0.01) {
        child.layout(
          BoxConstraints.tightFor(width: w, height: maxHeight),
          parentUsesSize: true,
        );
      }
      final pd = child.parentData! as _StickyFirstColumnParentData;
      pd.offset = Offset(x, 0.0);
      x += w;
      child = pd.nextSibling;
      index++;
    }

    size = constraints.constrain(Size(totalWidth, maxHeight));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final pd = child.parentData! as _StickyFirstColumnParentData;
    if (identical(child, firstChild)) {
      transform.translateByDouble(_clampedStickyDx, 0.0, 0.0, 1.0);
    }
    transform.translateByDouble(pd.offset.dx, pd.offset.dy, 0.0, 1.0);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final first = firstChild;
    if (first == null) return;

    var child = childAfter(first);
    while (child != null) {
      final pd = child.parentData! as _StickyFirstColumnParentData;
      context.paintChild(child, pd.offset + offset);
      child = pd.nextSibling;
    }

    final dx = _clampedStickyDx;
    final firstOffset = offset + Offset(dx, 0.0);
    context.paintChild(first, firstOffset);

    final dividerX = firstOffset.dx + first.size.width;
    final dividerPaint = Paint()
      ..color = _dividerColor
      ..strokeWidth = 1.0;
    context.canvas.drawLine(
      Offset(dividerX - 0.5, firstOffset.dy),
      Offset(dividerX - 0.5, firstOffset.dy + size.height),
      dividerPaint,
    );

    if (dx > 0.5) {
      final availableShadow = math.min(
        8.0,
        math.max(0.0, size.width - (dx + first.size.width)),
      );
      if (availableShadow > 0.5) {
        final shadowRect = Rect.fromLTWH(
          dividerX,
          firstOffset.dy,
          availableShadow,
          size.height,
        );
        final shadowPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[
              _shadowColor,
              _shadowColor.withValues(alpha: 0.0),
            ],
          ).createShader(shadowRect);
        context.canvas.drawRect(shadowRect, shadowPaint);
      }
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final first = firstChild;
    if (first == null) return false;

    final dx = _clampedStickyDx;
    final hitFirst = result.addWithPaintOffset(
      offset: Offset(dx, 0.0),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          first.hitTest(result, position: transformed),
    );
    if (hitFirst) return true;

    var child = lastChild;
    while (child != null && !identical(child, first)) {
      final pd = child.parentData! as _StickyFirstColumnParentData;
      final hit = result.addWithPaintOffset(
        offset: pd.offset,
        position: position,
        hitTest: (BoxHitTestResult result, Offset transformed) =>
            child!.hitTest(result, position: transformed),
      );
      if (hit) return true;
      child = pd.previousSibling;
    }
    return false;
  }
}
