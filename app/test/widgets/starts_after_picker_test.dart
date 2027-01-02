/// The "Starts after" list (issue #1334): what it offers, and what Save and
/// Undo write.
library;

import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/starts_after_picker.dart';

import '../helpers/settle.dart';
import '../helpers/starts_after_helpers.dart';
import '../test_helpers.dart';

/// Fails the next link written, then lets writes through.
class _FailOnce extends QueryInterceptor {
  bool armed = false;

  @override
  Future<int> runInsert(
      QueryExecutor executor, String statement, List<Object?> args) {
    if (armed && statement.contains('outcome_starts_after')) {
      armed = false;
      throw StateError('the store refused');
    }
    return super.runInsert(executor, statement, args);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late _FailOnce fail;
  late GtdDatabase db;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    fail = _FailOnce();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(fail));
    await seedMoveHouse(db);
  });
  tearDown(() async => db.close());

  Future<void> open(WidgetTester tester, String outcomeId,
      {Size size = const Size(390, 900)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => chooseStartsAfter(context, ref,
                  projectId: 'house', outcomeId: outcomeId),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await drainRealAsync(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await drainRealAsync(tester);
  }

  Future<List<String>> links(WidgetTester tester) async =>
      (await tester.runAsync(() => storedLinks(db)))!;

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Finder option(String id) => find.byKey(Key('starts_after_option_$id'));
  Finder save() => find.byKey(const Key('starts_after_save'));

  testWidgets('offers the open Outcomes that do not already come after',
      (tester) async {
    await seedLink(db, 'van', 'quotes');
    await seedLink(db, 'keys', 'van');
    await open(tester, 'van');

    expect(find.text('Starts after'), findsOneWidget);
    expect(find.text('What must finish before Book the van'), findsOneWidget);
    expect(option('quotes'), findsOneWidget);
    expect(option('pack'), findsOneWidget);
    expect(option('van'), findsNothing);
    expect(option('keys'), findsNothing);
    expect(tester.widget<CheckboxListTile>(option('quotes')).value, isTrue);
    expect(find.text('On Next'), findsNWidgets(2));
    await leave(tester);
  });

  testWidgets('Save writes the ticks and says so, and Undo takes them back',
      (tester) async {
    await open(tester, 'keys');
    await tap(tester, option('van'));
    await tap(tester, option('pack'));
    await tap(tester, save());

    expect(await links(tester), ['keys>pack', 'keys>van']);
    expect(
        find.text('Hand over the keys starts after Pack and Book the van'),
        findsOneWidget);

    await tap(tester, find.text('Undo'));
    expect(await links(tester), isEmpty);
    await leave(tester);
  });

  testWidgets('Save without a change says nothing', (tester) async {
    await seedLink(db, 'keys', 'van');
    await open(tester, 'keys');
    await tap(tester, save());

    expect(find.byType(SnackBar), findsNothing);
    expect(await links(tester), ['keys>van']);
    await leave(tester);
  });

  testWidgets('with nothing to offer it says why and only closes',
      (tester) async {
    await seedLink(db, 'pack', 'quotes');
    await seedLink(db, 'van', 'quotes');
    await seedLink(db, 'keys', 'van');
    await open(tester, 'quotes');

    expect(
        find.text('Every other Outcome in Move house already comes after '
            'Get quotes.'),
        findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    expect(save(), findsNothing);
    await leave(tester);
  });

  testWidgets('a save that fails changes nothing and can be tried again',
      (tester) async {
    await open(tester, 'keys');
    await tap(tester, option('van'));
    fail.armed = true;
    await tap(tester, save());

    expect(find.text('That change was not saved. Nothing was altered.'),
        findsOneWidget);
    expect(await links(tester), isEmpty);

    await tap(tester, find.text('Try again'));
    expect(await links(tester), ['keys>van']);
    await leave(tester);
  });

  testWidgets('is a sheet when narrow and a card from 840', (tester) async {
    await open(tester, 'keys');
    expect(find.byKey(const Key('picker_card')), findsNothing);
    await tap(tester, find.text('Cancel'));
    await leave(tester);

    await open(tester, 'keys', size: const Size(840, 900));
    expect(find.byKey(const Key('picker_card')), findsOneWidget);
    await leave(tester);
  });
}
