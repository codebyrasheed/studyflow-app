import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/features/excel_reader/excel_reader_constants.dart';
import 'package:study_flow/features/excel_reader/repositories/excel_repository.dart';
import 'package:study_flow/features/excel_reader/screens/excel_home_screen.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('studyflow/excel_reader_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'pdfIndex': '[{"p":"legacy.pdf"}]',
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'pickExcelFolder':
          return {
            'uri': 'content://tree/${DateTime.now().microsecondsSinceEpoch}',
            'name': 'Study'
          };
        case 'hasExcelFolderAccess':
          return true;
        case 'releaseExcelFolderAccess':
          return true;
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('selected Excel folders persist independently and can be removed',
      () async {
    final repository = const ExcelRepository();
    final first = await repository.pickExcelFolder();
    final second = await repository.pickExcelFolder();

    expect(first, isNotNull);
    expect(second, isNotNull);
    var restored = await repository.loadSelectedFolders();
    expect(restored, hasLength(2));
    expect(restored.every((folder) => folder.available), isTrue);

    await repository.removeSelectedFolder(first!.uri);
    restored = await repository.loadSelectedFolders();
    expect(restored.map((folder) => folder.uri), [second!.uri]);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('pdfIndex'), '[{"p":"legacy.pdf"}]');
    expect(preferences.getString(kExcelSelectedFoldersPrefKey), isNotNull);
  });

  test('an expired Android grant is reported as unavailable after restore',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasExcelFolderAccess') return false;
      return null;
    });
    final repository = const ExcelRepository();
    await repository.saveSelectedFolder(
        uri: 'content://tree/lost', name: 'Old folder');

    final folders = await repository.loadSelectedFolders();
    expect(folders.single.name, 'Old folder');
    expect(folders.single.available, isFalse);
  });

  testWidgets('Excel folders bottom sheet shows restored folder access',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kExcelSelectedFoldersPrefKey: jsonEncode([
        {'uri': 'content://tree/study', 'name': 'Study'},
      ]),
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasExcelFolderAccess') return true;
      return null;
    });
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: const ExcelHomeScreen(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder_open_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Excel folders'), findsOneWidget);
    expect(find.text('Study'), findsOneWidget);
    expect(find.text('Access saved'), findsOneWidget);
    expect(find.text('Choose folder'), findsOneWidget);
  });
}
