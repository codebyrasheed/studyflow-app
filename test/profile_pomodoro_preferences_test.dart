import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('new Pomodoro preferences use the updated defaults', () async {
    SharedPreferences.setMockInitialValues({});
    final store = app.Store();
    await store.load();

    expect(store.pomoCfg, {'focus': 3600, 'short': 900, 'cycles': 5});
  });

  test('saved Pomodoro preferences survive loading unchanged', () async {
    SharedPreferences.setMockInitialValues({
      'pomoCfg': jsonEncode({
        'focusSec': 1500,
        'shortSec': 300,
        'cycles': 3,
      }),
    });
    final store = app.Store();
    await store.load();

    expect(store.pomoCfg, {'focus': 1500, 'short': 300, 'cycles': 3});
  });

  test('profile bio is backward compatible and persists locally', () async {
    SharedPreferences.setMockInitialValues({
      'userProfile': jsonEncode({
        'name': 'Rabiya',
        'image': null,
        'dob': '',
        'email': '',
      }),
    });
    final store = app.Store();
    await store.load();
    expect(store.profileBio, isEmpty);

    expect(
      await store.saveProfile(
        displayName: store.profileDisplayName,
        imagePath: null,
        dateOfBirth: '',
        email: '',
        bio: 'Learning one day at a time.',
      ),
      isTrue,
    );
    final restarted = app.Store();
    await restarted.load();
    expect(restarted.profileDisplayName, 'Rabiya');
    expect(restarted.profileBio, 'Learning one day at a time.');
  });
}
