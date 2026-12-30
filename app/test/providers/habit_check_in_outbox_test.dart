/// The Check-in outbox drainer and the zone its platform callbacks arrive in.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habit_check_in_outbox.dart';

import '../test_helpers.dart';

/// A session restore that fails, as one does while the Linux keyring is shut.
/// An [Error], which Riverpod does not retry.
class _FailedRestore extends AuthNotifier {
  @override
  Future<String?> build() async => throw StateError('restore failed');
}

void main() {
  setUpAll(configureSqliteForTests);

  // A test runs in an error zone of its own, and a platform event arrives in
  // the root one. Dart hands a failed future to no listener in another error
  // zone, and reports it as uncaught instead.
  testWidgets(
      'a resume reported from the root zone, after a failed restore, leaks '
      'no error', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final db = GtdDatabase(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      authTokenProvider.overrideWith(_FailedRestore.new),
    ]);
    container.read(habitCheckInOutboxDrainerProvider);
    await tester.pump();

    Zone.root.run(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pump();

    expect(tester.takeException(), isNull);
    container.dispose();
    await tester.runAsync(db.close);
  });
}
