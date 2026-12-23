import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_on_device_model.dart';
import '../../test_helpers.dart';

class _StubNotificationService extends NotificationService {
  _StubNotificationService() : super.forTesting();

  @override
  Future<bool> areNotificationsAllowed() async => true;

  @override
  Future<void> cancelReminder(int id) async {}

  @override
  Future<void> cancelAll() async {}
}

const _disclosure =
    'Outcome suggestions are made on this phone by its built-in model. '
    'Google receives usage figures, such as speed and errors.';

Future<void> _pumpSettings(
  WidgetTester tester,
  FakeOnDeviceModel model,
) async {
  final db = GtdDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      nudgeBoundaryTickProvider.overrideWithValue(0),
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(_StubNotificationService()),
      onDeviceModelProvider.overrideWithValue(model),
    ],
  );
  addTearDown(container.dispose);
  await container.read(syncedPreferencesProvider.future);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: SettingsScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Settings — what the built-in model is told about', () {
    testWidgets('a ready model shows the disclosure under Clarify',
        (tester) async {
      await _pumpSettings(tester, FakeOnDeviceModel(ready: true));

      await tester.scrollUntilVisible(
        find.byKey(const Key('outcome_suggestion_disclosure')),
        200,
      );
      expect(find.byKey(const Key('outcome_suggestion_disclosure')),
          findsOneWidget);
      expect(find.text(_disclosure), findsOneWidget);
    });

    testWidgets('a phone without the model is told nothing', (tester) async {
      await _pumpSettings(tester, FakeOnDeviceModel(ready: false));

      await tester.scrollUntilVisible(
        find.byKey(const Key('clarify_mode_tile')),
        200,
      );
      expect(find.byKey(const Key('outcome_suggestion_disclosure')),
          findsNothing);
      expect(find.text(_disclosure), findsNothing);
    });
  });
}
