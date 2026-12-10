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

  testWidgets('Present replaces choices and status indicator reopens editing',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Are you going to college today?'), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_choice_present')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('attendance_choice_absent')), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_choice_holiday')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attendance_choice_present')));
    await tester.pumpAndSettle();

    final today = app.dayKey(DateTime.now());
    expect(app.store.attendance, {today: 'present'});
    expect(find.text('Are you going to college today?'), findsNothing);
    expect(find.byKey(const ValueKey('attendance_choices')), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_choice_present')), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_marked_card')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_marked_card')),
            matching: find.text('Present recorded')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('attendance_status_indicator')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attendance_choices')), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_marked_card')), findsNothing);
    expect(app.store.attendance[today], 'present');
    await tester.tap(find.byKey(const ValueKey('attendance_choice_absent')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(app.store.attendance[today], 'self');
    expect(find.byKey(const ValueKey('attendance_choices')), findsNothing);
    expect(find.text('Absent recorded'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('attendance_choice_holiday')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attendance_status_indicator')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attendance_choices')), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_marked_card')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attendance_choice_holiday')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(app.store.attendance[today], 'holiday');
    expect(find.text('Holiday recorded'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Absent is recorded directly and displayed as Absent',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('attendance_choice_absent')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    final today = app.dayKey(DateTime.now());
    expect(app.store.attendance, {today: 'self'});
    expect(find.text('Are you going to college today?'), findsNothing);
    expect(find.byKey(const ValueKey('attendance_choices')), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_choice_present')), findsNothing);
    expect(
        find.byKey(const ValueKey('attendance_marked_card')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('attendance_marked_card')),
            matching: find.text('Absent')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Holiday records persist separately from other dates',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('attendance_choice_holiday')));
    await tester.pumpAndSettle();
    final today = DateTime.now();
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    app.store.setAttendance(yesterday, 'present');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(app.store.attendance[app.dayKey(today)], 'holiday');
    expect(find.byKey(const ValueKey('attendance_choices')), findsNothing);
    expect(find.text('Holiday recorded'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('attendance_choice_present')), findsNothing);
    expect(app.store.attendance[app.dayKey(yesterday)], 'present');
    expect(app.attStats().holidays, 1);
    expect(app.attStats().absent, 0);
    expect((await SharedPreferences.getInstance()).getString('attendance'),
        isNotNull);
    await app.store.load();
    expect(app.store.attendance[app.dayKey(today)], 'holiday');
    expect(app.store.attendance[app.dayKey(yesterday)], 'present');
    await tester.tap(find.byKey(const ValueKey('attendance_status_indicator')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('attendance_choices')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attendance_choice_present')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(app.store.attendance[app.dayKey(today)], 'present');
    expect(app.store.attendance[app.dayKey(yesterday)], 'present');
    expect(app.attStats().holidays, 0);
    expect(find.text('Present recorded'), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance_choices')), findsNothing);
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
