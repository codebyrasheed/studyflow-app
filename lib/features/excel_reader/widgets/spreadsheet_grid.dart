import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../excel_reader_constants.dart';
import '../models/spreadsheet_cell_model.dart';
import '../models/worksheet_model.dart';

/// Computes cumulative column and row pixel offsets for fast O(log N) viewport
/// culling and exact scroll-to-cell targeting.
class SpreadsheetLayoutMetrics {
  final List<double> columnOffsets;
  final List<double> rowOffsets;
  final double zoom;

  const SpreadsheetLayoutMetrics({
    required this.columnOffsets,
    required this.rowOffsets,
    required this.zoom,
  });

  factory SpreadsheetLayoutMetrics.compute({
    required WorksheetModel worksheet,
    required double zoom,
    required bool wrapText,
  }) {
    final colCount = worksheet.columnCount;
    final rowCount = worksheet.rowCount;
    final colOffsets = List<double>.filled(colCount + 1, 0.0);
    for (var c = 0; c < colCount; c++) {
      colOffsets[c + 1] = colOffsets[c] + worksheet.columnWidthAt(c) * zoom;
    }

    final extraRowHeights = <int, double>{};
    if (wrapText && worksheet.rows.isNotEmpty) {
      for (final rowEntry in worksheet.rows.entries) {
        var maxLines = 1;
        for (final cell in rowEntry.value.values) {
          final text = cell.displayValue;
          if (text.isEmpty) continue;
          final colWidth = worksheet.columnWidthAt(cell.column);
          final charsPerLine = math.max(8, ((colWidth - 16) / 7.6).floor());
          final explicitLines = '\n'.allMatches(text).length + 1;
          final wrappedLines = (text.length / charsPerLine).ceil();
          final needed = math.max(explicitLines, wrappedLines);
          if (needed > maxLines) {
            maxLines = needed;
            if (maxLines >= 4) break;
          }
        }
        if (maxLines > 1) {
          final clampedLines = maxLines.clamp(1, 4);
          extraRowHeights[rowEntry.key] = clampedLines * 17.5 + 14.0;
        }
      }
    }

    final rowOffsets = List<double>.filled(rowCount + 1, 0.0);
    for (var r = 0; r < rowCount; r++) {
      final base = worksheet.rowHeightAt(r);
      final effective = math.max(base, extraRowHeights[r] ?? base);
      rowOffsets[r + 1] = rowOffsets[r] + effective * zoom;
    }

    return SpreadsheetLayoutMetrics(
      columnOffsets: colOffsets,
      rowOffsets: rowOffsets,
      zoom: zoom,
    );
  }

  double get totalWidth => columnOffsets.isEmpty ? 0.0 : columnOffsets.last;
  double get totalHeight => rowOffsets.isEmpty ? 0.0 : rowOffsets.last;

  /// Returns the inclusive visible `[start, end]` index range for [offsets].
  static (int, int) visibleRange(
    List<double> offsets,
    double viewportStart,
    double viewportEnd,
  ) {
    final count = offsets.length - 1;
    if (count <= 0) return (0, -1);

    // Binary search first index whose trailing edge exceeds viewportStart.
    var low = 0;
    var high = count - 1;
    var first = count;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (offsets[mid + 1] > viewportStart) {
        first = mid;
        high = mid - 1;
      } else {
        low = mid + 1;
      }
    }
    if (first >= count) return (0, -1);

    // Binary search last index whose leading edge precedes viewportEnd.
    low = first;
    high = count - 1;
    var last = first;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (offsets[mid] < viewportEnd) {
        last = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return (first, last);
  }

  /// Converts a 0-based column index to Excel column letters (`0 -> A`, `26 -> AA`).
  static String columnLabel(int index) {
    var n = index + 1;
    final buffer = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      buffer.writeCharCode(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return buffer.toString().split('').reversed.join();
  }

  static String cellAddress(CellPosition position) =>
      '${columnLabel(position.column)}${position.row + 1}';
}

/// High-performance, viewport-virtualized 2D spreadsheet grid with frozen row
/// and column headers and zero gesture conflicts between axes.
class SpreadsheetGrid extends StatefulWidget {
  final WorksheetModel worksheet;
  final double zoom;
  final bool showGridlines;
  final bool wrapText;
  final Set<CellPosition> matchedCells;
  final CellPosition? activeMatch;
  final CellPosition? selectedCell;
  final ValueChanged<CellPosition>? onCellTap;
  final ScrollController? horizontalController;
  final ScrollController? verticalController;

