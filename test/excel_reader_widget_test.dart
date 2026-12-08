import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Tools Hub keeps its protected tools after reader removal',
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
        home: const app.ToolsHubPage(),
      ),
    );
    await tester.pumpAndSettle();

    for (final tool in [
      'Classes Manager',
      'Habit Tracker',
      'Quick Links',
      'Pomodoro Timer',
    ]) {
      expect(find.byKey(ValueKey('tool_$tool')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('tool_PDF Reader')), findsNothing);
    expect(find.byKey(const ValueKey('tool_Excel Reader')), findsNothing);

    final quickLinks = find.byKey(const ValueKey('tool_Quick Links'));
    await tester.ensureVisible(quickLinks);
    await tester.pumpAndSettle();
    await tester.tap(quickLinks);
    await tester.pumpAndSettle();

    expect(find.byType(app.QuickLinksPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
