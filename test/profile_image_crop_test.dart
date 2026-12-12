import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

Future<ui.Image> _stripedImage(
    {required int width, required int height}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final colors = [Colors.red, Colors.green, Colors.blue, Colors.yellow];
  final horizontal = width >= height;
  final extent = horizontal ? width : height;
  for (var i = 0; i < colors.length; i++) {
    final start = extent * i / colors.length;
    final end = extent * (i + 1) / colors.length;
    final rect = horizontal
        ? Rect.fromLTRB(start, 0, end, height.toDouble())
        : Rect.fromLTRB(0, start, width.toDouble(), end);
    canvas.drawRect(rect, Paint()..color = colors[i]);
  }
  return recorder.endRecording().toImage(width, height);
}

Future<Uint8List> _confirmCrop(
  WidgetTester tester,
  ui.Image source,
) async {
  Uint8List? result;
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async {
              result = await showDialog<Uint8List>(
                context: context,
                builder: (_) => app.ProfileImageCropDialog(image: source),
              );
            },
            child: const Text('Open crop editor'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Open crop editor'));
  await tester.pumpAndSettle();
  expect(find.byType(app.ProfileImageCropDialog), findsOneWidget);
  final usePhoto = find.ancestor(
    of: find.text('Use photo'),
    matching: find.byType(FilledButton),
  );
  expect(usePhoto.hitTestable(), findsOneWidget);
  await tester.tap(usePhoto);
  await tester.pump();
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await tester.pumpAndSettle();
  expect(find.byType(app.ProfileImageCropDialog), findsNothing);
  expect(result, isNotNull);
  return result!;
}

Future<Color> _pixel(ui.Image image, int x, int y) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final offset = (y * image.width + x) * 4;
  return Color.fromARGB(
    data!.getUint8(offset + 3),
    data.getUint8(offset),
    data.getUint8(offset + 1),
    data.getUint8(offset + 2),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final dimensions in [
    (width: 320, height: 160, sampleA: (64, 256), sampleB: (448, 256)),
    (width: 160, height: 320, sampleA: (256, 64), sampleB: (256, 448)),
  ]) {
    testWidgets(
        'profile crop preserves a centered square from ${dimensions.width}x${dimensions.height}',
        (tester) async {
      final source = await _stripedImage(
        width: dimensions.width,
        height: dimensions.height,
      );
      final bytes = await _confirmCrop(tester, source);
      source.dispose();

      await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(bytes);
        final cropped = (await codec.getNextFrame()).image;
        codec.dispose();
        expect(cropped.width, 512);
        expect(cropped.height, 512);
        expect(
          (await _pixel(cropped, dimensions.sampleA.$1, dimensions.sampleA.$2))
              .toARGB32(),
          Colors.green.toARGB32(),
        );
        expect(
          (await _pixel(cropped, dimensions.sampleB.$1, dimensions.sampleB.$2))
              .toARGB32(),
          Colors.blue.toARGB32(),
        );
        cropped.dispose();
      });

      if (dimensions.width > dimensions.height) {
        SharedPreferences.setMockInitialValues({});
        await app.store.load();
        final directory = await tester.runAsync(
          () => Directory.systemTemp.createTemp('studyflow_profile_crop_test_'),
        );
        addTearDown(
            () => tester.runAsync(() => directory!.delete(recursive: true)));
        expect(directory, isNotNull);
        final path = '${directory!.path}/profile_crop.png';
        await tester
            .runAsync(() => File(path).writeAsBytes(bytes, flush: true));
        expect(
          await app.store.saveProfile(
            displayName: app.store.profileDisplayName,
            imagePath: path,
            dateOfBirth: app.store.profileDateOfBirth,
            email: app.store.profileEmail,
            bio: app.store.profileBio,
          ),
          isTrue,
        );

        final restarted = app.Store();
        await restarted.load();
        expect(restarted.profileImagePath, path);
        expect(
            await tester
                .runAsync(() => File(restarted.profileImagePath!).exists()),
            isTrue);
        app.store.profileImagePath = restarted.profileImagePath;
        app.store.notifyListeners();

        await tester.pumpWidget(MaterialApp(
          theme: app.buildTheme(Brightness.dark),
          home: const app.MyProfilePage(),
        ));
        await tester.pump();
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pumpAndSettle();
        final avatarImage = tester.widgetList<Image>(find.byType(Image)).single;
        expect(avatarImage.fit, BoxFit.cover);
        expect(
          find.ancestor(
            of: find.byWidget(avatarImage),
            matching: find.byType(ClipOval),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });
  }
}
