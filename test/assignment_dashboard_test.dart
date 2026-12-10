import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/class_schedule.dart';
import 'package:study_flow/main.dart' as app;

app.Assignment task({
  String id = 'task',
  String title = 'Unit 3 Assignment',
  String subject = 'Machine Learning',
  String type = 'Assignment',
  DateTime? date,
  bool done = false,
  String priority = 'low',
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
      date: date ?? DateTime.now().add(const Duration(days: 1)),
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

  test('old assignment JSON defaults new fields safely to Low priority', () {
    final restored = app.Assignment.fromJson({
      'id': 'old',
      'title': 'Old task',
      'subject': 'Physics',
      'type': 'Assignment',
      'date': DateTime(2026, 12, 1).millisecondsSinceEpoch,
      'done': false,
    });

    expect(restored.priority, 'low');
    expect(restored.faculty, isEmpty);
    expect(restored.examTime, isEmpty);
    expect(restored.classroom, isEmpty);
    expect(restored.startTime, isEmpty);
    expect(restored.endTime, isEmpty);
  });

  test('new task metadata and priority persist through Store reload', () async {
    SharedPreferences.setMockInitialValues({});
    final store = app.Store();
    await store.load();
    store.addAssignment(task(
      id: 'exam',
      title: 'Midterm',
      type: 'Exam',
      priority: 'high',
      faculty: 'Mr. Kumar',
      examTime: '09:30',
      classroom: '2211',
      startTime: '09:30',
      endTime: '10:15',
    ));

    final restarted = app.Store();
    await restarted.load();
    final restored = restarted.assignments.single;
    expect(restored.priority, 'high');
    expect(restored.faculty, 'Mr. Kumar');
    expect(restored.examTime, '09:30');
    expect(restored.classroom, '2211');
    expect(restored.startTime, '09:30');
    expect(restored.endTime, '10:15');
  });

  test('time display supports complete and partial ranges', () {
    expect(app.taskTimeRange('09:00', '10:15'), '09:00 AM – 10:15 AM');
    expect(app.taskTimeRange('09:00', ''), '09:00 AM');
    expect(app.taskTimeRange('', '10:15'), '10:15 AM');
    expect(app.taskTimeRange('', '', legacy: '11:30'), '11:30 AM');
  });

  test(
      'legacy task heading falls back to its saved title when subject is empty',
      () {
    final legacy = task(subject: '   ', title: 'Legacy exam title');
    expect(app.assignmentHeading(legacy), 'Legacy exam title');
  });

  testWidgets('task form has subject, room and time fields for both types',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.assignments.clear();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => app.showAssignmentSheet(context),
            child: const Text('Open task form'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open task form'));
    await tester.pumpAndSettle();
    expect(find.text('Task Title *'), findsNothing);
    expect(find.text('Subject Name *'), findsOneWidget);
    expect(find.text('Subject Faculty (optional)'), findsOneWidget);
    expect(find.text('Room Number'), findsOneWidget);
    expect(find.byKey(const ValueKey('task_time_range')), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'Machine Learning');
    await tester.enterText(find.byType(TextField).at(1), 'Mr. Kumar');
    await tester.enterText(find.byType(TextField).at(2), '2211');
    await tester.tap(find.text('Exam'));
    await tester.pumpAndSettle();
    expect(find.text('Room Number'), findsOneWidget);
    expect(find.byKey(const ValueKey('task_time_range')), findsOneWidget);
    expect(find.text('2211'), findsOneWidget);
    await tester.tap(find.text('Assignment'));
    await tester.pumpAndSettle();
    expect(find.text('2211'), findsOneWidget);
    await tester.tap(find.text('Exam'));
    await tester.pumpAndSettle();
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    final addButton = find.widgetWithText(FilledButton, 'Add');
    await tester.ensureVisible(addButton);
    await tester.tap(addButton);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    expect(app.store.assignments, hasLength(1));
    expect(app.store.assignments.single.title, 'Machine Learning');
    expect(app.store.assignments.single.subject, 'Machine Learning');
    expect(app.store.assignments.single.faculty, 'Mr. Kumar');
    expect(app.store.assignments.single.type, 'Exam');
    expect(app.store.assignments.single.priority, 'high');
    expect(app.store.assignments.single.examTime, isEmpty);
    expect(app.store.assignments.single.classroom, '2211');
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing and changing type preserves saved time and room',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    final existing = task(
      id: 'edit_times',
      type: 'Assignment',
      classroom: '2201',
      startTime: '09:00',
      endTime: '10:00',
    );
    app.store.assignments
      ..clear()
      ..add(existing);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => app.showAssignmentSheet(context, a: existing),
            child: const Text('Edit existing'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Edit existing'));
    await tester.pumpAndSettle();
    expect(find.text('09:00 AM – 10:00 AM'), findsOneWidget);
    await tester.tap(find.text('Exam'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(existing.type, 'Exam');
    expect(existing.classroom, '2201');
    expect(existing.startTime, '09:00');
    expect(existing.endTime, '10:00');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Today’s Classes expands and collapses in place', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.classSchedules.clear();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (var index = 0; index < 4; index++) {
      app.store.addClassSchedule(ClassSchedule(
        id: 'today_$index',
        name: 'Class $index',
        classroom: 'Room $index',
        startMinutes: 9 * 60 + index * 60,
        endMinutes: 9 * 60 + index * 60 + 50,
        weekdays: [today.weekday],
        priority: ClassPriority.low,
        startDate: today,
        endDate: today.add(const Duration(days: 7)),
      ));
    }

    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
      body: SingleChildScrollView(child: app.TodayClassesCard()),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Class 0'), findsOneWidget);
    expect(find.text('Class 2'), findsOneWidget);
    expect(find.text('Class 3'), findsNothing);

    await tester.tap(find.text('View More'));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.text('Class 3'), findsOneWidget);
    expect(find.text('Show Less'), findsOneWidget);

    await tester.tap(find.text('Show Less'));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.text('Class 3'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Assignments filters one continuous card list and shows counts',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.assignments
      ..clear()
      ..add(task(id: 'assignment'))
      ..add(task(id: 'exam', title: 'Final Exam', type: 'Exam'))
      ..add(task(
          id: 'pending',
          title: 'Late Assignment',
          date: DateTime.now().subtract(const Duration(days: 1))))
      ..add(task(id: 'completed', title: 'Finished', done: true))
      ..add(task(
          id: 'completed_exam',
          title: 'Finished Exam',
          subject: 'Completed Exam Subject',
          type: 'Exam',
          done: true));
    app.assignmentsFilter.value = 'Assignment';

    await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(Brightness.dark),
        home: const Scaffold(body: app.AssignmentsPage())));
    await tester.pumpAndSettle();
    expect(find.text('Upcoming Assignments'), findsNothing);
    expect(find.text('Completed Assignments'), findsNothing);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('Upcoming'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('05'), findsOneWidget);
    expect(find.text('03'), findsOneWidget);
    expect(find.text('02'), findsOneWidget);
    expect(find.text('Machine Learning'), findsNWidgets(3));
    expect(find.text('Unit 3 Assignment'), findsNothing);
    expect(find.text('Final Exam'), findsNothing);
    final taskCard = tester.widget<app.Glass>(
        find.byKey(const ValueKey('assignment_card_assignment')));
    expect(taskCard.animatePress, isFalse);
    expect(taskCard.onTap, isNotNull);
    await tester.tap(find.byKey(const ValueKey('assignment_filter_Exam')));
    await tester.pumpAndSettle();
    expect(find.text('Completed Exams'), findsNothing);
    expect(find.text('Completed Exam Subject'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('assignment_filter_Assignment')));
    await tester.pumpAndSettle();
    expect(find.text('Completed Exams'), findsNothing);
    expect(find.text('Completed Exam Subject'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('assignment_filter_All')));
    await tester.pumpAndSettle();
    expect(find.text('Upcoming Exams'), findsNothing);
    expect(find.text('Completed'), findsNWidgets(2));
    expect(find.text('Final Exam'), findsNothing);

    final markAssignmentComplete = find.descendant(
      of: find.byKey(const ValueKey('assignment_card_assignment')),
      matching: find.byTooltip('Mark complete'),
    );
    await tester.tap(markAssignmentComplete);
    await tester.pumpAndSettle();
    expect(
        app.store.assignments
            .firstWhere((item) => item.id == 'assignment')
            .done,
        isTrue);
    final reset = find.descendant(
      of: find.byKey(const ValueKey('assignment_card_assignment')),
      matching: find.byTooltip('Reset completion'),
    );
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(
        app.store.assignments
            .firstWhere((item) => item.id == 'assignment')
            .done,
        isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(
        theme: app.buildTheme(Brightness.light),
        home: const Scaffold(body: app.AssignmentsPage())));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('single task appears without a completed parent section',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.assignments
      ..clear()
      ..add(task(id: 'active_assignment'));
    app.assignmentsFilter.value = 'Assignment';
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: app.AssignmentsPage())));
    await tester.pumpAndSettle();
    expect(find.text('Machine Learning'), findsOneWidget);
    expect(find.text('Upcoming Assignments'), findsNothing);
    expect(find.text('Completed Assignments'), findsNothing);
    expect(find.text('Completed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long subject and faculty names wrap without truncation',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    const subject = 'Advanced Computational Mathematics and Applied Statistics';
    const faculty =
        'Professor Rashidul Haque Department of Quantitative Research';
    app.store.assignments
      ..clear()
      ..add(task(
        id: 'long_names',
        subject: subject,
        faculty: faculty,
      ));
    app.assignmentsFilter.value = 'Assignment';

    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: app.AssignmentsPage())));
    await tester.pumpAndSettle();

    expect(find.text(subject), findsOneWidget);
    expect(find.text('·  $faculty'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('assignment swipe still deletes its saved record',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.assignments
      ..clear()
      ..add(task(id: 'swipe_delete'));
    app.assignmentsFilter.value = 'Assignment';

    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: app.AssignmentsPage())));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Machine Learning'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(app.store.assignments, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
