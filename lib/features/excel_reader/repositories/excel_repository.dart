import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';
import '../services/excel_file_service.dart';
import '../services/excel_parser_service.dart';

/// Persisted viewer preferences scoped solely to the Excel Reader module.
class ExcelViewerPreferences {
  final bool keepScreenOn;
  final bool showGridlines;
  final bool wrapText;

  const ExcelViewerPreferences({
    this.keepScreenOn = false,
    this.showGridlines = true,
    this.wrapText = false,
  });

  ExcelViewerPreferences copyWith({
    bool? keepScreenOn,
    bool? showGridlines,
    bool? wrapText,
  }) =>
      ExcelViewerPreferences(
        keepScreenOn: keepScreenOn ?? this.keepScreenOn,
        showGridlines: showGridlines ?? this.showGridlines,
        wrapText: wrapText ?? this.wrapText,
      );
}

/// Coordinates file access, XLSX parsing, recent-file metadata, and
/// Excel-specific viewer preferences without altering StudyFlow's global Store.
class ExcelRepository {
  final ExcelFileService _fileService;
  final ExcelParserService _parserService;

  const ExcelRepository({
    ExcelFileService fileService = const ExcelFileService(),
    ExcelParserService parserService = const ExcelParserService(),
  })  : _fileService = fileService,
        _parserService = parserService;

  /// Picks an `.xlsx` file from device storage, validates and parses it
  /// locally, and records its lightweight metadata in recent files.
  /// Returns `null` when the user cancels selection.
  Future<WorkbookModel?> pickAndOpenWorkbook() async {
    final picked = await _fileService.pickXlsxFile();
    if (picked == null) return null;

    final workbook = await _parserService.parseWorkbook(
      picked.bytes,
      fileName: picked.fileName,
      filePath: picked.filePath,
      identifier: picked.identifier,
    );

    await recordRecentWorkbook(workbook);
    return workbook;
  }

  /// Opens and parses a workbook from a local file path or recent entry.
  Future<WorkbookModel> openFromRecent(RecentExcelFile recent) async {
    final path = recent.filePath;
    if (path == null || path.isEmpty) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This recent spreadsheet reference can no longer be reopened directly. Please select the file again using Open Excel File.',
      );
    }

    final source = await _fileService.readFromPath(
      path,
      fileName: recent.fileName,
      identifier: recent.identifier,
    );

    final workbook = await _parserService.parseWorkbook(
      source.bytes,
      fileName: source.fileName,
      filePath: source.filePath,
      identifier: source.identifier,
    );

    await recordRecentWorkbook(workbook);
    return workbook;
  }

  /// Loads persisted recent spreadsheet metadata (never full workbook data).
  Future<List<RecentExcelFile>> loadRecentFiles() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kExcelRecentFilesPrefKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final items = <RecentExcelFile>[];
      for (final entry in decoded) {
        if (entry is Map) {
          items.add(
            RecentExcelFile.fromJson(Map<String, dynamic>.from(entry)),
          );
        }
      }
      items.sort((a, b) => b.lastOpenedMs.compareTo(a.lastOpenedMs));
      return items;
    } catch (_) {
      return const [];
    }
  }

  /// Records or updates lightweight metadata for [workbook] in recent files.
  Future<void> recordRecentWorkbook(WorkbookModel workbook) async {
    final id = _identityFor(
      fileName: workbook.fileName,
      filePath: workbook.filePath,
      identifier: workbook.identifier,
    );
    final entry = RecentExcelFile(
      id: id,
      fileName: workbook.fileName,
      filePath: workbook.filePath,
      identifier: workbook.identifier,
      sizeBytes: workbook.sizeBytes,
      lastOpenedMs: DateTime.now().millisecondsSinceEpoch,
      sheetCount: workbook.worksheets.length,
    );

    try {
      final prefs = await SharedPreferences.getInstance();
      final current = await loadRecentFiles();
      final next = <RecentExcelFile>[
        entry,
        ...current
            .where((item) => item.id != id && item.filePath != entry.filePath),
      ];
      if (next.length > kExcelMaxRecentFiles) {
        next.removeRange(kExcelMaxRecentFiles, next.length);
      }
      await prefs.setString(
        kExcelRecentFilesPrefKey,
        jsonEncode(next.map((item) => item.toJson()).toList()),
      );
    } catch (_) {
      // Metadata persistence failure must not block viewing a parsed workbook.
    }
  }

  /// Removes a single entry from the recent spreadsheet list.
  Future<void> removeRecentFile(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = await loadRecentFiles();
      final next = current.where((item) => item.id != id).toList();
      await prefs.setString(
        kExcelRecentFilesPrefKey,
        jsonEncode(next.map((item) => item.toJson()).toList()),
      );
    } catch (_) {}
  }

  /// Checks whether a recent entry's file path still exists locally.
  Future<bool> isRecentAccessible(RecentExcelFile recent) async {
    final path = recent.filePath;
    if (path == null || path.isEmpty) return false;
    try {
      return await File(path).exists();
    } catch (_) {
      return false;
    }
  }

  Future<ExcelViewerPreferences> loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return ExcelViewerPreferences(
        keepScreenOn: prefs.getBool(kExcelKeepScreenOnPrefKey) ?? false,
        showGridlines: prefs.getBool(kExcelShowGridlinesPrefKey) ?? true,
        wrapText: prefs.getBool(kExcelWrapTextPrefKey) ?? false,
      );
    } catch (_) {
      return const ExcelViewerPreferences();
    }
  }

  Future<void> savePreferences(ExcelViewerPreferences value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kExcelKeepScreenOnPrefKey, value.keepScreenOn);
      await prefs.setBool(kExcelShowGridlinesPrefKey, value.showGridlines);
      await prefs.setBool(kExcelWrapTextPrefKey, value.wrapText);
    } catch (_) {}
  }

  String _identityFor({
    required String fileName,
    String? filePath,
    String? identifier,
  }) {
    if (identifier != null && identifier.isNotEmpty) return identifier;
    if (filePath != null && filePath.isNotEmpty) return filePath;
    return fileName;
  }
}
