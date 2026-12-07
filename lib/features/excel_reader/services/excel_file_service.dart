import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../excel_reader_constants.dart';
import '../models/workbook_model.dart';
import 'excel_folder_service.dart';

/// Categories of user-facing file-access and validation failures.
enum ExcelReaderErrorKind {
  unsupportedExtension,
  legacyXlsFormat,
  csvNotSupported,
  emptyFile,
  invalidOrCorrupted,
  encryptedWorkbook,
  missingOrInaccessible,
  emptyWorkbook,
  unexpected,
}

/// Domain exception carrying a safe, human-readable error message.
class ExcelReaderException implements Exception {
  final ExcelReaderErrorKind kind;
  final String userMessage;

  const ExcelReaderException(this.kind, this.userMessage);

  @override
  String toString() => userMessage;
}

/// Raw file payload loaded from device storage or the system document picker.
class PickedExcelSource {
  final String fileName;
  final String? filePath;
  final String? identifier;
  final int sizeBytes;
  final Uint8List bytes;
  final bool canReopen;

  const PickedExcelSource({
    required this.fileName,
    this.filePath,
    this.identifier,
    required this.sizeBytes,
    required this.bytes,
    this.canReopen = true,
  });
}

/// Handles file selection and local file-system access without requesting
/// unrestricted storage permissions.
class ExcelFileService {
  final ExcelFolderService _folderService;

  const ExcelFileService({
    ExcelFolderService folderService = const ExcelFolderService(),
  }) : _folderService = folderService;

