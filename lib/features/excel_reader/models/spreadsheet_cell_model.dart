import 'package:flutter/material.dart';

/// Value category extracted from an Excel cell.
enum SpreadsheetCellType {
  empty,
  text,
  number,
  boolean,
  date,
  formulaCached,
}

/// Horizontal text alignment supported by the read-only grid.
enum SpreadsheetTextAlign {
  left,
  center,
  right,
}

/// Basic visual formatting preserved from XLSX styles when available.
@immutable
class SpreadsheetCellStyle {
  final bool bold;
  final bool italic;
  final double? fontSize;
  final Color? backgroundColor;
  final Color? textColor;
  final SpreadsheetTextAlign horizontalAlign;
  final bool hasBorder;

  const SpreadsheetCellStyle({
    this.bold = false,
    this.italic = false,
    this.fontSize,
    this.backgroundColor,
    this.textColor,
    this.horizontalAlign = SpreadsheetTextAlign.left,
    this.hasBorder = false,
  });

  static const SpreadsheetCellStyle plain = SpreadsheetCellStyle();
}

/// Immutable representation of one cell in a worksheet.
@immutable
class SpreadsheetCellModel {
  final int row;
  final int column;
  final SpreadsheetCellType type;
  final String displayValue;
  final String searchableText;
  final SpreadsheetCellStyle style;
  final bool isFormulaResult;

  const SpreadsheetCellModel({
    required this.row,
    required this.column,
    required this.type,
    required this.displayValue,
    required this.searchableText,
    this.style = SpreadsheetCellStyle.plain,
    this.isFormulaResult = false,
  });

  bool get isEmpty => type == SpreadsheetCellType.empty && displayValue.isEmpty;
}

/// Coordinates of a cell inside the active worksheet (0-based indices).
@immutable
class CellPosition {
  final int row;
  final int column;

  const CellPosition(this.row, this.column);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CellPosition && row == other.row && column == other.column;

  @override
  int get hashCode => Object.hash(row, column);
}
