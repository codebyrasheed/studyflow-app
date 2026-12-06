import 'package:flutter/foundation.dart';

import '../excel_reader_constants.dart';
import 'spreadsheet_cell_model.dart';

/// Immutable representation of a single worksheet in an XLSX workbook.
///
/// Stores cells sparsely by row/column index so large sheets with blank areas
/// do not allocate thousands of empty cell objects.
@immutable
class WorksheetModel {
  final String name;
  final int rowCount;
  final int columnCount;
  final Map<int, Map<int, SpreadsheetCellModel>> rows;
  final List<double> columnWidths;
  final List<double> rowHeights;

  const WorksheetModel({
    required this.name,
    required this.rowCount,
    required this.columnCount,
    required this.rows,
    this.columnWidths = const [],
    this.rowHeights = const [],
  });

  bool get isEmpty => rowCount == 0 || columnCount == 0 || rows.isEmpty;

  SpreadsheetCellModel? cellAt(int row, int column) => rows[row]?[column];

  double columnWidthAt(int column) {
    if (column >= 0 && column < columnWidths.length) {
      return columnWidths[column];
    }
    return kExcelDefaultColumnWidth;
  }

  double rowHeightAt(int row) {
    if (row >= 0 && row < rowHeights.length) {
      return rowHeights[row];
    }
    return kExcelDefaultRowHeight;
  }
}