  const SpreadsheetGrid({
    super.key,
    required this.worksheet,
    this.zoom = kExcelDefaultZoom,
    this.showGridlines = true,
    this.wrapText = false,
    this.matchedCells = const {},
    this.activeMatch,
    this.selectedCell,
    this.onCellTap,
    this.horizontalController,
    this.verticalController,
  });

  @override
  State<SpreadsheetGrid> createState() => _SpreadsheetGridState();
}

class _SpreadsheetGridState extends State<SpreadsheetGrid> {
  ScrollController? _ownedHorizontal;
  ScrollController? _ownedVertical;
  late SpreadsheetLayoutMetrics _metrics;
  int _delegateRevision = 0;

  ScrollController get _hController =>
      widget.horizontalController ?? (_ownedHorizontal ??= ScrollController());

  ScrollController get _vController =>
      widget.verticalController ?? (_ownedVertical ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _metrics = SpreadsheetLayoutMetrics.compute(
      worksheet: widget.worksheet,
      zoom: widget.zoom,
      wrapText: widget.wrapText,
    );
  }

  @override
  void didUpdateWidget(covariant SpreadsheetGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final metricsChanged = !identical(oldWidget.worksheet, widget.worksheet) ||
        (oldWidget.zoom - widget.zoom).abs() > 0.0001 ||
        oldWidget.wrapText != widget.wrapText;
    if (metricsChanged) {
      _metrics = SpreadsheetLayoutMetrics.compute(
        worksheet: widget.worksheet,
        zoom: widget.zoom,
        wrapText: widget.wrapText,
      );
    }

    final visualChanged = metricsChanged ||
        oldWidget.showGridlines != widget.showGridlines ||
        oldWidget.activeMatch != widget.activeMatch ||
        oldWidget.selectedCell != widget.selectedCell ||
        !_sameMatches(oldWidget.matchedCells, widget.matchedCells);
    if (visualChanged) {
      _delegateRevision++;
    }
  }

  bool _sameMatches(Set<CellPosition> a, Set<CellPosition> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    return a.containsAll(b);
  }

