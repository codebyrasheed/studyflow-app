import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  testWidgets('Excel listing follows global theme changes', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var mode = ThemeMode.dark;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          darkTheme: ThemeData.dark(useMaterial3: true),
          themeMode: mode,
          home: Scaffold(
            body: Column(children: [
              TextButton(
                onPressed: () => setState(() => mode = ThemeMode.light),
                child: const Text('Switch theme'),
              ),
              const Expanded(child: ExcelHomeScreen()),
            ]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(Theme.of(tester.element(find.byType(TextField))).brightness,
        Brightness.dark);
    await tester.tap(find.text('Switch theme'));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(TextField))).brightness,
        Brightness.light);
  });

  testWidgets('workbook viewer remains light under a dark app theme',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      darkTheme: ThemeData.dark(useMaterial3: true),
      themeMode: ThemeMode.dark,
      home: const SpreadsheetViewerScreen(
        title: 'Theme',
        initialWorkbook: workbook,
      ),
    ));
    await tester.pumpAndSettle();

    expect(Theme.of(tester.element(find.byType(Scaffold))).brightness,
        Brightness.light);
    await tester.tap(find.byTooltip('Viewer settings'));
    await tester.pumpAndSettle();
    expect(find.text('Excel Reader always uses Light Mode.'), findsOneWidget);
    expect(
        Theme.of(tester.element(find.text('Spreadsheet settings'))).brightness,
        Brightness.light);
  });

  testWidgets('Excel folders sheet follows the global dark theme',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      darkTheme: ThemeData.dark(useMaterial3: true),
      themeMode: ThemeMode.dark,
      home: const ExcelHomeScreen(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder_open_rounded));
    await tester.pumpAndSettle();

    expect(
      Theme.of(tester.element(find.text('Excel folders'))).brightness,
      Brightness.dark,
    );
    expect(find.text('Choose folder'), findsOneWidget);
  });
}
