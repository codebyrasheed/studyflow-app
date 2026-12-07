import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/features/excel_reader/excel_reader_constants.dart';
import 'package:study_flow/features/excel_reader/models/spreadsheet_cell_model.dart';
import 'package:study_flow/features/excel_reader/models/workbook_model.dart';
import 'package:study_flow/features/excel_reader/models/worksheet_model.dart';
import 'package:study_flow/features/excel_reader/repositories/excel_repository.dart';
import 'package:study_flow/features/excel_reader/screens/excel_home_screen.dart';
import 'package:study_flow/features/excel_reader/screens/spreadsheet_viewer_screen.dart';
import 'package:study_flow/features/excel_reader/services/excel_file_service.dart';
import 'package:study_flow/features/excel_reader/services/excel_parser_service.dart';
import 'package:study_flow/main.dart' as app;

import 'excel_reader_parser_test.dart';

class _StubExcelRepository extends ExcelRepository {
  final Future<WorkbookModel?> Function()? onPick;
  final Future<WorkbookModel> Function(RecentExcelFile file)? onOpenRecent;
  final Future<List<RecentExcelFile>> Function()? onDiscover;

  const _StubExcelRepository({
    this.onPick,
    this.onOpenRecent,
    this.onDiscover,
  });

  @override
  Future<WorkbookModel?> pickAndOpenWorkbook() {
    if (onPick != null) return onPick!();
    return super.pickAndOpenWorkbook();
  }

  @override
  Future<WorkbookModel> openFromRecent(RecentExcelFile recent) {
    if (onOpenRecent != null) return onOpenRecent!(recent);
    return super.openFromRecent(recent);
  }

  @override
  Future<List<RecentExcelFile>> discoverWorkbooks() {
    if (onDiscover != null) return onDiscover!();
    return super.discoverWorkbooks();
  }
}