  @override
  void dispose() {
    _ownedHorizontal?.dispose();
    _ownedVertical?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final sheetBg = isDark ? const Color(0xFF0E0D1D) : Colors.white;
    final headerBg = isDark ? const Color(0xFF17152B) : const Color(0xFFF3F5F9);
    final headerBorderColor =
        isDark ? Colors.white.withValues(alpha: 0.14) : const Color(0xFFD5DAE4);
    final gridBorderColor =
        isDark ? Colors.white.withValues(alpha: 0.10) : const Color(0xFFE3E7EE);

    if (widget.worksheet.isEmpty) {
      return ColoredBox(
        color: sheetBg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.grid_off_rounded,
                  size: 40,
                  color: kExcelAccent.withValues(alpha: 0.8),
                ),
                const SizedBox(height: 12),
                Text(
                  'This worksheet is empty',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Select another sheet tab below if this workbook contains additional sheets.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final headerScale = widget.zoom.clamp(0.85, 1.3).toDouble();
    final rowHeaderWidth =
        _rowHeaderWidthFor(widget.worksheet.rowCount) * headerScale;
    final colHeaderHeight = kExcelColumnHeaderHeight * headerScale;
    final highlightedCell = widget.selectedCell ?? widget.activeMatch;

    final delegate = _SpreadsheetCellDelegate(
      revision: _delegateRevision,
      isDark: isDark,
      maxXIndex: widget.worksheet.columnCount - 1,
      maxYIndex: widget.worksheet.rowCount - 1,
      builder: (ctx, vicinity) {
        final row = vicinity.yIndex;
        final col = vicinity.xIndex;
        final pos = CellPosition(row, col);
        final cell = widget.worksheet.cellAt(row, col);
        final isMatch = widget.matchedCells.contains(pos);
        final isActiveMatch = widget.activeMatch == pos;
        final isSelected = widget.selectedCell == pos;

        return _SpreadsheetCellView(
          cell: cell,
          isDark: isDark,
          zoom: widget.zoom,
          showGridlines: widget.showGridlines,
          wrapText: widget.wrapText,
          gridBorderColor: gridBorderColor,
          isMatch: isMatch,
          isActiveMatch: isActiveMatch,
          isSelected: isSelected,
          onTap: widget.onCellTap == null ? null : () => widget.onCellTap!(pos),
        );
      },
    );

    return ColoredBox(
      color: sheetBg,
      child: Column(
        children: [
          SizedBox(
            height: colHeaderHeight,
            child: Row(
              children: [
                Container(
                  width: rowHeaderWidth,
                  height: colHeaderHeight,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: headerBg,
                    border: Border(
                      right: BorderSide(color: headerBorderColor, width: 0.9),
                      bottom: BorderSide(color: headerBorderColor, width: 0.9),
                    ),
                  ),
                  child: highlightedCell == null
                      ? Icon(
                          Icons.grid_4x4_rounded,
                          size: 14,
                          color: onSurface.withValues(alpha: 0.45),
                        )
                      : Text(
                          SpreadsheetLayoutMetrics.cellAddress(highlightedCell),
                          maxLines: 1,
                          overflow: TextOverflow.clip,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: kExcelAccent,
                          ),
                        ),
                ),
                Expanded(
                  child: _FrozenColumnHeaders(
                    controller: _hController,
                    metrics: _metrics,
                    height: colHeaderHeight,
                    headerBg: headerBg,
                    borderColor: headerBorderColor,
                    textColor: onSurface,
                    highlightedCol: highlightedCell?.column,
                    isDark: isDark,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                SizedBox(
                  width: rowHeaderWidth,
                  child: _FrozenRowHeaders(
                    controller: _vController,
                    metrics: _metrics,
                    width: rowHeaderWidth,
                    headerBg: headerBg,
                    borderColor: headerBorderColor,
                    textColor: onSurface,
                    highlightedRow: highlightedCell?.row,
                    isDark: isDark,
                  ),
                ),
                Expanded(
                  child: _SpreadsheetTwoDimensionalScrollView(
                    metrics: _metrics,
                    delegate: delegate,
                    horizontalDetails: ScrollableDetails.horizontal(
                      controller: _hController,
                      physics: const ClampingScrollPhysics(),
                    ),
                    verticalDetails: ScrollableDetails.vertical(
                      controller: _vController,
                      physics: const ClampingScrollPhysics(),
                    ),
                    diagonalDragBehavior: DiagonalDragBehavior.free,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  double _rowHeaderWidthFor(int rowCount) {
    if (rowCount >= 10000) return 64.0;
    if (rowCount >= 1000) return 56.0;
    return kExcelRowHeaderWidth;
  }
}

class _FrozenColumnHeaders extends StatelessWidget {
  final ScrollController controller;
  final SpreadsheetLayoutMetrics metrics;
  final double height;
  final Color headerBg;
  final Color borderColor;
  final Color textColor;
  final int? highlightedCol;
  final bool isDark;

  const _FrozenColumnHeaders({
    required this.controller,
    required this.metrics,
    required this.height,
    required this.headerBg,
    required this.borderColor,
    required this.textColor,
    required this.highlightedCol,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: ColoredBox(
        color: headerBg,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return AnimatedBuilder(
              animation: controller,
              builder: (context, _) {
                final scrollX = (controller.hasClients &&
                        controller.positions.length == 1 &&
                        controller.position.hasPixels)
                    ? controller.offset
                    : 0.0;
                final (firstCol, lastCol) =
                    SpreadsheetLayoutMetrics.visibleRange(
                  metrics.columnOffsets,
                  scrollX - 40,
                  scrollX + constraints.maxWidth + 40,
                );
                if (lastCol < firstCol) {
                  return const SizedBox.expand();
                }

                return Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    for (var c = firstCol; c <= lastCol; c++)
                      Positioned(
                        left: metrics.columnOffsets[c] - scrollX,
                        top: 0,
                        width: metrics.columnOffsets[c + 1] -
                            metrics.columnOffsets[c],
                        height: height,
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: highlightedCol == c
                                ? kExcelAccent.withValues(
                                    alpha: isDark ? 0.20 : 0.14,
                                  )
                                : headerBg,
                            border: Border(
                              right: BorderSide(color: borderColor, width: 0.7),
                              bottom:
                                  BorderSide(color: borderColor, width: 0.9),
                            ),
                          ),
                          child: Text(
                            SpreadsheetLayoutMetrics.columnLabel(c),
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: highlightedCol == c
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: highlightedCol == c
                                  ? kExcelAccent
                                  : textColor.withValues(alpha: 0.74),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _FrozenRowHeaders extends StatelessWidget {
  final ScrollController controller;
  final SpreadsheetLayoutMetrics metrics;
  final double width;
  final Color headerBg;
  final Color borderColor;
  final Color textColor;
  final int? highlightedRow;
  final bool isDark;

  const _FrozenRowHeaders({
    required this.controller,
    required this.metrics,
    required this.width,
    required this.headerBg,
    required this.borderColor,
    required this.textColor,
    required this.highlightedRow,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: ColoredBox(
        color: headerBg,
        child: LayoutBuilder(
          builder: (context, constraints) {
            return AnimatedBuilder(
              animation: controller,
              builder: (context, _) {
                final scrollY = (controller.hasClients &&
                        controller.positions.length == 1 &&
                        controller.position.hasPixels)
                    ? controller.offset
                    : 0.0;
                final (firstRow, lastRow) =
                    SpreadsheetLayoutMetrics.visibleRange(
                  metrics.rowOffsets,
                  scrollY - 40,
                  scrollY + constraints.maxHeight + 40,
                );
                if (lastRow < firstRow) {
                  return const SizedBox.expand();
                }

                return Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    for (var r = firstRow; r <= lastRow; r++)
                      Positioned(
                        left: 0,
                        top: metrics.rowOffsets[r] - scrollY,
                        width: width,
                        height:
                            metrics.rowOffsets[r + 1] - metrics.rowOffsets[r],
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: highlightedRow == r
                                ? kExcelAccent.withValues(
                                    alpha: isDark ? 0.20 : 0.14,
                                  )
                                : headerBg,
                            border: Border(
                              right: BorderSide(color: borderColor, width: 0.9),
                              bottom:
                                  BorderSide(color: borderColor, width: 0.7),
                            ),
                          ),
                          child: Text(
                            '${r + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: highlightedRow == r
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: highlightedRow == r
                                  ? kExcelAccent
                                  : textColor.withValues(alpha: 0.72),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _SpreadsheetCellView extends StatelessWidget {
  final SpreadsheetCellModel? cell;
  final bool isDark;
  final double zoom;
  final bool showGridlines;
  final bool wrapText;
  final Color gridBorderColor;
  final bool isMatch;
  final bool isActiveMatch;
  final bool isSelected;
  final VoidCallback? onTap;

  const _SpreadsheetCellView({
    required this.cell,
    required this.isDark,
    required this.zoom,
    required this.showGridlines,
    required this.wrapText,
    required this.gridBorderColor,
    required this.isMatch,
    required this.isActiveMatch,
    required this.isSelected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final style = cell?.style ?? SpreadsheetCellStyle.plain;
    final text = cell?.displayValue ?? '';

    Color? backgroundColor = style.backgroundColor;
    if (isActiveMatch) {
      backgroundColor = Color.alphaBlend(
        kExcelAccent.withValues(alpha: isDark ? 0.34 : 0.24),
        backgroundColor ?? (isDark ? const Color(0xFF0E0D1D) : Colors.white),
      );
    } else if (isMatch) {
      backgroundColor = Color.alphaBlend(
        const Color(0xFFFACC15).withValues(alpha: isDark ? 0.24 : 0.30),
        backgroundColor ?? (isDark ? const Color(0xFF0E0D1D) : Colors.white),
      );
    }

    final defaultFg =
        isDark ? const Color(0xFFF5F3FF) : const Color(0xFF1B1636);
    final effectiveTextColor = _resolveReadableTextColor(
      requestedTextColor: style.textColor,
      explicitBackground: backgroundColor,
      defaultColor: defaultFg,
      isDark: isDark,
    );

    final Border? border;
    if (isActiveMatch || isSelected) {
      border = Border.all(color: kExcelAccent, width: 1.8);
    } else if (isMatch) {
      border = Border.all(color: const Color(0xFFEAB308), width: 1.2);
    } else if (style.hasBorder) {
      final strongBorder = isDark
          ? Colors.white.withValues(alpha: 0.28)
          : const Color(0xFFAEB7C6);
      border = Border(
        right: BorderSide(color: strongBorder, width: 0.8),
        bottom: BorderSide(color: strongBorder, width: 0.8),
      );
    } else if (showGridlines) {
      border = Border(
        right: BorderSide(color: gridBorderColor, width: 0.6),
        bottom: BorderSide(color: gridBorderColor, width: 0.6),
      );
    } else {
      border = null;
    }

    final Alignment alignment;
    final TextAlign textAlign;
    switch (style.horizontalAlign) {
      case SpreadsheetTextAlign.center:
        alignment = Alignment.center;
        textAlign = TextAlign.center;
      case SpreadsheetTextAlign.right:
        alignment = Alignment.centerRight;
        textAlign = TextAlign.right;
      case SpreadsheetTextAlign.left:
        alignment = Alignment.centerLeft;
        textAlign = TextAlign.left;
    }

    final Widget content;
    if (text.isEmpty) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: backgroundColor,
          border: border,
        ),
        child: const SizedBox.expand(),
      );
    } else {
      final baseFontSize = (style.fontSize ?? 13.0).clamp(9.0, 22.0);
      final scaledFontSize = (baseFontSize * zoom).clamp(8.5, 32.0).toDouble();
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: backgroundColor,
          border: border,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: (8.0 * zoom).clamp(4.0, 14.0),
            vertical: (4.0 * zoom).clamp(2.0, 8.0),
          ),
          child: Align(
            alignment: alignment,
            child: Text(
              text,
              textAlign: textAlign,
              softWrap: wrapText,
              maxLines: wrapText ? 4 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: scaledFontSize,
                height: 1.22,
                fontWeight: style.bold ? FontWeight.w700 : FontWeight.w400,
                fontStyle: style.italic ? FontStyle.italic : FontStyle.normal,
                color: effectiveTextColor,
              ),
            ),
          ),
        ),
      );
    }

    if (onTap == null) return content;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: content,
    );
  }

  static Color _resolveReadableTextColor({
    required Color? requestedTextColor,
    required Color? explicitBackground,
    required Color defaultColor,
    required bool isDark,
  }) {
    if (explicitBackground != null) {
      final bgDark = ThemeData.estimateBrightnessForColor(explicitBackground) ==
          Brightness.dark;
      if (requestedTextColor == null) {
        return bgDark ? const Color(0xFFF8FAFC) : const Color(0xFF111827);
      }
      final fgLum = requestedTextColor.computeLuminance();
      final bgLum = explicitBackground.computeLuminance();
      final ratio =
          (math.max(fgLum, bgLum) + 0.05) / (math.min(fgLum, bgLum) + 0.05);
      if (ratio >= 2.6) return requestedTextColor;
      return bgDark ? const Color(0xFFF8FAFC) : const Color(0xFF111827);
    }

    if (requestedTextColor == null) return defaultColor;
    final lum = requestedTextColor.computeLuminance();
    if (isDark && lum < 0.16) {
      // Map Excel's default black/near-black font color cleanly for Dark Mode.
      return defaultColor;
    }
    if (!isDark && lum > 0.88) {
      // Map white text on an unfilled light cell cleanly for Light Mode.
      return defaultColor;
    }
    return requestedTextColor;
  }
}

class _SpreadsheetCellDelegate extends TwoDimensionalChildBuilderDelegate {
  final int revision;
  final bool isDark;

  _SpreadsheetCellDelegate({
    required this.revision,
    required this.isDark,
    required super.maxXIndex,
    required super.maxYIndex,
    required super.builder,
  });

  @override
  bool shouldRebuild(covariant _SpreadsheetCellDelegate oldDelegate) {
    return revision != oldDelegate.revision ||
        isDark != oldDelegate.isDark ||
        maxXIndex != oldDelegate.maxXIndex ||
        maxYIndex != oldDelegate.maxYIndex;
  }
}

class _SpreadsheetTwoDimensionalScrollView extends TwoDimensionalScrollView {
  final SpreadsheetLayoutMetrics metrics;

  const _SpreadsheetTwoDimensionalScrollView({
    required this.metrics,
    required super.delegate,
    required super.horizontalDetails,
    required super.verticalDetails,
    super.diagonalDragBehavior = DiagonalDragBehavior.free,
  });

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset verticalOffset,
    ViewportOffset horizontalOffset,
  ) {
    return _SpreadsheetViewport(
      metrics: metrics,
      verticalOffset: verticalOffset,
      verticalAxisDirection: verticalDetails.direction,
      horizontalOffset: horizontalOffset,
      horizontalAxisDirection: horizontalDetails.direction,
      delegate: delegate,
      mainAxis: mainAxis,
      clipBehavior: clipBehavior,
    );
  }
}

class _SpreadsheetViewport extends TwoDimensionalViewport {
  final SpreadsheetLayoutMetrics metrics;

  const _SpreadsheetViewport({
    required this.metrics,
    required super.verticalOffset,
    required super.verticalAxisDirection,
    required super.horizontalOffset,
    required super.horizontalAxisDirection,
    required super.delegate,
    required super.mainAxis,
    super.clipBehavior = Clip.hardEdge,
  });

  @override
  _RenderSpreadsheetViewport createRenderObject(BuildContext context) {
    return _RenderSpreadsheetViewport(
      metrics: metrics,
      horizontalOffset: horizontalOffset,
      horizontalAxisDirection: horizontalAxisDirection,
      verticalOffset: verticalOffset,
      verticalAxisDirection: verticalAxisDirection,
      mainAxis: mainAxis,
      delegate: delegate,
      childManager: context as TwoDimensionalChildManager,
      clipBehavior: clipBehavior,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSpreadsheetViewport renderObject,
  ) {
    renderObject
      ..metrics = metrics
      ..horizontalOffset = horizontalOffset
      ..horizontalAxisDirection = horizontalAxisDirection
      ..verticalOffset = verticalOffset
      ..verticalAxisDirection = verticalAxisDirection
      ..mainAxis = mainAxis
      ..delegate = delegate
      ..clipBehavior = clipBehavior;
  }
}

class _RenderSpreadsheetViewport extends RenderTwoDimensionalViewport {
  SpreadsheetLayoutMetrics _metrics;

  _RenderSpreadsheetViewport({
    required SpreadsheetLayoutMetrics metrics,
    required super.horizontalOffset,
    required super.horizontalAxisDirection,
    required super.verticalOffset,
    required super.verticalAxisDirection,
    required super.delegate,
    required super.mainAxis,
    required super.childManager,
    super.clipBehavior = Clip.hardEdge,
  }) : _metrics = metrics;

  SpreadsheetLayoutMetrics get metrics => _metrics;
  set metrics(SpreadsheetLayoutMetrics value) {
    if (identical(_metrics, value)) return;
    _metrics = value;
    markNeedsLayout(withDelegateRebuild: true);
  }

  @override
  void layoutChildSequence() {
    final maxHorizontal = math.max(
      0.0,
      _metrics.totalWidth - viewportDimension.width,
    );
    final maxVertical = math.max(
      0.0,
      _metrics.totalHeight - viewportDimension.height,
    );

    horizontalOffset.applyContentDimensions(0.0, maxHorizontal);
    verticalOffset.applyContentDimensions(0.0, maxVertical);

    final scrollX = horizontalOffset.pixels;
    final scrollY = verticalOffset.pixels;
    final double cacheX = scrollCacheExtent.style == CacheExtentStyle.viewport
        ? scrollCacheExtent.value * viewportDimension.width
        : math.min(scrollCacheExtent.value, 160.0);
    final double cacheY = scrollCacheExtent.style == CacheExtentStyle.viewport
        ? scrollCacheExtent.value * viewportDimension.height
        : math.min(scrollCacheExtent.value, 160.0);

    final (firstCol, lastCol) = SpreadsheetLayoutMetrics.visibleRange(
      _metrics.columnOffsets,
      scrollX - cacheX,
      scrollX + viewportDimension.width + cacheX,
    );
    final (firstRow, lastRow) = SpreadsheetLayoutMetrics.visibleRange(
      _metrics.rowOffsets,
      scrollY - cacheY,
      scrollY + viewportDimension.height + cacheY,
    );

    if (lastCol < firstCol || lastRow < firstRow) {
      return;
    }

    for (var row = firstRow; row <= lastRow; row++) {
      final cellTop = _metrics.rowOffsets[row];
      final cellHeight = _metrics.rowOffsets[row + 1] - cellTop;
      final layoutY = cellTop - scrollY;

      for (var col = firstCol; col <= lastCol; col++) {
        final cellLeft = _metrics.columnOffsets[col];
        final cellWidth = _metrics.columnOffsets[col + 1] - cellLeft;
        final layoutX = cellLeft - scrollX;

        final vicinity = ChildVicinity(xIndex: col, yIndex: row);
        final child = buildOrObtainChildFor(vicinity);
        if (child == null) continue;

        child.layout(
          BoxConstraints.tightFor(width: cellWidth, height: cellHeight),
          parentUsesSize: true,
        );
        parentDataOf(child).layoutOffset = Offset(layoutX, layoutY);
      }
    }
  }
}
