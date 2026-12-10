import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.attendance.clear();
  });

  testWidgets('Yes replaces the attendance question with Present',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Are you going to college today?'), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_marked_card')), findsNothing);
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();

    final today = app.dayKey(DateTime.now());
    expect(app.store.attendance, {today: 'present'});
    expect(find.text('Are you going to college today?'), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_marked_card')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_marked_card')),
            matching: find.text('Present')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('No keeps the reason choice and then shows Absent for self leave',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();
    expect(find.text('Why not?'), findsOneWidget);
    expect(app.store.attendance, isEmpty);
    await tester.tap(find.text('Self leave'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    final today = app.dayKey(DateTime.now());
    expect(app.store.attendance, {today: 'self'});
    expect(find.text('Are you going to college today?'), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_marked_card')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_marked_card')),
            matching: find.text('Absent')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Overall analytics is selected by default and month remains usable',
      (tester) async {
    final today = DateTime.now();
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final lastMonthPresent = DateTime(today.year, today.month - 1, 5);
    final lastMonthHoliday = DateTime(today.year, today.month - 1, 6);
    app.store.attendance
      ..[app.dayKey(today)] = 'present'
      ..[app.dayKey(yesterday)] = 'self'
      ..[app.dayKey(lastMonthPresent)] = 'present'
      ..[app.dayKey(lastMonthHoliday)] = 'holiday';

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    final overall = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('attendance_period_overall')));
    final month = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('attendance_period_month')));
    expect(overall.selected, isTrue);
    expect(month.selected, isFalse);
    expect(find.text('This month: 50%'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_metric_Working days')),
            matching: find.text('3')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_metric_Present')),
            matching: find.text('2')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_metric_Absent')),
            matching: find.text('1')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_metric_Holidays')),
            matching: find.text('1')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('attendance_period_month')));
    await tester.pumpAndSettle();
    expect(find.text('Overall: 67%'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_metric_Working days')),
            matching: find.text('2')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
