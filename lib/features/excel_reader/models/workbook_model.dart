import 'package:flutter/foundation.dart';

import 'worksheet_model.dart';

/// Metadata for a spreadsheet source or recently opened item.
@immutable
class RecentExcelFile {
  final String id;
  final String fileName;
  final String? filePath;
  final String? identifier;
  final int sizeBytes;
  final int lastOpenedMs;
  final int modifiedMs;
  final int sheetCount;
  final bool isFavorite;

  const RecentExcelFile({
    required this.id,
    required this.fileName,
    this.filePath,
    this.identifier,
    this.sizeBytes = 0,
    required this.lastOpenedMs,
    this.modifiedMs = 0,
    this.sheetCount = 0,
    this.isFavorite = false,
  });

  String get displayTitle {
    if (fileName.toLowerCase().endsWith('.xlsx')) {
      return fileName.substring(0, fileName.length - 5);
    }
    return fileName;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'fileName': fileName,
        if (filePath != null) 'filePath': filePath,
        if (identifier != null) 'identifier': identifier,
        'sizeBytes': sizeBytes,
        'lastOpenedMs': lastOpenedMs,
        if (modifiedMs > 0) 'modifiedMs': modifiedMs,
        'sheetCount': sheetCount,
        'isFavorite': isFavorite,
      };

  factory RecentExcelFile.fromJson(Map<String, dynamic> json) {
    final fileName = (json['fileName'] as String? ?? '').trim();
    final filePath = json['filePath'] as String?;
    final identifier = json['identifier'] as String?;
    final id = (json['id'] as String?)?.trim();
    return RecentExcelFile(
      id: (id != null && id.isNotEmpty)
          ? id
          : (filePath ?? identifier ?? fileName),
      fileName: fileName.isNotEmpty ? fileName : 'Spreadsheet.xlsx',
      filePath: filePath,
      identifier: identifier,
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      lastOpenedMs: (json['lastOpenedMs'] as num?)?.toInt() ?? 0,
      modifiedMs: (json['modifiedMs'] as num?)?.toInt() ?? 0,
      sheetCount: (json['sheetCount'] as num?)?.toInt() ?? 0,
      isFavorite: json['isFavorite'] == true,
    );
  }

  RecentExcelFile copyWith({
    String? id,
    String? fileName,
    String? filePath,
    String? identifier,
    int? sizeBytes,
    int? lastOpenedMs,
    int? modifiedMs,
    int? sheetCount,
    bool? isFavorite,
  }) =>
      RecentExcelFile(
        id: id ?? this.id,
        fileName: fileName ?? this.fileName,
        filePath: filePath ?? this.filePath,
        identifier: identifier ?? this.identifier,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        lastOpenedMs: lastOpenedMs ?? this.lastOpenedMs,
        modifiedMs: modifiedMs ?? this.modifiedMs,
        sheetCount: sheetCount ?? this.sheetCount,
        isFavorite: isFavorite ?? this.isFavorite,
      );
}

/// Immutable parsed XLSX workbook ready for read-only rendering.
@immutable
class WorkbookModel {
  final String fileName;
  final String? filePath;
  final String? identifier;
  final int sizeBytes;
  final List<WorksheetModel> worksheets;

  const WorkbookModel({
    required this.fileName,
    this.filePath,
    this.identifier,
    required this.sizeBytes,
    required this.worksheets,
  });

  bool get isEmpty => worksheets.isEmpty;

  String get displayTitle {
    if (fileName.toLowerCase().endsWith('.xlsx')) {
      return fileName.substring(0, fileName.length - 5);
    }
    return fileName;
  }
}
