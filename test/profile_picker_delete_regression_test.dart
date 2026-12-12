import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

class _PendingFilePicker extends FilePicker {
  final Completer<FilePickerResult?> result = Completer<FilePickerResult?>();
  int launches = 0;
  bool? requestedWithData;
  Object? failure;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) {
    launches++;
    requestedWithData = withData;
    if (failure != null) return Future<FilePickerResult?>.error(failure!);
    return result.future;
  }
}

Future<void> _pumpProfile(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    theme: app.buildTheme(Brightness.dark),
    home: const app.MyProfilePage(),
  ));
  await tester.pumpAndSettle();
}

bool _profileCanPop(WidgetTester tester) => tester
    .widget<PopScope<dynamic>>(
      find.byWidgetPredicate((widget) => widget is PopScope),
    )
    .canPop;

Future<String> _seedProfileImage(WidgetTester tester) async {
  final directory = await tester.runAsync(
    () => Directory.systemTemp.createTemp('studyflow_profile_regression_'),
  );
  expect(directory, isNotNull);
  final tempDirectory = directory!;
  addTearDown(
      () => tester.runAsync(() => tempDirectory.delete(recursive: true)));
  final bytes = File('assets/images/developer_profile.png').readAsBytesSync();
  final managedDirectory =
      Directory('${tempDirectory.path}/studyflow_profile_images');
  await tester.runAsync(() => managedDirectory.create(recursive: true));
  final path = '${managedDirectory.path}/profile_test.png';
  await tester.runAsync(() => File(path).writeAsBytes(bytes, flush: true));
  expect(
    await app.store.saveProfile(
      displayName: 'StudyFlow Student',
      imagePath: path,
      dateOfBirth: '2001-04-05',
      email: 'student@example.com',
      bio: 'Keep learning.',
    ),
    isTrue,
  );
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await app.store.load();
    app.store.profileImagePath = null;
    FilePicker.platform = _PendingFilePicker();
  });

  testWidgets('picker stays on profile while opening and handles cancellation',
      (tester) async {
    final originalPath = await _seedProfileImage(tester);
    final picker = FilePicker.platform as _PendingFilePicker;
    await _pumpProfile(tester);

    final changePhoto = find.widgetWithText(OutlinedButton, 'Change photo');
    await tester.tap(changePhoto);
    await tester.pump();

    expect(picker.launches, 1);
    expect(picker.requestedWithData, isFalse);
    expect(_profileCanPop(tester), isFalse);
    expect(tester.widget<OutlinedButton>(changePhoto).onPressed, isNull);

    picker.result.complete(null);
    await tester.pumpAndSettle();

    expect(find.text('My Profile'), findsOneWidget);
    expect(app.store.profileImagePath, originalPath);
    expect(picker.launches, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picker errors leave the current profile image and page intact',
      (tester) async {
    final originalPath = await _seedProfileImage(tester);
    final picker = FilePicker.platform as _PendingFilePicker;
    await _pumpProfile(tester);
    picker.failure = PlatformException(code: 'permission_denied');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Change photo'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(picker.launches, 1);
    expect(find.text('My Profile'), findsOneWidget);
    expect(app.store.profileImagePath, originalPath);
    expect(find.text("Couldn't read that image. Choose another file."),
        findsOneWidget);
    expect(_profileCanPop(tester), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('photo removal confirms, persists and preserves profile details',
      (tester) async {
    final originalPath = await _seedProfileImage(tester);
    const pathProviderChannel =
        MethodChannel('plugins.flutter.io/path_provider');
    var supportPathRequested = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        supportPathRequested = true;
        return File(originalPath).parent.parent.path;
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null));
    await _pumpProfile(tester);
    expect(find.byTooltip('Remove photo'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove photo'));
    await tester.pumpAndSettle();
    expect(find.text('Remove profile photo?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(app.store.profileImagePath, originalPath);
    expect(find.byTooltip('Remove photo'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Remove'));
    await tester.pump();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump(const Duration(milliseconds: 400));

    expect(app.store.profileImagePath, isNull);
    expect(supportPathRequested, isTrue);
    expect(find.byTooltip('Remove photo'), findsNothing);
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);

    final restarted = app.Store();
    await restarted.load();
    expect(restarted.profileImagePath, isNull);
    expect(restarted.profileDisplayName, 'StudyFlow Student');
    expect(restarted.profileDateOfBirth, '2001-04-05');
    expect(restarted.profileEmail, 'student@example.com');
    expect(restarted.profileBio, 'Keep learning.');
    expect(tester.takeException(), isNull);
  });
}
