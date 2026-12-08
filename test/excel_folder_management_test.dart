import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shared Tools Hub preference persists through the app Store', () async {
    SharedPreferences.setMockInitialValues({'toolsHubHorizontal': false});
    final store = app.Store();
    await store.load();

    store.setToolsHubHorizontal(true);
    await Future<void>.delayed(Duration.zero);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('toolsHubHorizontal'), isTrue);
  });
}
