import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/features/excel_reader/excel_reader_constants.dart';
import 'package:study_flow/features/excel_reader/models/workbook_model.dart';
import 'package:study_flow/features/excel_reader/repositories/excel_repository.dart';
import 'package:study_flow/features/excel_reader/services/excel_file_service.dart';
import 'package:study_flow/features/excel_reader/services/excel_folder_service.dart';

import 'excel_reader_parser_test.dart' show buildSyntheticXlsx;

class _FakeExcelFolderService extends ExcelFolderService {
  Map<String, dynamic>? selection;
  Object? readFailure;
  Map<String, dynamic> document = {};
  List<Map<String, dynamic>> sharedFiles = [];
  List<Map<String, dynamic>> folderFiles = [];
  List<String> scannedFolderUris = [];

  @override
  bool get isAndroid => true;

  @override
  Future<Map<String, dynamic>?> pickXlsxFile() async => selection;

  @override
  Future<Map<String, dynamic>> readDocument(String uri) async {
    if (readFailure != null) throw readFailure!;
    return document;
  }

  @override
  Future<bool> hasAccess(String uri) async => true;

  @override
  Future<List<Map<String, dynamic>>> scanSharedXlsx() async => sharedFiles;

  @override
  Future<List<Map<String, dynamic>>> scanSelectedXlsx(List<String> uris) async {
    scannedFolderUris = uris;
    return folderFiles;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final validZipHeader = Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0, 0]);

  test('Android document picker handles cancellation and content URIs',
      () async {
    final platform = _FakeExcelFolderService();
    final service = ExcelFileService(folderService: platform);

    expect(await service.pickXlsxFile(), isNull);

    platform.selection = {
      'uri': 'content://documents/term-plan',
      'name': 'term-plan.xlsx',
      'canonicalPath': '/storage/emulated/0/Documents/term-plan.xlsx',
    };
    platform.document = {
      'uri': 'content://documents/term-plan',
      'name': 'term-plan.xlsx',
      'mimeType': 'application/octet-stream',
      'canonicalPath': '/storage/emulated/0/Documents/term-plan.xlsx',
      'bytes': validZipHeader,
    };

    final selected = await service.pickXlsxFile();
    expect(selected?.fileName, 'term-plan.xlsx');
    expect(selected?.filePath, 'content://documents/term-plan');
    expect(
        selected?.identifier, '/storage/emulated/0/Documents/term-plan.xlsx');
    final reopened = await service.readFromPath(
      selected!.filePath!,
      fileName: selected.fileName,
      identifier: selected.identifier,
    );
    expect(reopened.bytes, validZipHeader);
  });

  test('file validation rejects unsupported names and bad workbook bytes',
      () async {
    final platform = _FakeExcelFolderService()
      ..selection = {
        'uri': 'content://documents/book',
        'name': 'book.pdf',
      }
      ..document = {'name': 'book.pdf', 'bytes': validZipHeader};
    final service = ExcelFileService(folderService: platform);

    await expectLater(
      service.pickXlsxFile(),
      throwsA(isA<ExcelReaderException>().having(
        (error) => error.kind,
        'kind',
        ExcelReaderErrorKind.unsupportedExtension,
      )),
    );

    platform.selection = {
      'uri': 'content://documents/book',
      'name': 'book.xlsx'
    };
    platform.document = {
      'name': 'book.xlsx',
      'bytes': Uint8List.fromList([1, 2, 3, 4])
    };
    await expectLater(
      service.pickXlsxFile(),
      throwsA(isA<ExcelReaderException>().having(
        (error) => error.kind,
        'kind',
        ExcelReaderErrorKind.invalidOrCorrupted,
      )),
    );
  });

  test('filesystem rename and delete operate on the actual workbook file',
      () async {
    final directory = await Directory.systemTemp.createTemp('studyflow-excel-');
    addTearDown(() => directory.delete(recursive: true));
    final original = File('${directory.path}/Original.xlsx');
    await original.writeAsString('workbook payload');
    final reference = RecentExcelFile(
      id: original.path,
      fileName: 'Original.xlsx',
      filePath: original.path,
      lastOpenedMs: 1,
    );
    const service = ExcelFileService();

    final renamedPath = await service.renameWorkbook(reference, 'Renamed.xlsx');
    final renamed = File(renamedPath);
    expect(await original.exists(), isFalse);
    expect(await renamed.readAsString(), 'workbook payload');

    await service.deleteWorkbook(reference.copyWith(
      id: renamedPath,
      fileName: 'Renamed.xlsx',
      filePath: renamedPath,
    ));
    expect(await renamed.exists(), isFalse);
  });

  test('filesystem rename refuses to overwrite another workbook', () async {
    final directory = await Directory.systemTemp.createTemp('studyflow-excel-');
    addTearDown(() => directory.delete(recursive: true));
    final original = File('${directory.path}/Original.xlsx');
    final existing = File('${directory.path}/Existing.xlsx');
    await original.writeAsString('original payload');
    await existing.writeAsString('existing payload');
    final reference = RecentExcelFile(
      id: original.path,
      fileName: 'Original.xlsx',
      filePath: original.path,
      lastOpenedMs: 1,
    );

    await expectLater(
      const ExcelFileService().renameWorkbook(reference, 'Existing.xlsx'),
      throwsA(isA<ExcelReaderException>()),
    );
    expect(await original.readAsString(), 'original payload');
    expect(await existing.readAsString(), 'existing payload');
  });

  test('revoked content document access produces an actionable file error',
      () async {
    final platform = _FakeExcelFolderService()
      ..selection = {
        'uri': 'content://documents/offline',
        'name': 'offline.xlsx'
      }
      ..readFailure = PlatformException(code: 'permission_denied');
    final service = ExcelFileService(folderService: platform);

    await expectLater(
      service.pickXlsxFile(),
      throwsA(isA<ExcelReaderException>().having(
        (error) => error.kind,
        'kind',
        ExcelReaderErrorKind.missingOrInaccessible,
      )),
    );
  });

  test('discovery merges shared and nested folder results without duplicates',
      () async {
    SharedPreferences.setMockInitialValues({
      kExcelSelectedFoldersPrefKey:
          '[{"uri":"content://tree/docs","name":"Documents"}]',
    });
    final platform = _FakeExcelFolderService()
      ..sharedFiles = [
        {
          'uri': 'content://media/12',
          'canonicalPath': '/storage/emulated/0/Documents/plan.xlsx',
          'name': 'plan.xlsx',
          'size': 2048,
          'modified': 2000,
        },
        {'uri': 'content://media/13', 'name': 'notes.xls'},
      ]
      ..folderFiles = [
        {
          'uri': 'content://tree/docs/nested/plan',
          'canonicalPath': '/storage/emulated/0/Documents/plan.xlsx',
          'name': 'plan.xlsx',
          'size': 2048,
          'modified': 2000,
        },
        {
          'uri': 'content://tree/docs/nested/budget',
          'name': 'budget.xlsx',
          'size': 0,
          'modified': 1000,
        },
      ];
    final repository = ExcelRepository(folderService: platform);

    final discovered = await repository.discoverWorkbooks();
    expect(
        discovered.map((file) => file.fileName), ['plan.xlsx', 'budget.xlsx']);
    expect(platform.scannedFolderUris, ['content://tree/docs']);
    expect(discovered.first.sizeBytes, 2048);
    expect(discovered.first.modifiedMs, 2000);
  });

  test(
      'incoming content documents parse directly and persist only retained grants',
      () async {
    final bytes = buildSyntheticXlsx(
      sheets: [
        (
          name: 'Incoming',
          sheetXml:
              '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>',
        ),
      ],
    );
    final platform = _FakeExcelFolderService()
      ..document = {
        'name': 'from-chat.xlsx',
        'canonicalPath': null,
        'bytes': bytes,
      };
    final repository = ExcelRepository(
      fileService: ExcelFileService(folderService: platform),
      folderService: platform,
    );
    SharedPreferences.setMockInitialValues({});

    final reopened = await repository.openIncomingWorkbook(
      uri: 'content://sender/attachment/1',
      fileName: 'from-chat.xlsx',
      identifier: 'content://sender/attachment/1',
      canReopen: true,
    );
    expect(reopened.worksheets.single.name, 'Incoming');
    expect((await repository.loadRecentFiles()).single.filePath,
        'content://sender/attachment/1');

    SharedPreferences.setMockInitialValues({});
    final temporaryOnly = await repository.openIncomingWorkbook(
      uri: 'content://sender/attachment/2',
      fileName: 'temporary.xlsx',
      identifier: 'content://sender/attachment/2',
      canReopen: false,
    );
    expect(temporaryOnly.worksheets.single.name, 'Incoming');
    expect(await repository.loadRecentFiles(), isEmpty);
  });
}
