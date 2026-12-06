import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/features/excel_reader/excel_reader_constants.dart';
import 'package:study_flow/features/excel_reader/models/workbook_model.dart';
import 'package:study_flow/features/excel_reader/models/worksheet_model.dart';
import 'package:study_flow/features/excel_reader/screens/excel_home_screen.dart';
import 'package:study_flow/features/excel_reader/screens/spreadsheet_viewer_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const workbook = WorkbookModel(
    fileName: 'Theme.xlsx',
    sizeBytes: 1,
    worksheets: [
      WorksheetModel(name: 'Sheet1', rowCount: 0, columnCount: 0, rows: {}),
    ],
  );

  Future<void> expectExcelTheme(
    WidgetTester tester, {
    required ThemeMode globalMode,
    required Widget screen,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        darkTheme: ThemeData.dark(useMaterial3: true),
        themeMode: globalMode,
        home: Builder(
          builder: (context) => Column(
            children: [
              Text(
                Theme.of(context).brightness.name,
                key: const ValueKey('global-theme-brightness'),
              ),
              Expanded(child: screen),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final localTheme = tester.widget<Theme>(
      find
          .descendant(
            of: find.byType(screen.runtimeType),
            matching: find.byType(Theme),
          )
          .first,
    );
    expect(localTheme.data.brightness, Brightness.light);
    expect(localTheme.data.colorScheme.primary, kExcelAccent);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('global-theme-brightness')))
          .data,
      globalMode == ThemeMode.dark ? 'dark' : 'light',
    );
  }

  testWidgets('Excel home stays light under both global theme settings',
      (tester) async {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await expectExcelTheme(
        tester,
        globalMode: mode,
        screen: const ExcelHomeScreen(),
      );
    }
  });

  testWidgets('spreadsheet viewer stays light under both global themes',
      (tester) async {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await expectExcelTheme(
        tester,
        globalMode: mode,
        screen: const SpreadsheetViewerScreen(
          title: 'Theme',
          initialWorkbook: workbook,
        ),
      );
    }
  });

  testWidgets('spreadsheet settings remain light and describe fixed mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        darkTheme: ThemeData.dark(useMaterial3: true),
        themeMode: ThemeMode.dark,
        home: const SpreadsheetViewerScreen(
          title: 'Theme',
          initialWorkbook: workbook,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Viewer settings'));
    await tester.pumpAndSettle();

    expect(find.text('Excel Reader always uses Light Mode.'), findsOneWidget);
    final settingsTheme = tester.widget<Theme>(
      find
          .ancestor(
            of: find.text('Spreadsheet settings'),
            matching: find.byType(Theme),
          )
          .first,
    );
    expect(settingsTheme.data.brightness, Brightness.light);
  });

  testWidgets('Excel folders sheet remains light under global dark mode',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        darkTheme: ThemeData.dark(useMaterial3: true),
        themeMode: ThemeMode.dark,
        home: const ExcelHomeScreen(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder_open_rounded));
    await tester.pumpAndSettle();

    final foldersTheme = tester.widget<Theme>(
      find
          .ancestor(
            of: find.text('Excel folders'),
            matching: find.byType(Theme),
          )
          .first,
    );
    expect(foldersTheme.data.brightness, Brightness.light);
    expect(find.text('Choose folder'), findsOneWidget);
  });
}
