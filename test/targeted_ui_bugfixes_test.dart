import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store
      ..assignments.clear()
      ..habits.clear()
      ..attendance.clear()
      ..profileDisplayName = 'Student'
      ..profileBio = ''
      ..profileImagePath = null;
    app.assignmentsFilter.value = 'All';
  });

  testWidgets('assignment segments center icon and label in every state',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AssignmentsPage()),
    ));
    await tester.pumpAndSettle();

    const segments = {
      'All': 'All',
      'Assignment': 'Assignments',
      'Exam': 'Exams',
    };
    for (final entry in segments.entries) {
      final segment = find.byKey(ValueKey('assignment_filter_${entry.key}'));
      await tester.tap(segment);
      await tester.pumpAndSettle();

      final segmentRect = tester.getRect(segment);
      final iconRect = tester.getRect(find.descendant(
        of: segment,
        matching: find.byType(Icon),
      ));
      final labelRect = tester.getRect(find.descendant(
        of: segment,
        matching: find.text(entry.value),
      ));
      expect(iconRect.center.dy, closeTo(segmentRect.center.dy, 1));
      expect(labelRect.center.dy, closeTo(segmentRect.center.dy, 1));
      expect(iconRect.center.dy, closeTo(labelRect.center.dy, 1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('habit summary hides redundant completion text in all states',
      (tester) async {
    final today = DateTime.now();
    final key = app.dayKey(today);
    Future<void> showHabits(List<app.Habit> habits) async {
      app.store.habits
        ..clear()
        ..addAll(habits);
      app.store.notifyListeners();
      await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(Brightness.dark),
        home: const Scaffold(body: app.HabitsTodayCard()),
      ));
      await tester.pumpAndSettle();
    }

    await showHabits([]);
    expect(find.text('0 / 0 completed'), findsNothing);
    expect(find.text('All done'), findsNothing);
    expect(find.text('All habits completed!'), findsNothing);

    await showHabits([
      app.Habit(id: 'done', name: 'Read', iconKey: 'book', days: [key]),
      app.Habit(id: 'todo', name: 'Walk', iconKey: 'run'),
    ]);
    expect(find.text('1 / 2 completed'), findsOneWidget);
    expect(find.text('All done'), findsNothing);
    expect(find.text('All habits completed!'), findsNothing);

    await showHabits([
      app.Habit(id: 'done', name: 'Read', iconKey: 'book', days: [key]),
    ]);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('All done'), findsOneWidget);
    expect(find.textContaining('completed'), findsNothing);
    expect(find.text('All habits completed!'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('habit progress fill uses green yellow red and stays linear',
      (tester) async {
    final today = DateTime.now();
    final key = app.dayKey(today);
    Future<LinearGradient> gradientAt(int total, int completed) async {
      app.store.habits
        ..clear()
        ..addAll(List.generate(
          total,
          (i) => app.Habit(
            id: 'habit_$i',
            name: 'Habit $i',
            iconKey: 'book',
            days: i < completed ? [key] : [],
          ),
        ));
      await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(Brightness.dark),
        home: const Scaffold(body: app.HabitsTodayCard()),
      ));
      await tester.pumpAndSettle();
      final fill = tester
          .widget<Container>(find.byKey(const ValueKey('habit_progress_fill')));
      final decoration = fill.decoration! as BoxDecoration;
      return decoration.gradient! as LinearGradient;
    }

    final low = await gradientAt(5, 1);
    expect(low.colors, const [Color(0xFF047857), Color(0xFF34D399)]);
    final moderate = await gradientAt(5, 4);
    expect(moderate.colors, const [Color(0xFFB45309), Color(0xFFFACC15)]);
    final high = await gradientAt(5, 5);
    expect(high.colors, const [Color(0xFFB91C1C), Color(0xFFFB7185)]);
    expect(
        tester
            .getSize(find.byKey(const ValueKey('habit_progress_fill')))
            .height,
        29);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dashboard profile omits default GitHub and reflects saved bio',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.DashboardPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('GitHub'), findsNothing);
    expect(find.textContaining('github.com'), findsNothing);

    await app.store.saveProfile(
      displayName: 'Student',
      imagePath: null,
      dateOfBirth: '',
      email: '',
      bio: 'A saved profile description.',
    );
    await tester.pumpAndSettle();
    expect(find.text('A saved profile description.'), findsOneWidget);

    await app.store.saveProfile(
      displayName: 'Student',
      imagePath: null,
      dateOfBirth: '',
      email: '',
      bio: '',
    );
    await tester.pumpAndSettle();
    expect(find.text('A saved profile description.'), findsNothing);
    expect(find.textContaining('GitHub'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('attendance question omits calendar icon and stays aligned',
      (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: app.buildTheme(Brightness.dark),
      home: const Scaffold(body: app.AttendancePage()),
    ));
    await tester.pumpAndSettle();

    final question = find.byKey(const ValueKey('attendance_choices'));
    expect(find.text('Are you going to college today?'), findsOneWidget);
    expect(
      find.descendant(
        of: question,
        matching: find.byIcon(Icons.calendar_month_rounded),
      ),
      findsNothing,
    );
    final present = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('attendance_choice_present')),
        matching: find.text('Present'),
      ),
    );
    final absent = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('attendance_choice_absent')),
        matching: find.text('Absent'),
      ),
    );
    final holiday = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('attendance_choice_holiday')),
        matching: find.text('Holiday'),
      ),
    );
    expect(present.height, closeTo(absent.height, 1));
    expect(absent.height, closeTo(holiday.height, 1));
    expect(present.center.dy, closeTo(holiday.center.dy, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('assignment summary counts use natural digits at 0, 1 and 12',
      (tester) async {
    Future<void> showAssignments(int count) async {
      app.store.assignments
        ..clear()
        ..addAll(List.generate(
          count,
          (i) => app.Assignment(
            id: 'assignment_$i',
            title: 'Assignment $i',
            subject: 'Subject $i',
            type: i == 0 ? 'Exam' : 'Assignment',
            date: DateTime.now().add(const Duration(days: 1)),
          ),
        ));
      app.store.notifyListeners();
      await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(Brightness.dark),
        home: const Scaffold(body: app.AssignmentsPage()),
      ));
      await tester.pumpAndSettle();
    }

    await showAssignments(0);
    expect(_summaryCount(tester, 'Total'), '0');
    expect(_summaryCount(tester, 'Assignments'), '0');
    expect(_summaryCount(tester, 'Exams'), '0');
    await showAssignments(1);
    expect(_summaryCount(tester, 'Total'), '1');
    expect(_summaryCount(tester, 'Assignments'), '0');
    expect(_summaryCount(tester, 'Exams'), '1');
    await showAssignments(12);
    expect(_summaryCount(tester, 'Total'), '12');
    expect(_summaryCount(tester, 'Assignments'), '11');
    expect(_summaryCount(tester, 'Exams'), '1');
    expect(tester.takeException(), isNull);
  });
}

String _summaryCount(WidgetTester tester, String label) => tester
    .widget<Text>(
      find.byKey(ValueKey('assignment_summary_count_$label')),
    )
    .data!;
