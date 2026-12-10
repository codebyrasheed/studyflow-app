import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:study_flow/main.dart' as app;

app.Assignment calendarTask({
  required String id,
  required String title,
  required String type,
  required DateTime date,
  bool done = false,
  String priority = 'low',
  String subject = 'Computer Science',
  String faculty = '',
  String examTime = '',
  String classroom = '',
  String startTime = '',
  String endTime = '',
}) =>
    app.Assignment(
      id: id,
      title: title,
      subject: subject,
      type: type,
      date: date,
      done: done,
      priority: priority,
      faculty: faculty,
      examTime: examTime,
      classroom: classroom,
      startTime: startTime,
      endTime: endTime,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Calendar heatmap classification', () {
    final day = DateTime(2026, 11, 30);

    test('one active assignment is blue and one exam is red', () {
      expect(
        app.calendarDayKind(day, [
          calendarTask(
              id: 'assignment', title: 'Essay', type: 'Assignment', date: day),
        ]),
        app.CalendarDayKind.assignment,
      );
      expect(
        app.calendarDayKind(day, [
          calendarTask(id: 'exam', title: 'Final', type: 'Exam', date: day),
        ]),
        app.CalendarDayKind.exam,
      );
    });

    test('multiple events retain assignment, exam, and combined semantics', () {
      final assignment =
          calendarTask(id: 'a', title: 'Essay', type: 'Assignment', date: day);
      final secondAssignment = calendarTask(
          id: 'b', title: 'Lab report', type: 'Assignment', date: day);
      final exam =
          calendarTask(id: 'e', title: 'Final', type: 'Exam', date: day);
      final secondExam =
          calendarTask(id: 'f', title: 'Quiz', type: 'Exam', date: day);

      expect(app.calendarDayKind(day, [assignment, secondAssignment]),
          app.CalendarDayKind.assignment);
      expect(app.calendarDayKind(day, [exam, secondExam]),
          app.CalendarDayKind.exam);
      expect(app.calendarDayKind(day, [assignment, exam]),
          app.CalendarDayKind.combined);
      expect(
          app.calendarDayKind(
              day, [assignment, secondAssignment, exam, secondExam]),
          app.CalendarDayKind.combined);
    });

    test('completed events continue contributing to their calendar date', () {
      final completedAssignment = calendarTask(
          id: 'done',
          title: 'Finished essay',
          type: 'Assignment',
          date: day,
          done: true);
      final activeExam =
          calendarTask(id: 'exam', title: 'Final', type: 'Exam', date: day);

      expect(app.calendarDayKind(day, [completedAssignment]),
          app.CalendarDayKind.assignment);
      expect(app.calendarDayKind(day, [completedAssignment, activeExam]),
          app.CalendarDayKind.combined);
      expect(app.calendarDayKind(DateTime(2026, 12, 1), [activeExam]),
          app.CalendarDayKind.none);
    });
  });

  testWidgets('Calendar displays all selected-date records read-only',
      (tester) async {
    tester.view.physicalSize = const Size(320, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final dayAfterTomorrow = today.add(const Duration(days: 2));
    final emptyDate = today.add(const Duration(days: 3));
    final assignment = calendarTask(
      id: 'calendar_assignment',
      title: 'Networks homework',
      subject: 'Networks',
      type: 'Assignment',
      date: today,
      priority: 'high',
      faculty: 'Dr. Rao',
    );
    final exam = calendarTask(
      id: 'calendar_exam',
      title: 'Networks exam',
      subject: 'Networks Exam',
      type: 'Exam',
      date: today,
      priority: 'medium',
      startTime: '09:30',
      endTime: '10:30',
      classroom: '2211',
    );
    final completed = calendarTask(
      id: 'calendar_completed',
      title: 'Completed report',
      subject: 'Completed Report',
      type: 'Assignment',
      date: today,
      done: true,
    );
    final futureAssignment = calendarTask(
      id: 'future_assignment',
      title: 'Future assignment',
      type: 'Assignment',
      date: tomorrow,
    );
    final futureExam = calendarTask(
      id: 'future_exam',
      title: 'Future exam',
      type: 'Exam',
      date: dayAfterTomorrow,
    );
    app.store.assignments
      ..clear()
      ..addAll([assignment, exam, completed, futureAssignment, futureExam]);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.CalendarPage()),
    ));
    await tester.pumpAndSettle();

    expect(
        find.byWidgetPredicate((widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Networks  ·  Dr. Rao')),
        findsOneWidget);
    expect(find.text('Networks Exam'), findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Completed Report')),
        findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is Text &&
            (widget.data ?? '').contains('09:30 AM – 10:30 AM')),
        findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is Text && (widget.data ?? '').contains('Room 2211')),
        findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Edit'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsNothing);

    final selectedCell = tester.widget<Container>(
      find.byKey(ValueKey('calendar_day_${app.dayKey(today)}')),
    );
    final selectedDecoration = selectedCell.decoration! as BoxDecoration;
    expect(
      (selectedDecoration.gradient! as LinearGradient).colors,
      [const Color(0xFFD4A437), const Color(0xFFE0B54D)],
    );
    expect(selectedDecoration.border!.top.color, app.kAccent);
    expect(find.byKey(ValueKey('calendar_today_dot_${app.dayKey(today)}')),
        findsNothing);
    expect(find.byType(TableCalendar<Object>), findsOneWidget);

    List<Color>? cellGradientColors(DateTime date) {
      final cell = tester.widget<Container>(
          find.byKey(ValueKey('calendar_day_${app.dayKey(date)}')));
      final gradient = (cell.decoration! as BoxDecoration).gradient;
      return gradient is LinearGradient ? gradient.colors : null;
    }

    exam.done = true;
    app.store.updateAssignment(exam);
    await tester.pumpAndSettle();
    expect(cellGradientColors(today),
        [const Color(0xFFD4A437), const Color(0xFFE0B54D)]);
    expect(find.text('Networks Exam'), findsOneWidget);
    expect(find.text('Completed'), findsWidgets);

    assignment.date = tomorrow;
    app.store.updateAssignment(assignment);
    await tester.pumpAndSettle();
    expect(cellGradientColors(today),
        [const Color(0xFFD4A437), const Color(0xFFE0B54D)]);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Networks  ·  Dr. Rao')),
        findsNothing);

    if (tomorrow.month != today.month) {
      await tester.tap(find.byIcon(Icons.chevron_right_rounded).first);
      await tester.pumpAndSettle();
    }
    expect(cellGradientColors(tomorrow),
        [const Color(0xFF2E6FA8), const Color(0xFF357BB8)]);
    expect(cellGradientColors(dayAfterTomorrow),
        [const Color(0xFFB8424E), const Color(0xFFC14B58)]);
    expect(cellGradientColors(emptyDate), isNull);

    app.store.deleteAssignment(assignment.id);
    await tester.pumpAndSettle();
    expect(cellGradientColors(tomorrow),
        [const Color(0xFF2E6FA8), const Color(0xFF357BB8)]);

    await tester.tap(find.text('Completed Report'));
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsNothing);

    await tester.tap(find.text('${emptyDate.day}'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing scheduled for this day.'), findsOneWidget);
    expect(
        find.byWidgetPredicate((widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Networks')),
        findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Calendar keeps the same height across different month lengths',
      (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    await tester.pumpWidget(MaterialApp(
      home: const Scaffold(body: app.CalendarPage()),
    ));
    await tester.pumpAndSettle();
    final calendar = find.byType(TableCalendar<Object>);
    expect(tester.widget<TableCalendar<Object>>(calendar).sixWeekMonthsEnforced,
        isTrue);
    final novemberHeight = tester.getSize(calendar).height;
    await tester.tap(find.byIcon(Icons.chevron_right_rounded).first);
    await tester.pumpAndSettle();
    expect(tester.getSize(calendar).height, novemberHeight);
    expect(tester.takeException(), isNull);
  });
}
