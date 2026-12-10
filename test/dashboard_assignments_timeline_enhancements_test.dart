import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/class_schedule.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store
      ..assignments.clear()
      ..classSchedules.clear()
      ..habits.clear();
    app.assignmentsFilter.value = 'All';
  });

  testWidgets('Dashboard orders classes before habits and omits summary cards',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final brightness in [Brightness.light, Brightness.dark]) {
      await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(brightness),
        home: const Scaffold(body: app.DashboardPage()),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('Upcoming Exams'), findsNothing);
      expect(find.text('Assignments Due'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Today\'s Classes')).dy,
        lessThan(tester.getTopLeft(find.text('Today\'s Habits Progress')).dy),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Assignment dates stay on one highlighted line at two widths',
      (tester) async {
    app.store.assignments.add(app.Assignment(
      id: 'date_assignment',
      title: 'Due soon',
      subject: 'Machine Learning',
      type: 'Assignment',
      date: DateTime(2026, 12, 11),
    ));
    app.store.notifyListeners();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;

    for (final size in [const Size(320, 800), const Size(390, 844)]) {
      tester.view.physicalSize = size;
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(MaterialApp(
          theme: app.buildTheme(brightness),
          home: const Scaffold(body: app.AssignmentsPage()),
        ));
        await tester.pumpAndSettle();

        final type = size.width < 350 ? 'Asgmt' : 'Assignment';
        final typeRect = tester.getRect(find.text(type));
        final statusRect = tester.getRect(find.text('Upcoming'));
        final separator = tester.getRect(find.byKey(
            const ValueKey('assignment_date_separator_date_assignment')));
        final date = tester.getRect(
            find.byKey(const ValueKey('assignment_date_date_assignment')));
        expect(find.text('Fri, 11 Dec'), findsOneWidget);
        expect(find.text('Fri, 11 Dec 2026'), findsNothing);
        expect(typeRect.center.dy, closeTo(statusRect.center.dy, 1));
        expect(typeRect.center.dy, closeTo(separator.center.dy, 1));
        expect(typeRect.center.dy, closeTo(date.center.dy, 1));

        final chip = tester.widget<Container>(
            find.byKey(const ValueKey('assignment_date_chip_date_assignment')));
        final decoration = chip.decoration! as BoxDecoration;
        expect(decoration.color, isNotNull);
        expect(decoration.border, isNotNull);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('Exam cards use the assignment date badge without the year',
      (tester) async {
    app.store.assignments.add(app.Assignment(
      id: 'date_exam',
      title: 'Exam',
      subject: 'Compiler Design',
      type: 'Exam',
      date: DateTime(2026, 12, 11),
    ));
    app.assignmentsFilter.value = 'Exam';
    app.store.notifyListeners();

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AssignmentsPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Fri, 11 Dec'), findsOneWidget);
    expect(find.text('Fri, 11 Dec 2026'), findsNothing);
    final examChip = tester.widget<Container>(
        find.byKey(const ValueKey('assignment_date_chip_date_exam')));
    final examDecoration = examChip.decoration! as BoxDecoration;
    expect(examDecoration.color, isNotNull);
    expect(examDecoration.border, isNotNull);
    expect(examDecoration.borderRadius, BorderRadius.circular(12));
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed class badges are green; only ongoing marker pulses',
      (tester) async {
    final now = DateTime.now();
    final today = app.dateOnly(now);
    final minute = now.hour * 60 + now.minute;
    expect(minute, inInclusiveRange(25, 1415));

    ClassSchedule makeClass({
      required String id,
      required String name,
      required int start,
      required int end,
      required ClassPriority priority,
    }) =>
        ClassSchedule(
          id: id,
          name: name,
          classroom: 'A-101',
          startMinutes: start,
          endMinutes: end,
          weekdays: [today.weekday],
          priority: priority,
          startDate: today,
          endDate: today,
        );

    app.store.classSchedules.addAll([
      makeClass(
        id: 'completed_medium',
        name: 'Completed medium',
        start: minute - 20,
        end: minute - 10,
        priority: ClassPriority.medium,
      ),
      makeClass(
        id: 'completed_high',
        name: 'Completed high',
        start: minute - 9,
        end: minute - 6,
        priority: ClassPriority.high,
      ),
      makeClass(
        id: 'ongoing',
        name: 'Ongoing',
        start: minute - 5,
        end: minute + 5,
        priority: ClassPriority.high,
      ),
      makeClass(
        id: 'ongoing_overlap',
        name: 'Ongoing overlap',
        start: minute - 5,
        end: minute + 5,
        priority: ClassPriority.low,
      ),
      makeClass(
        id: 'upcoming',
        name: 'Upcoming',
        start: minute + 10,
        end: minute + 20,
        priority: ClassPriority.low,
      ),
    ]);
    app.store.notifyListeners();

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(
        body: SingleChildScrollView(child: app.TodayClassesCard()),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('View More'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('DONE'), findsNWidgets(2));
    for (final badge in tester.widgetList<Text>(find.text('DONE'))) {
      expect(badge.style?.color, app.kPresent);
    }

    BoxDecoration marker(String id) => tester
        .widget<Container>(
            find.byKey(ValueKey('class_timeline_marker_dot_$id')))
        .decoration! as BoxDecoration;

    final completed = marker('completed_medium');
    expect(completed.border!.top.color,
        app.classPriorityColor(ClassPriority.medium));
    final completedGlow = completed.boxShadow!.single.color;
    final upcomingGlow = marker('upcoming').boxShadow!.single.color;
    expect(completedGlow,
        app.classPriorityColor(ClassPriority.medium).withValues(alpha: 0.25));

    final firstPulseGlow = marker('ongoing').boxShadow!.single.color;
    final overlappingGlow = marker('ongoing_overlap').boxShadow!.single.color;
    await tester.pump(const Duration(milliseconds: 450));
    final secondPulseGlow = marker('ongoing').boxShadow!.single.color;
    expect(firstPulseGlow, isNot(secondPulseGlow));
    expect(marker('ongoing_overlap').boxShadow!.single.color, overlappingGlow);
    expect(marker('completed_medium').boxShadow!.single.color, completedGlow);
    expect(marker('upcoming').boxShadow!.single.color, upcomingGlow);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no ongoing class leaves all timeline markers static',
      (tester) async {
    final now = DateTime.now();
    final today = app.dateOnly(now);
    final minute = now.hour * 60 + now.minute;
    expect(minute, lessThan(1420));
    for (final item in [
      ('first_future', minute + 10, minute + 20),
      ('second_future', minute + 25, minute + 35),
    ]) {
      app.store.classSchedules.add(ClassSchedule(
        id: item.$1,
        name: item.$1,
        classroom: 'A-101',
        startMinutes: item.$2,
        endMinutes: item.$3,
        weekdays: [today.weekday],
        priority: ClassPriority.low,
        startDate: today,
        endDate: today,
      ));
    }
    app.store.notifyListeners();

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.light),
      home: const Scaffold(
        body: SingleChildScrollView(child: app.TodayClassesCard()),
      ),
    ));
    await tester.pumpAndSettle();
    final before = tester
        .widget<Container>(find
            .byKey(const ValueKey('class_timeline_marker_dot_first_future')))
        .decoration! as BoxDecoration;
    await tester.pump(const Duration(milliseconds: 900));
    final after = tester
        .widget<Container>(find
            .byKey(const ValueKey('class_timeline_marker_dot_first_future')))
        .decoration! as BoxDecoration;
    expect(before.boxShadow!.single.color, after.boxShadow!.single.color);
    expect(tester.takeException(), isNull);
  });

  testWidgets('habit gradient and glow respond to both themes', (tester) async {
    final today = DateTime.now();
    final key = app.dayKey(today);
    for (final brightness in [Brightness.light, Brightness.dark]) {
      for (final completedCount in [0, 4, 5]) {
        app.store.habits
          ..clear()
          ..addAll(List.generate(
            5,
            (i) => app.Habit(
              id: 'habit_$i',
              name: 'Habit $i',
              iconKey: 'book',
              days: i < completedCount ? [key] : [],
            ),
          ));
        await tester.pumpWidget(MaterialApp(
          theme: app.buildTheme(brightness),
          home: const Scaffold(body: app.HabitsTodayCard()),
        ));
        await tester.pumpAndSettle();
        final fill = tester.widget<Container>(
            find.byKey(const ValueKey('habit_progress_fill')));
        final decoration = fill.decoration! as BoxDecoration;
        expect(decoration.gradient, isA<LinearGradient>());
        expect(decoration.boxShadow, hasLength(1));
        if (completedCount == 0) {
          expect(decoration.boxShadow!.single.color.a, 0);
        } else {
          expect(decoration.boxShadow!.single.color.a, greaterThan(0));
        }
        final fillWidth = tester
            .getSize(find.byKey(const ValueKey('habit_progress_fill')))
            .width;
        expect(fillWidth, completedCount == 0 ? 0 : greaterThan(0));
        expect(tester.takeException(), isNull);
      }
    }
  });
}
