import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';
import '../models/excel_folder_model.dart';
import '../services/excel_file_service.dart';
import '../services/excel_folder_service.dart';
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
  final ExcelFolderService _folderService;

  const ExcelRepository({
    ExcelFileService fileService = const ExcelFileService(),
    ExcelParserService parserService = const ExcelParserService(),
    ExcelFolderService folderService = const ExcelFolderService(),
  })  : _fileService = fileService,
        _parserService = parserService,
        _folderService = folderService;

  /// Restores Excel's own tree selections and checks their current SAF grants.
  Future<List<ExcelFolderModel>> loadSelectedFolders() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kExcelSelectedFoldersPrefKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final folders = <ExcelFolderModel>[];
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final folder = ExcelFolderModel.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (folder.uri.isEmpty) continue;
        var available = false;
        try {
          available = await _folderService.hasAccess(folder.uri);
        } catch (_) {}
        folders.add(folder.copyWith(available: available));
      }
      return folders;
    } catch (_) {
      return const [];
    }
  }

  Future<ExcelFolderModel?> pickExcelFolder() async {
    final selected = await _folderService.pickFolder();
    if (selected == null) return null;
    final uri = selected['uri'] as String?;
    if (uri == null || uri.isEmpty) {
      throw const FormatException('The selected folder has no URI.');
    }
    final name = (selected['name'] as String?)?.trim();
    await saveSelectedFolder(
      uri: uri,
      name: name == null || name.isEmpty ? 'Selected folder' : name,
    );
    return ExcelFolderModel(
      uri: uri,
      name: name == null || name.isEmpty ? 'Selected folder' : name,
      available: true,
    );
  }

  /// Saves a selected SAF tree without touching PDF Reader's folder settings.
  Future<void> saveSelectedFolder({
    required String uri,
    required String name,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await _readSavedExcelFolders(prefs);
    final folder = ExcelFolderModel(uri: uri, name: name, available: true);
    final next = [folder, ...current.where((item) => item.uri != uri)];
    await prefs.setString(
      kExcelSelectedFoldersPrefKey,
      jsonEncode(next.map((item) => item.toJson()).toList()),
    );
  }

  Future<void> removeSelectedFolder(String uri) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await _readSavedExcelFolders(prefs);
    final next = current.where((item) => item.uri != uri).toList();
    await prefs.setString(
      kExcelSelectedFoldersPrefKey,
      jsonEncode(next.map((item) => item.toJson()).toList()),
    );
    try {
      await _folderService.releaseAccess(uri);
    } catch (_) {
      // A missing platform grant must not prevent removing the local reference.
    }
  }

  /// Finds XLSX files visible through MediaStore and Excel's saved SAF trees.
  /// Storage outside those Android APIs is intentionally not walked directly.
  Future<List<RecentExcelFile>> discoverWorkbooks() async {
    if (!_folderService.isAndroid) return const [];
    final rows = <Map<String, dynamic>>[];
    var sourceSucceeded = false;
    try {
      rows.addAll(await _folderService.scanSharedXlsx());
      sourceSucceeded = true;
    } catch (_) {
      // Selected SAF folders may still be available if MediaStore is restricted.
    }
    try {
      final selected = await loadSelectedFolders();
      rows.addAll(await _folderService.scanSelectedXlsx([
        for (final folder in selected)
          if (folder.available) folder.uri,
      ]));
      sourceSucceeded = true;
    } catch (_) {
      // Preserve the MediaStore results when a document provider is unavailable.
    }
    if (!sourceSucceeded) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Could not search shared storage or the selected Excel folders.',
      );
    }

    final unique = <String, RecentExcelFile>{};
    for (final row in rows) {
      final uri = row['uri'] as String?;
      final fileName = (row['name'] as String?)?.trim() ?? '';
      if (uri == null ||
          uri.isEmpty ||
          !fileName.toLowerCase().endsWith('.xlsx')) {
        continue;
      }
      final canonicalPath = (row['canonicalPath'] as String?)?.trim();
      final key = canonicalPath?.isNotEmpty == true ? canonicalPath! : uri;
      unique.putIfAbsent(
        key,
        () => RecentExcelFile(
          id: key,
          fileName: fileName,
          filePath: uri,
          identifier: key,
          sizeBytes: (row['size'] as num?)?.toInt() ?? 0,
          lastOpenedMs: 0,
          modifiedMs: (row['modified'] as num?)?.toInt() ?? 0,
        ),
      );
    }
    final favorites = await loadFavoriteIds();
    return unique.values
        .map((item) => item.copyWith(
            isFavorite: favorites.contains(item.id) ||
                (item.identifier != null &&
                    favorites.contains(item.identifier)) ||
                (item.filePath != null && favorites.contains(item.filePath))))
        .toList()
      ..sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
  }

  Future<Set<String>> loadFavoriteIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(kExcelFavoritesPrefKey) ?? const <String>[])
          .toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> setFavorite(RecentExcelFile file, bool favorite) async {
    final prefs = await SharedPreferences.getInstance();
    final ids =
        (prefs.getStringList(kExcelFavoritesPrefKey) ?? <String>[]).toSet();
    final keys = <String>{
      file.id,
      if (file.identifier != null) file.identifier!,
      if (file.filePath != null) file.filePath!,
    };
    if (favorite) {
      ids.addAll(keys);
    } else {
      ids.removeAll(keys);
    }
    await prefs.setStringList(kExcelFavoritesPrefKey, ids.toList());
    final recents = await loadRecentFiles();
    if (recents.any((item) => item.id == file.id)) {
      final updated = recents
          .map((item) =>
              item.id == file.id ? item.copyWith(isFavorite: favorite) : item)
          .toList();
      await prefs.setString(kExcelRecentFilesPrefKey,
          jsonEncode(updated.map((item) => item.toJson()).toList()));
    }
  }

  Future<void> removeWorkbookReferences(RecentExcelFile file) async {
    await removeRecentFile(file.id);
    final ids = await loadFavoriteIds();
    ids.remove(file.id);
    if (file.identifier != null) ids.remove(file.identifier);
    if (file.filePath != null) ids.remove(file.filePath);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(kExcelFavoritesPrefKey, ids.toList());
  }

  Future<void> updateRenamedWorkbook(
    RecentExcelFile previous, {
    required String name,
    required String uri,
  }) async {
    final nextId = uri;
    final renamed = previous.copyWith(
      id: nextId,
      fileName: name,
      filePath: uri,
      identifier: uri,
    );
    final prefs = await SharedPreferences.getInstance();
    final recents = await loadRecentFiles();
    if (recents.any((item) => item.id == previous.id)) {
      final next = [
        renamed,
        ...recents.where((item) => item.id != previous.id)
      ];
      await prefs.setString(kExcelRecentFilesPrefKey,
          jsonEncode(next.map((item) => item.toJson()).toList()));
    }
    final favorites = await loadFavoriteIds();
    var wasFavorite = false;
    for (final key in {
      previous.id,
      if (previous.identifier != null) previous.identifier!,
      if (previous.filePath != null) previous.filePath!,
    }) {
      wasFavorite = favorites.remove(key) || wasFavorite;
    }
    if (wasFavorite) favorites.addAll({renamed.id, renamed.identifier!, uri});
    await prefs.setStringList(kExcelFavoritesPrefKey, favorites.toList());
  }

  Future<String> renameWorkbook(RecentExcelFile file, String newName) async =>
      _fileService.renameWorkbook(file, newName);

  Future<void> deleteWorkbook(RecentExcelFile file) async {
    await _fileService.deleteWorkbook(file);
    await removeWorkbookReferences(file);
  }

  Future<void> shareWorkbook(RecentExcelFile file) =>
      _fileService.shareWorkbook(file);

  Future<List<ExcelFolderModel>> _readSavedExcelFolders(
    SharedPreferences prefs,
  ) async {
    try {
      final raw = prefs.getString(kExcelSelectedFoldersPrefKey);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final item in decoded)
          if (item is Map)
            ExcelFolderModel.fromJson(Map<String, dynamic>.from(item)),
      ];
    } catch (_) {
      return [];
    }
  }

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

    if (picked.canReopen) await recordRecentWorkbook(workbook);
    return workbook;
  }

  /// Opens an external Android document reference and saves it as recent only
  /// when the sender/provider allowed a reopenable reference to be retained.
  Future<WorkbookModel> openIncomingWorkbook({
    required String uri,
    required String fileName,
    required String identifier,
    required bool canReopen,
  }) async {
    final source = await _fileService.readIncomingDocument(
      uri: uri,
      fileName: fileName,
      identifier: identifier,
      canReopen: canReopen,
    );
    final workbook = await _parserService.parseWorkbook(
      source.bytes,
      fileName: source.fileName,
      filePath: source.filePath,
      identifier: source.identifier,
    );
    if (source.canReopen) await recordRecentWorkbook(workbook);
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

    await recordRecentWorkbook(workbook, sourceMetadata: recent);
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
      final favorites = await loadFavoriteIds();
      return items
          .map((item) => item.copyWith(
                isFavorite: item.isFavorite ||
                    favorites.contains(item.id) ||
                    (item.identifier != null &&
                        favorites.contains(item.identifier)) ||
                    (item.filePath != null &&
                        favorites.contains(item.filePath)),
              ))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Records or updates lightweight metadata for [workbook] in recent files.
  Future<void> recordRecentWorkbook(
    WorkbookModel workbook, {
    RecentExcelFile? sourceMetadata,
  }) async {
    final id = _identityFor(
      fileName: workbook.fileName,
      filePath: workbook.filePath,
      identifier: workbook.identifier,
    );
    final priorEntries = await loadRecentFiles();
    RecentExcelFile? previous;
    for (final item in priorEntries) {
      if (item.id == id) {
        previous = item;
        break;
      }
    }
    final favorites = await loadFavoriteIds();
    final entry = RecentExcelFile(
      id: id,
      fileName: workbook.fileName,
      filePath: workbook.filePath,
      identifier: workbook.identifier,
      sizeBytes: workbook.sizeBytes,
      lastOpenedMs: DateTime.now().millisecondsSinceEpoch,
      sheetCount: workbook.worksheets.length,
      modifiedMs: sourceMetadata?.modifiedMs ?? previous?.modifiedMs ?? 0,
      isFavorite: favorites.contains(id) ||
          (workbook.identifier != null &&
              favorites.contains(workbook.identifier)),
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
