import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_layout.dart';
import 'package:jeeves/providers/clarify_layout_provider.dart';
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

/// Pumps the real Settings screen so the clarify layout options is exercised in the
/// widget tree it actually ships in.
///
/// [initialLayout] seeds the persisted preference before the screen builds.
Future<ProviderContainer> _pumpSettings(
  WidgetTester tester, {
  ClarifyLayout? initialLayout,
}) async {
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
  if (initialLayout != null) {
    await container
        .read(clarifyLayoutProvider.notifier)
        .setLayout(initialLayout);
  }

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: SettingsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Finder option(ClarifyLayout layout) =>
      find.byKey(Key('clarify_layout_option_${layout.name}'));

  Future<void> show(WidgetTester tester, ClarifyLayout layout) async {
    await tester.scrollUntilVisible(option(layout), 200);
    await tester.ensureVisible(option(layout));
    await tester.pumpAndSettle();
  }

  group('Settings — clarify layout', () {
    testWidgets('offers both layouts, guided by default', (tester) async {
      final container = await _pumpSettings(tester);
      await show(tester, ClarifyLayout.guided);

      expect(find.text('One question at a time'), findsOneWidget);
      expect(find.text('Jeeves asks, you answer.'), findsOneWidget);
      expect(find.text('All on one screen'), findsOneWidget);
      expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);
    });

    testWidgets('marks only the active layout as selected', (tester) async {
      await _pumpSettings(tester);
      await show(tester, ClarifyLayout.guided);

      ListTile tile(ClarifyLayout layout) =>
          tester.widget<ListTile>(option(layout));
      expect(tile(ClarifyLayout.guided).selected, isTrue);
      expect(tile(ClarifyLayout.allOnOneScreen).selected, isFalse);

      await show(tester, ClarifyLayout.allOnOneScreen);
      await tester.tap(option(ClarifyLayout.allOnOneScreen));
      await tester.pumpAndSettle();
      expect(tile(ClarifyLayout.guided).selected, isFalse);
      expect(tile(ClarifyLayout.allOnOneScreen).selected, isTrue);
    });

    testWidgets('picking All on one screen persists the layout',
        (tester) async {
      final container = await _pumpSettings(tester);
      await show(tester, ClarifyLayout.allOnOneScreen);
      await tester.tap(option(ClarifyLayout.allOnOneScreen));
      await tester.pumpAndSettle();

      expect(
          container.read(clarifyLayoutProvider), ClarifyLayout.allOnOneScreen);
      expect(
        container
            .read(syncedPreferencesProvider)
            .asData!
            .value
            .get<String>('clarify_layout'),
        'allOnOneScreen',
      );
    });

    testWidgets('switching back to guided persists the layout',
        (tester) async {
      final container = await _pumpSettings(tester,
          initialLayout: ClarifyLayout.allOnOneScreen);
      await show(tester, ClarifyLayout.guided);
      await tester.tap(option(ClarifyLayout.guided));
      await tester.pumpAndSettle();

      expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);
      expect(
        container
            .read(syncedPreferencesProvider)
            .asData!
            .value
            .get<String>('clarify_layout'),
        'guided',
      );
    });
  });
}