  /// Opens the platform document picker filtered for `.xlsx` files.
  /// Returns `null` when the user cancels selection.
  Future<PickedExcelSource?> pickXlsxFile() async {
    if (_folderService.isAndroid) {
      Map<String, dynamic>? selection;
      try {
        selection = await _folderService.pickXlsxFile();
      } catch (_) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'Unable to open the Android document picker. Please try again.',
        );
      }
      if (selection == null) return null;
      final uri = selection['uri'] as String?;
      if (uri == null || uri.isEmpty) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'The selected document did not provide a readable location.',
        );
      }
      return _readContentDocument(
        uri,
        expectedName: selection['name'] as String?,
        identifier: selection['canonicalPath'] as String? ?? uri,
        canReopen: selection['canReopen'] == true,
      );
    }

    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [kExcelSupportedExtension],
        allowMultiple: false,
        withData: false,
      );
    } catch (_) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Unable to open the file picker. Please try again.',
      );
    }

    if (result == null || result.files.isEmpty) {
      return null;
    }

    final picked = result.files.single;
    final fileName = picked.name.trim().isNotEmpty
        ? picked.name.trim()
        : _fileNameFromPath(picked.path);

    validateFileName(fileName);

    Uint8List? bytes = picked.bytes;
    if (bytes == null && picked.path != null && picked.path!.isNotEmpty) {
      bytes = await _readBytesFromFile(picked.path!);
    } else if (bytes == null && picked.readStream != null) {
      bytes = await _collectStream(picked.readStream!);
    }

    if (bytes == null) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Could not read the selected file. Check that it is available offline and try again.',
      );
    }

    validateRawBytes(bytes);

    return PickedExcelSource(
      fileName: fileName,
      filePath: picked.path,
      identifier: picked.identifier,
      sizeBytes: bytes.length,
      bytes: bytes,
    );
  }

  Future<String> renameWorkbook(
      RecentExcelFile workbook, String newName) async {
    final source = workbook.filePath;
    if (source == null || source.isEmpty)
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This workbook has no writable file reference. Select it from an accessible folder and try again.',
      );
    if (source.startsWith('content://')) {
      try {
        final renamed = await _folderService.renameDocument(source, newName);
        if (renamed.isEmpty)
          throw StateError('Provider returned no renamed URI.');
        return renamed;
      } catch (_) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'This storage provider does not allow this workbook to be renamed, or access was revoked.',
        );
      }
    }
    final parsed = Uri.tryParse(source);
    final path = parsed?.scheme == 'file' ? parsed!.toFilePath() : source;
    final oldFile = File(path);
    final target = File('${oldFile.parent.path}/$newName');
    try {
      if (!await oldFile.exists())
        throw const FileSystemException('Missing file');
      if (target.path != oldFile.path && await target.exists()) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.unexpected,
          'A workbook with that name already exists in this folder.',
        );
      }
      return (await oldFile.rename(target.path)).path;
    } on ExcelReaderException {
      rethrow;
    } on FileSystemException {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Could not rename this workbook. Check that StudyFlow still has write access.',
      );
    }
  }

  Future<void> deleteWorkbook(RecentExcelFile workbook) async {
    final source = workbook.filePath;
    if (source == null || source.isEmpty)
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This workbook has no accessible file reference.',
      );
    if (source.startsWith('content://')) {
      try {
        final deleted = await _folderService.deleteDocument(source);
        if (!deleted) throw StateError('Provider did not delete the workbook.');
        return;
      } catch (_) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'This storage provider does not allow this workbook to be deleted, or access was revoked.',
        );
      }
    }
    final parsed = Uri.tryParse(source);
    final path = parsed?.scheme == 'file' ? parsed!.toFilePath() : source;
    try {
      await File(path).delete();
    } on FileSystemException {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Could not delete this workbook. Check that StudyFlow still has write access.',
      );
    }
  }

  Future<void> shareWorkbook(RecentExcelFile workbook) async {
    final source = workbook.filePath;
    if (source == null || source.isEmpty)
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This workbook has no accessible file reference.',
      );
    if (source.startsWith('content://') && _folderService.isAndroid) {
      try {
        final shared =
            await _folderService.shareDocument(source, workbook.fileName);
        if (!shared) throw StateError('Native share action did not start.');
        return;
      } catch (_) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'Could not share this workbook. The storage provider may have revoked access.',
        );
      }
    }
    final parsed = Uri.tryParse(source);
    final path = parsed?.scheme == 'file' ? parsed!.toFilePath() : source;
    if (!await File(path).exists())
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This workbook is no longer available.',
      );
    await Share.shareXFiles([XFile(path, name: workbook.fileName)]);
  }

  /// Loads and validates a previously referenced local spreadsheet path.
  Future<PickedExcelSource> readFromPath(
    String filePath, {
    String? fileName,
    String? identifier,
  }) async {
    final trimmed = filePath.trim();
    if (trimmed.isEmpty) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This file reference is no longer valid. Please select the file again.',
      );
    }

    if (trimmed.startsWith('content://')) {
      return _readContentDocument(
        trimmed,
        expectedName: fileName,
        identifier: identifier ?? trimmed,
      );
    }

    final parsed = Uri.tryParse(trimmed);
    final resolvedPath =
        parsed?.scheme == 'file' ? parsed!.toFilePath() : trimmed;

    final resolvedName = (fileName != null && fileName.trim().isNotEmpty)
        ? fileName.trim()
        : _fileNameFromPath(resolvedPath);

    validateFileName(resolvedName);

    final bytes = await _readBytesFromFile(resolvedPath);
    validateRawBytes(bytes);

    return PickedExcelSource(
      fileName: resolvedName,
      filePath: resolvedPath,
      identifier: identifier,
      sizeBytes: bytes.length,
      bytes: bytes,
    );
  }

  Future<PickedExcelSource> readIncomingDocument({
    required String uri,
    required String fileName,
    required String identifier,
    required bool canReopen,
  }) async {
    if (uri.startsWith('content://')) {
      return _readContentDocument(
        uri,
        expectedName: fileName,
        identifier: identifier,
        canReopen: canReopen,
      );
    }
    final parsed = Uri.tryParse(uri);
    if (parsed?.scheme == 'file') {
      final source = await readFromPath(
        parsed!.toFilePath(),
        fileName: fileName,
        identifier: identifier,
      );
      return PickedExcelSource(
        fileName: source.fileName,
        filePath: source.filePath,
        identifier: source.identifier,
        sizeBytes: source.sizeBytes,
        bytes: source.bytes,
        canReopen: canReopen,
      );
    }
    throw const ExcelReaderException(
      ExcelReaderErrorKind.missingOrInaccessible,
      'The incoming workbook URI is unsupported or unavailable.',
    );
  }

  Future<PickedExcelSource> _readContentDocument(
    String uri, {
    String? expectedName,
    String? identifier,
    bool canReopen = true,
  }) async {
    try {
      final document = await _folderService.readDocument(uri);
      final documentName = document['name'] as String?;
      var resolvedName = documentName?.trim().isNotEmpty == true
          ? documentName!.trim()
          : expectedName?.trim().isNotEmpty == true
              ? expectedName!.trim()
              : _fileNameFromPath(Uri.tryParse(uri)?.path);
      final hasExtension = RegExp(r'\.[^./\\]+$').hasMatch(resolvedName);
      if (!hasExtension) resolvedName = 'Spreadsheet.xlsx';
      validateFileName(resolvedName);
      final raw = document['bytes'];
      final bytes = raw is Uint8List
          ? raw
          : raw is List
              ? Uint8List.fromList(raw.cast<int>())
              : null;
      if (bytes == null) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'Could not read the selected document. Check that it is available offline and try again.',
        );
      }
      validateRawBytes(bytes);
      return PickedExcelSource(
        fileName: resolvedName,
        filePath: uri,
        identifier: (document['canonicalPath'] as String?) ?? identifier ?? uri,
        sizeBytes: bytes.length,
        bytes: bytes,
        canReopen: canReopen,
      );
    } on ExcelReaderException {
      rethrow;
    } catch (_) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Unable to access this document. Its provider may have revoked access or the file may have moved.',
      );
    }
  }

  /// Validates that [fileName] has the supported `.xlsx` extension.
  void validateFileName(String fileName) {
    final lower = fileName.trim().toLowerCase();
    if (lower.endsWith('.$kExcelSupportedExtension')) {
      return;
    }
    if (lower.endsWith('.xls')) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.legacyXlsFormat,
        'Legacy .xls spreadsheets are not supported in Excel Reader 1.0. Please open a .xlsx file.',
      );
    }
    if (lower.endsWith('.csv')) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.csvNotSupported,
        'CSV files are not supported in Excel Reader 1.0. Please open a .xlsx file.',
      );
    }
    throw const ExcelReaderException(
      ExcelReaderErrorKind.unsupportedExtension,
      'Unsupported file format. Please choose a .xlsx spreadsheet.',
    );
  }

  /// Performs magic-byte and emptiness checks before archive decoding so
  /// renamed or truncated files fail fast with an accurate message.
  void validateRawBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.emptyFile,
        'This file is empty and contains no spreadsheet data.',
      );
    }
    if (bytes.length < 4) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'This file is not a valid .xlsx workbook.',
      );
    }
    // Legacy OLE2 compound binary header (e.g., .xls or encrypted binary file).
    if (bytes[0] == 0xD0 &&
        bytes[1] == 0xCF &&
        bytes[2] == 0x11 &&
        bytes[3] == 0xE0) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.legacyXlsFormat,
        'This appears to be a legacy .xls or encrypted binary file. Excel Reader 1.0 supports unencrypted .xlsx files only.',
      );
    }
    // Standard ZIP local file header ("PK\x03\x04") or empty/spanned ZIP ("PK").
    if (bytes[0] != 0x50 || bytes[1] != 0x4B) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.invalidOrCorrupted,
        'This file is not a valid .xlsx workbook.',
      );
    }
  }

  Future<Uint8List> _readBytesFromFile(String path) async {
    final file = File(path);
    try {
      if (!await file.exists()) {
        throw const ExcelReaderException(
          ExcelReaderErrorKind.missingOrInaccessible,
          'This file could not be found. It may have been moved, deleted, or access was revoked.',
        );
      }
      return await file.readAsBytes();
    } on ExcelReaderException {
      rethrow;
    } on FileSystemException {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Unable to access this file. Check permissions or pick the file again.',
      );
    } catch (_) {
      throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'Could not read the selected file.',
      );
    }
  }

  Future<Uint8List> _collectStream(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  String _fileNameFromPath(String? path) {
    if (path == null || path.isEmpty) return 'Spreadsheet.xlsx';
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    return parts.isEmpty || parts.last.isEmpty
        ? 'Spreadsheet.xlsx'
        : parts.last;
  }
}
