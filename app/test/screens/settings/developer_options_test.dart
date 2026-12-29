import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

Future<void> _pumpSettings(WidgetTester tester) async {
  final db = GtdDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      nudgeBoundaryTickProvider.overrideWithValue(0),
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(_StubNotificationService()),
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

Future<void> _tapJeeves(WidgetTester tester, int times) async {
  await tester.scrollUntilVisible(
    find.byKey(const Key('about_jeeves_name')),
    200,
  );
  // Built is not the same as on screen: bring the name fully into view.
  await tester.ensureVisible(find.byKey(const Key('about_jeeves_name')));
  await tester.pumpAndSettle();
  for (var i = 0; i < times; i++) {
    await tester.tap(find.byKey(const Key('about_jeeves_name')));
  }
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Settings — hidden developer options', () {
    const exportTile = Key('developer_options_export_tile');

    testWidgets('are hidden until the Jeeves name is tapped', (tester) async {
      await _pumpSettings(tester);
      expect(find.byKey(exportTile), findsNothing);
      expect(find.text('DEVELOPER OPTIONS'), findsNothing);
    });

    testWidgets('stay hidden below seven taps', (tester) async {
      await _pumpSettings(tester);
      await _tapJeeves(tester, 6);
      expect(find.byKey(exportTile), findsNothing);
    });

    testWidgets('unlock on the seventh tap, revealing Export data',
        (tester) async {
      await _pumpSettings(tester);
      await _tapJeeves(tester, 7);

      await tester.scrollUntilVisible(find.byKey(exportTile), 200);
      expect(find.byKey(exportTile), findsOneWidget);
      expect(find.text('DEVELOPER OPTIONS'), findsOneWidget);
    });

    testWidgets('the Outcome suggestion check is hidden until unlocked',
        (tester) async {
      const checkTile = Key('outcome_suggestion_check_tile');
      await _pumpSettings(tester);
      expect(find.byKey(checkTile), findsNothing);

      await _tapJeeves(tester, 7);

      await tester.scrollUntilVisible(find.byKey(checkTile), 200);
      expect(find.byKey(checkTile), findsOneWidget);
      expect(find.text('Check Outcome suggestions'), findsOneWidget);
    });
  });
}
