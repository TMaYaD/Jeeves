/// Widget test: a long Close Day warning must not push the button off the
/// screen.
///
/// The warning grows with the number of Outcomes whose typed duration was not
/// saved. It is capped and scrolls within the space above the button, so the
/// day can always be finished: the button stays on screen however long the
/// warning is.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/screens/shutdown/steps/close_day_step.dart';
import 'package:jeeves/services/notification_service.dart';

import '../../test_helpers.dart';

/// A Close Day that reports many Outcomes whose time was not saved.
class _ManyUnsavedDurations extends EveningShutdownNotifier {
  @override
  Future<CloseDayResult> closeDay({
    DateTime? now,
    String? sessionId,
    bool requireCompletedSurface = false,
  }) async {
    return CloseDayResult(
      unsavedDurations: {
        for (var i = 0; i < 30; i++) 't$i': 'Outcome $i',
      },
    );
  }
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a long warning keeps the Close Day button on screen',
      (tester) async {
    final db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final container = ProviderContainer(
      overrides: [
        eveningShutdownProvider.overrideWith(_ManyUnsavedDurations.new),
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
      ],
    );
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/shutdown-close-day',
      routes: [
        GoRoute(
          path: '/shutdown-close-day',
          builder: (_, _) => const CloseDayStep(),
        ),
      ],
    );

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    // Past the entrance animation (1600ms), so the button takes taps.
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump();

    await tester.tap(find.text('Close Day'));
    await tester.pump();
    await tester.pump();

    final warning = find.textContaining('The time for');
    expect(warning, findsOneWidget,
        reason: 'the warning names the Outcomes whose time was not saved');
    expect(tester.takeException(), isNull,
        reason: 'the warning does not overflow the screen');

    final scrollView = find.byType(SingleChildScrollView);
    expect(scrollView, findsOneWidget);
    expect(
      tester.getRect(warning).height,
      greaterThan(tester.getRect(scrollView).height),
      reason: 'the warning scrolls within the space above the button',
    );

    final button = find.text('Close Day');
    expect(button, findsOneWidget);
    expect(tester.getRect(button).bottom, lessThanOrEqualTo(600),
        reason: 'the button is still on screen, so the day can be finished');

    // Unmount before the entrance animation leaves a pending timer behind.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