WorkbookModel _sampleWorkbook() {
  return WorkbookModel(
    fileName: 'Campus_Grades.xlsx',
    filePath: '/tmp/Campus_Grades.xlsx',
    sizeBytes: 4096,
    worksheets: [
      WorksheetModel(
        name: 'Summary',
        rowCount: 25,
        columnCount: 12,
        columnWidths: List<double>.filled(12, 130.0),
        rowHeights: List<double>.filled(25, 38.0),
        rows: {
          0: {
            0: const SpreadsheetCellModel(
              row: 0,
              column: 0,
              type: SpreadsheetCellType.text,
              displayValue: 'Course',
              searchableText: 'course',
              style: SpreadsheetCellStyle(
                bold: true,
                fontSize: 13,
                backgroundColor: Color(0xFF107C41),
                textColor: Colors.white,
                horizontalAlign: SpreadsheetTextAlign.center,
                hasBorder: true,
              ),
            ),
            1: const SpreadsheetCellModel(
              row: 0,
              column: 1,
              type: SpreadsheetCellType.text,
              displayValue: 'Score',
              searchableText: 'score',
              style: SpreadsheetCellStyle(bold: true),
            ),
          },
          1: {
            0: const SpreadsheetCellModel(
              row: 1,
              column: 0,
              type: SpreadsheetCellType.text,
              displayValue: 'Algorithms',
              searchableText: 'algorithms',
            ),
            1: const SpreadsheetCellModel(
              row: 1,
              column: 1,
              type: SpreadsheetCellType.number,
              displayValue: '96',
              searchableText: '96',
              style: SpreadsheetCellStyle(
                horizontalAlign: SpreadsheetTextAlign.right,
              ),
            ),
          },
          18: {
            8: const SpreadsheetCellModel(
              row: 18,
              column: 8,
              type: SpreadsheetCellType.formulaCached,
              displayValue: 'Algorithms Lab',
              searchableText: 'algorithms lab',
              isFormulaResult: true,
            ),
          },
        },
      ),
      WorksheetModel(
        name: 'Attendance',
        rowCount: 4,
        columnCount: 3,
        columnWidths: List<double>.filled(3, 120.0),
        rowHeights: List<double>.filled(4, 38.0),
        rows: {
          0: {
            0: const SpreadsheetCellModel(
              row: 0,
              column: 0,
              type: SpreadsheetCellType.text,
              displayValue: 'Week 1',
              searchableText: 'week 1',
            ),
            1: const SpreadsheetCellModel(
              row: 0,
              column: 1,
              type: SpreadsheetCellType.boolean,
              displayValue: 'TRUE',
              searchableText: 'true',
            ),
          },
        },
      ),
      const WorksheetModel(
        name: 'BlankNotes',
        rowCount: 0,
        columnCount: 0,
        rows: {},
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Tools Hub exposes Excel Reader and opens ExcelHomeScreen',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    app.store.setToolsHubHorizontal(false);
    await tester.pumpWidget(
      MaterialApp(
        theme: app.buildTheme(Brightness.light),
        darkTheme: app.buildTheme(Brightness.dark),
        themeMode: ThemeMode.dark,
        home: const app.ToolsHubPage(),
      ),
    );
    await tester.pumpAndSettle();

    final excelTool = find.byKey(const ValueKey('tool_Excel Reader'));
    expect(excelTool, findsOneWidget);
    expect(find.byKey(const ValueKey('tool_PDF Reader')), findsOneWidget);

    await tester.ensureVisible(excelTool);
    await tester.pumpAndSettle();
    await tester.tap(excelTool);
    await tester.pumpAndSettle();

    expect(find.byType(ExcelHomeScreen), findsOneWidget);
    expect(find.text('Excel Reader'), findsOneWidget);
    expect(find.text('Open Excel File'), findsNothing);
    expect(find.text('All'), findsOneWidget);
    expect(find.text('Favourites'), findsOneWidget);
    expect(find.text('Recently Opened'), findsOneWidget);
    expect(find.byIcon(Icons.folder_open_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'ExcelHomeScreen handles recent files, search, empty state, and missing files',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = const ExcelRepository();
    await repository.recordRecentWorkbook(_sampleWorkbook());

    final repoWithStub = _StubExcelRepository(
      onPick: () async => null, // Simulate cancelled file picker.
      onOpenRecent: (file) => throw const ExcelReaderException(
        ExcelReaderErrorKind.missingOrInaccessible,
        'This file could not be found.',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: app.buildTheme(Brightness.light),
        home: ExcelHomeScreen(repository: repoWithStub),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Recently Opened'));
    await tester.pumpAndSettle();
    expect(find.text('Campus_Grades'), findsOneWidget);

    // Search recent spreadsheets.
    await tester.enterText(find.byType(TextField), 'missing_name');
    await tester.pumpAndSettle();
    expect(find.text('Campus_Grades'), findsNothing);
    expect(find.textContaining('No workbooks match'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('Campus_Grades'), findsOneWidget);

    // Missing file prompts user cleanly and allows removal.
    await tester.tap(find.text('Campus_Grades'));
    await tester.pumpAndSettle();
    expect(find.text('File unavailable'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();

    expect(find.text('Campus_Grades'), findsNothing);
    expect(find.textContaining('No workbooks have been opened yet'),
        findsOneWidget);

    // Verify SharedPreferences only held metadata, never cell data.
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(kExcelRecentFilesPrefKey) ?? '[]';
    expect(jsonDecode(stored), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'ExcelHomeScreen lists discovered files without duplicating recents',
      (tester) async {
    const duplicatePath = '/storage/emulated/0/Documents/duplicate.xlsx';
    SharedPreferences.setMockInitialValues({
      kExcelRecentFilesPrefKey: jsonEncode([
        RecentExcelFile(
          id: duplicatePath,
          fileName: 'duplicate.xlsx',
          filePath: 'content://media/1',
          identifier: duplicatePath,
          sizeBytes: 1024,
          lastOpenedMs: 1000,
          sheetCount: 2,
        ).toJson(),
      ]),
    });
    final repository = _StubExcelRepository(
      onDiscover: () async => [
        RecentExcelFile(
          id: duplicatePath,
          fileName: 'duplicate.xlsx',
          filePath: 'content://tree/duplicate',
          identifier: duplicatePath,
          sizeBytes: 1024,
          lastOpenedMs: 0,
        ),
        const RecentExcelFile(
          id: 'content://tree/draft',
          fileName: 'draft.xlsx',
          filePath: 'content://tree/draft',
          identifier: 'content://tree/draft',
          sizeBytes: 2048,
          lastOpenedMs: 0,
          modifiedMs: 2000,
        ),
      ],
    );
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: ExcelHomeScreen(repository: repository),
    ));
    await tester.pumpAndSettle();

    expect(find.text('duplicate'), findsOneWidget);
    expect(find.text('draft'), findsOneWidget);
    expect(find.textContaining('2 KB · Modified 1 Jan 1970'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'draft');
    await tester.pumpAndSettle();
    expect(find.text('duplicate'), findsNothing);
    expect(find.text('draft'), findsNWidgets(2));
  });

  testWidgets('favourites persist and sorting applies to discovered files',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = _StubExcelRepository(
      onDiscover: () async => const [
        RecentExcelFile(
          id: 'z.xlsx',
          fileName: 'zulu.xlsx',
          filePath: '/storage/zulu.xlsx',
          identifier: 'z.xlsx',
          sizeBytes: 20,
          lastOpenedMs: 0,
          modifiedMs: 200,
        ),
        RecentExcelFile(
          id: 'a.xlsx',
          fileName: 'Alpha.xlsx',
          filePath: '/storage/Alpha.xlsx',
          identifier: 'a.xlsx',
          sizeBytes: 100,
          lastOpenedMs: 0,
          modifiedMs: 100,
        ),
      ],
    );
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: ExcelHomeScreen(repository: repository),
    ));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('zulu')).dy,
      lessThan(tester.getTopLeft(find.text('Alpha')).dy),
    );

    await tester.tap(find.byTooltip('Add to favourites').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favourites'));
    await tester.pumpAndSettle();
    expect(find.text('zulu'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(kExcelFavoritesPrefKey), contains('z.xlsx'));

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    Future<void> chooseSort(String label) async {
      await tester.tap(find.byIcon(Icons.sort_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    for (final testCase in [
      ('Last Modified — Oldest First', 'Alpha'),
      ('Name — A to Z', 'Alpha'),
      ('Name — Z to A', 'zulu'),
      ('Size — Largest First', 'Alpha'),
      ('Size — Smallest First', 'zulu'),
    ]) {
      await chooseSort(testCase.$1);
      final expectedTop = testCase.$2;
      final other = expectedTop == 'Alpha' ? 'zulu' : 'Alpha';
      expect(
        tester.getTopLeft(find.text(expectedTop)).dy,
        lessThan(tester.getTopLeft(find.text(other)).dy),
        reason: testCase.$1,
      );
    }
  });

  testWidgets(
      'SpreadsheetViewerScreen supports worksheets, search, zoom, scrolling, and theme isolation',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final workbook = _sampleWorkbook();

    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: app.buildTheme(Brightness.light),
          darkTheme: app.buildTheme(Brightness.dark),
          themeMode: mode,
          home: SpreadsheetViewerScreen(
            key: ValueKey(mode),
            title: workbook.displayTitle,
            initialWorkbook: workbook,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Campus_Grades'), findsOneWidget);
      expect(find.text('Course'), findsOneWidget);
      expect(find.text('Algorithms'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      // Cell tap opens read-only inspector bar.
      await tester.tap(find.text('Algorithms'));
      await tester.pumpAndSettle();
      expect(find.text('A2'), findsWidgets);
      await tester.tap(find.byTooltip('Dismiss preview'));
      await tester.pumpAndSettle();

      // Zoom in, zoom out, and reset.
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pumpAndSettle();
      expect(find.text('120%'), findsOneWidget);
      await tester.tap(find.byTooltip('Reset zoom'));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.byTooltip('Zoom out'));
      await tester.pumpAndSettle();
      expect(find.text('80%'), findsOneWidget);

      // Search within active worksheet, step between matches, and clear.
      await tester.tap(find.byTooltip('Search sheet'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search in this worksheet'),
        'algorithms',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Next match'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.text('Algorithms Lab'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous match'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      // No-results state.
      await tester.enterText(
        find.widgetWithText(TextField, 'Search in this worksheet'),
        'nonexistent_query',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);

      await tester.tap(find.byTooltip('Close search'));
      await tester.pumpAndSettle();

      // Switch worksheets (populated -> empty -> back).
      await tester.tap(find.text('Attendance'));
      await tester.pumpAndSettle();
      expect(find.text('Week 1'), findsOneWidget);
      expect(find.text('TRUE'), findsOneWidget);

      await tester.tap(find.text('BlankNotes'));
      await tester.pumpAndSettle();
      expect(find.text('This worksheet is empty'), findsOneWidget);

      await tester.tap(find.text('Summary'));
      await tester.pumpAndSettle();
      expect(find.text('Course'), findsOneWidget);

      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'Large spreadsheet parses via isolate and renders lazily without freezing',
      (tester) async {
    const parser = ExcelParserService();
    final rowsXml = StringBuffer();
    for (var r = 1; r <= 2500; r++) {
      rowsXml.write('<row r="$r">');
      for (var c = 1; c <= 20; c++) {
        final colLetters = String.fromCharCode(64 + c);
        rowsXml.write('<c r="$colLetters$r"><v>${r * 100 + c}</v></c>');
      }
      rowsXml.writeln('</row>');
    }

    final bytes = buildSyntheticXlsx(
      sheets: [
        (
          name: 'LargeData',
          sheetXml:
              '<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>$rowsXml</sheetData></worksheet>',
        ),
      ],
    );

    final workbook = await parser.parseWorkbook(
      bytes,
      fileName: 'large_50k_cells.xlsx',
    );
    expect(workbook.worksheets.single.rowCount, 2500);
    expect(workbook.worksheets.single.columnCount, 20);

    await tester.pumpWidget(
      MaterialApp(
        theme: app.buildTheme(Brightness.dark),
        home: SpreadsheetViewerScreen(
          title: workbook.displayTitle,
          initialWorkbook: workbook,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Only visible cells are built (far fewer than 50,000 cells).
    expect(find.text('101'), findsOneWidget);
    expect(find.text('250001'), findsNothing);
    final builtTextWidgets = find.byType(Text).evaluate().length;
    expect(builtTextWidgets, lessThan(400));
    expect(tester.takeException(), isNull);
  });

  test('Recent file repository round-trip and missing file handling', () async {
    SharedPreferences.setMockInitialValues({});
    const repository = ExcelRepository();

    final tempDir =
        await Directory.systemTemp.createTemp('studyflow_excel_test_');
    addTearDown(() => tempDir.delete(recursive: true));

    final file = File('${tempDir.path}/schedule.xlsx');
    final bytes = buildSyntheticXlsx(
      sheets: const [
        (
          name: 'Plan',
          sheetXml:
              '<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Exam Prep</t></is></c></row></sheetData></worksheet>',
        ),
      ],
    );
    await file.writeAsBytes(bytes);

    final source = await const ExcelFileService().readFromPath(file.path);
    final parsed = await const ExcelParserService().parseWorkbook(
      source.bytes,
      fileName: source.fileName,
      filePath: source.filePath,
    );
    await repository.recordRecentWorkbook(parsed);

    final recents = await repository.loadRecentFiles();
    expect(recents, hasLength(1));
    expect(recents.single.fileName, 'schedule.xlsx');
    expect(await repository.isRecentAccessible(recents.single), isTrue);

    final reopened = await repository.openFromRecent(recents.single);
    expect(reopened.worksheets.single.cellAt(0, 0)?.displayValue, 'Exam Prep');

    await file.delete();
    expect(await repository.isRecentAccessible(recents.single), isFalse);
    expect(
      () => repository.openFromRecent(recents.single),
      throwsA(
        isA<ExcelReaderException>().having(
          (e) => e.kind,
          'kind',
          ExcelReaderErrorKind.missingOrInaccessible,
        ),
      ),
    );
  });
}
