import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/class_schedule.dart';
import 'package:study_flow/main.dart' as app;

ClassSchedule schedule({
  String id = 'schedule',
  String name = 'Aptitude',
  int start = 9 * 60,
  int end = 10 * 60,
  List<int> weekdays = const [DateTime.wednesday],
  DateTime? begins,
  DateTime? ends,
  ClassPriority priority = ClassPriority.medium,
}) =>
    ClassSchedule(
      id: id,
      name: name,
      classroom: '2211',
      startMinutes: start,
      endMinutes: end,
      weekdays: weekdays,
      priority: priority,
      startDate: begins ?? DateTime(2027, 1, 4),
      endDate: ends ?? DateTime(2027, 4, 30),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClassSchedule recurrence', () {
    test('supports multiple weekdays and inclusive recurrence dates', () {
      final item =
          schedule(weekdays: const [DateTime.wednesday, DateTime.monday]);

      expect(item.weekdays, [DateTime.monday, DateTime.wednesday]);
      expect(item.occursOn(DateTime(2027, 1, 4)), isTrue); // start date
      expect(item.occursOn(DateTime(2027, 1, 6)), isTrue);
      expect(item.occursOn(DateTime(2027, 1, 5)), isFalse);
      expect(item.occursOn(DateTime(2027, 1, 3)), isFalse); // before start
      expect(item.occursOn(DateTime(2027, 5, 3)), isFalse); // after end
    });

    test('classes on the same weekday remain separate and sort by start time',
        () {
      final later = schedule(id: 'later', name: 'Aptitude', start: 14 * 60);
      final early = schedule(id: 'early', name: 'Aptitude', start: 9 * 60);
      final other = schedule(id: 'other', name: 'Networks', start: 11 * 60);

      final result =
          classesForDate([later, other, early], DateTime(2027, 1, 6));

      expect(result.map((item) => item.id), ['early', 'other', 'later']);
      expect(result.where((item) => item.name == 'Aptitude'), hasLength(2));
    });

    test('detects actual recurring overlaps and permits touching time ranges',
        () {
      final first = schedule(start: 9 * 60, end: 10 * 60);
      final overlap =
          schedule(id: 'overlap', start: 9 * 60 + 50, end: 10 * 60 + 30);
      final adjacent = schedule(id: 'adjacent', start: 10 * 60, end: 11 * 60);

      expect(classSchedulesOverlap(first, overlap), isTrue);
      expect(classSchedulesOverlap(first, adjacent), isFalse);
    });

    test(
        'ignores a weekday that does not occur inside a short date intersection',
        () {
      final first = schedule(
        weekdays: const [DateTime.wednesday],
        begins: DateTime(2027, 1, 4),
        ends: DateTime(2027, 1, 4),
      );
      final second = schedule(
        id: 'second',
        weekdays: const [DateTime.wednesday],
        begins: DateTime(2027, 1, 4),
        ends: DateTime(2027, 1, 4),
      );

      expect(classSchedulesOverlap(first, second), isFalse);
    });

    test('round trips schedule fields through JSON', () {
      final original = schedule(
        weekdays: const [DateTime.monday, DateTime.friday],
        priority: ClassPriority.high,
      );
      final restored = ClassSchedule.fromJson(original.toJson());

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.weekdays, original.weekdays);
      expect(restored.priority, ClassPriority.high);
      expect(restored.startDate, DateTime(2027, 1, 4));
      expect(restored.endDate, DateTime(2027, 4, 30));
    });
  });

  test(
      'schedule definitions persist and reload through Store SharedPreferences',
      () async {
    SharedPreferences.setMockInitialValues({});
    final originalStore = app.Store();
    await originalStore.load();
    originalStore.addClassSchedule(
        schedule(weekdays: const [DateTime.monday, DateTime.friday]));

    final restartedStore = app.Store();
    await restartedStore.load();

    expect(restartedStore.classSchedules, hasLength(1));
    expect(restartedStore.classesFor(DateTime(2027, 1, 8)), hasLength(1));
    expect(restartedStore.classesFor(DateTime(2027, 1, 6)), isEmpty);
  });

  test('Store add, edit, and delete operations keep entries independent',
      () async {
    SharedPreferences.setMockInitialValues({});
    final scheduleStore = app.Store();
    await scheduleStore.load();
    final first = schedule(id: 'first', name: 'Aptitude');
    final second = schedule(id: 'second', name: 'Aptitude', start: 11 * 60);
    scheduleStore.addClassSchedule(first);
    scheduleStore.addClassSchedule(second);
    scheduleStore.updateClassSchedule(schedule(id: 'first', name: 'Networks'));

    expect(scheduleStore.classSchedules, hasLength(2));
    expect(scheduleStore.classSchedules.first.name, 'Networks');
    scheduleStore.deleteClassSchedule('first');
    expect(scheduleStore.classSchedules.map((item) => item.id), ['second']);
  });

  testWidgets('Classes Manager tool is available in both Tools Hub layouts',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const habitDescription =
        'Build consistency, track progress and develop better daily habits.';
    await tester.pumpWidget(const MaterialApp(home: app.ToolsHubPage()));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tool_Classes Manager')), findsOneWidget);
    expect(find.text(habitDescription), findsOneWidget);
    expect(tester.takeException(), isNull);

    app.store.setToolsHubHorizontal(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tool_Classes Manager')), findsOneWidget);
    expect(find.text(habitDescription), findsOneWidget);
    expect(tester.takeException(), isNull);

    app.store.setToolsHubHorizontal(false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tool_Classes Manager')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('class form adds, edits, and deletes a recurring entry',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.classSchedules.clear();
    Future<void> openForm(ClassSchedule? item) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  app.showClassScheduleForm(context, schedule: item),
              child: const Text('Open class form'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open class form'));
      await tester.pumpAndSettle();
    }

    await openForm(null);
    await tester.enterText(find.byType(TextFormField).at(0), 'Discrete Math');
    await tester.enterText(find.byType(TextFormField).at(1), 'B-204');
    await tester.tap(find.widgetWithText(FilterChip, 'Wed'));
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    final addButton = find.widgetWithText(FilledButton, 'Add class');
    await tester.drag(find.byType(ListView).last, const Offset(0, -420));
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pumpAndSettle();
    expect(app.store.classSchedules, hasLength(1));
    expect(app.store.classSchedules.single.weekdays, [DateTime.wednesday]);

    await openForm(app.store.classSchedules.single);
    await tester.enterText(
        find.byType(TextFormField).at(0), 'Discrete Math II');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    final saveButton = find.widgetWithText(FilledButton, 'Save changes');
    await tester.drag(find.byType(ListView).last, const Offset(0, -420));
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(app.store.classSchedules.single.name, 'Discrete Math II');

    await tester.pumpWidget(const MaterialApp(home: app.ClassesManagerPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete class'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(app.store.classSchedules, isEmpty);
  });

  testWidgets(
      'Classes Manager header plus opens Add form with existing classes',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.classSchedules.clear();
    app.store.addClassSchedule(schedule(id: 'one', name: 'Networks'));
    app.store.addClassSchedule(
        schedule(id: 'two', name: 'Aptitude', start: 11 * 60));
    await tester.pumpWidget(const MaterialApp(home: app.ClassesManagerPage()));
    await tester.pumpAndSettle();

    expect(find.text('Networks'), findsOneWidget);
    expect(find.text('Aptitude'), findsOneWidget);
    final headerPlus = find.byIcon(Icons.add_rounded);
    expect(headerPlus, findsOneWidget);
    await tester.tap(headerPlus);
    await tester.pumpAndSettle();
    expect(find.byType(app.ClassScheduleForm), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).at(0), 'Extra Seminar');
    await tester.enterText(find.byType(TextFormField).at(1), 'Lab 02');
    await tester.tap(find.widgetWithText(FilterChip, 'Mon'));
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -420));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Add class'));
    await tester.pumpAndSettle();
    expect(app.store.classSchedules, hasLength(3));
    expect(find.text('Extra Seminar'), findsOneWidget);
  });

  testWidgets('Dashboard class card refreshes when Store schedule changes',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.classSchedules.clear();
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget dashboardCard(ThemeMode mode) => MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(12),
              child: app.TodayClassesCard(),
            ),
          ),
        );
    await tester.pumpWidget(dashboardCard(ThemeMode.light));

    final today = DateTime.now();
    if (today.weekday <= DateTime.saturday) {
      app.store.addClassSchedule(schedule(
        id: 'today',
        name: 'Networks',
        weekdays: [today.weekday],
        begins: DateTime(today.year, today.month, today.day),
        ends: DateTime(today.year, today.month, today.day),
      ));
      await tester.pump();
      expect(find.text('Networks'), findsOneWidget);
      expect(find.textContaining('2211'), findsOneWidget);
      expect(find.textContaining('09:00 AM'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(dashboardCard(ThemeMode.dark));
      await tester.pump();
      expect(find.text('Networks'), findsOneWidget);
      expect(tester.takeException(), isNull);

      app.store.deleteClassSchedule('today');
      await tester.pump();
    }
    expect(find.text('No classes scheduled for today.'), findsOneWidget);
  });

  testWidgets('Dashboard class list follows persisted daily attendance state',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store
      ..classSchedules.clear()
      ..attendance.clear();
    final today = DateTime.now();
    app.store.addClassSchedule(schedule(
      id: 'attendance_today',
      name: 'Networks',
      weekdays: [today.weekday],
      begins: DateTime(today.year, today.month, today.day),
      ends: DateTime(today.year, today.month, today.day),
    ));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: app.TodayClassesCard()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Networks'), findsOneWidget);

    app.store.setAttendance(today, 'self');
    await tester.pumpAndSettle();
    expect(find.text('Networks'), findsNothing);
    expect(find.text('No classes for today'), findsOneWidget);
    expect(find.text("You're marked Absent for today."), findsOneWidget);
    expect(
        find.byKey(const ValueKey('today_attendance_absent')), findsOneWidget);

    app.store.setAttendance(today, 'holiday');
    await tester.pumpAndSettle();
    expect(find.text("It's a Holiday. Enjoy your time!"), findsOneWidget);
    expect(
        find.byKey(const ValueKey('today_attendance_holiday')), findsOneWidget);

    app.store.setAttendance(today, 'present');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Networks'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('today_attendance_present')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dashboard lays out without overflow across sizes and themes',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.assignments.clear();
    app.store.habits.clear();
    app.store.classSchedules.clear();
    app.store.attendance.clear();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final size in [
      const Size(320, 780),
      const Size(390, 844),
      const Size(600, 900)
    ]) {
      tester.view.physicalSize = size;
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: mode,
          home: const Scaffold(body: app.DashboardPage()),
        ));
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Dashboard'), findsOneWidget);
        expect(find.text('Today\'s Habits Progress'), findsOneWidget);
        expect(find.text('Upcoming Exams'), findsNothing);
        expect(find.text('Assignments Due'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('main headers keep heading and actions aligned at 320px',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cases = <(String, Widget, int)>[
      (
        'Dashboard',
        app.PageHeader(
          title: 'Dashboard',
          subtitle: 'Monday, 30 November',
          action: app.GlassIconBtn(Icons.grid_view_rounded, () {}),
          trailingAction: app.GlassIconBtn(Icons.settings_rounded, () {}),
        ),
        3,
      ),
      (
        'Assignments',
        const app.PageHeader(
            title: 'Assignments', subtitle: 'Exams & deadlines by date'),
        1,
      ),
      (
        'Calendar',
        const app.PageHeader(
            title: 'Calendar', subtitle: 'Exams, assignments & habits'),
        1,
      ),
      (
        'Attendance',
        app.PageHeader(
          title: 'Attendance',
          subtitle: 'Track your college days',
          action: app.GlassIconBtn(Icons.tune_rounded, () {}),
        ),
        2,
      ),
    ];

    for (final (title, header, iconCount) in cases) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: SizedBox(width: 320, child: header),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text(title), findsOneWidget);
      expect(find.byType(app.GlassIconBtn), findsNWidgets(iconCount));
      final heading = tester.getRect(find.byType(FittedBox).first);
      final bell = tester.getRect(find.byType(app.NotificationBell));
      expect((heading.center.dy - bell.center.dy).abs(), lessThan(2));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Classes Manager uses one styled Add Class button in both themes',
      (tester) async {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: mode,
        home: const app.ClassesManagerPage(),
      ));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.add_rounded), findsNWidgets(2));
      final buttonFinder = find.widgetWithText(FilledButton, 'Add class');
      expect(buttonFinder, findsOneWidget);
      final button = tester.widget<FilledButton>(buttonFinder);
      expect(button.style?.backgroundColor?.resolve({}), app.kAccent);
      expect(button.style?.foregroundColor?.resolve({}), Colors.white);
      expect(button.style?.textStyle?.resolve({})?.fontWeight, FontWeight.w700);
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pumpAndSettle();
      expect(find.byType(app.ClassScheduleForm), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.tap(buttonFinder);
      await tester.pumpAndSettle();
      expect(find.byType(app.ClassScheduleForm), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }
  });
}
