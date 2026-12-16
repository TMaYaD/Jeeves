/// Choosing how often a Sublist is reviewed (issue #1306).
///
/// The Sublists list says how often each Sublist is reviewed, and the
/// Sublist's "Review" action opens the dialog that sets it. What the user
/// picks is stored, so the Weekly Review can leave a Sublist out when it is
/// not due.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/common/tag_management_sheet.dart';
import 'package:jeeves/screens/tag_management/sublist_review_frequency_dialog.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers.dart';

class _MockAuthNotifier extends AuthNotifier {
  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call
}

/// A stand-in for the synced preferences that keeps the values in memory, so
/// the test can read back what the frequency was written as.
class _FakeSyncedPreferences extends SyncedPreferencesNotifier {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  Future<SyncedPreferences> build() async => SyncedPreferences(Map.of(values));

  @override
  Future<void> set(String key, dynamic value) async {
    values[key] = value;
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }
}

/// Synced preferences that arrive when the test says so.
///
/// The dialog reads the Sublist's frequency from them, and it can open
/// before they are there.
class _LateSyncedPreferences extends SyncedPreferencesNotifier {
  final Completer<SyncedPreferences> _arrival =
      Completer<SyncedPreferences>();
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  Future<SyncedPreferences> build() => _arrival.future;

  @override
  Future<void> set(String key, dynamic value) async {
    values[key] = value;
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }

  @override
  Future<void> setMany(Map<String, dynamic> entries) async {
    values.addAll(entries);
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }

  /// The preferences arrive now, holding what [stored] holds.
  void arrive(Map<String, dynamic> stored) =>
      _arrival.complete(SyncedPreferences(Map.of(stored)));
}

/// Synced preferences whose writes fail, so the test can see what the dialog
/// does when the frequency does not land.
class _FailingSyncedPreferences extends SyncedPreferencesNotifier {
  @override
  Future<SyncedPreferences> build() async => const SyncedPreferences({});

  @override
  Future<void> set(String key, dynamic value) async {
    throw StateError('the preference write failed');
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  late GtdDatabase db;
  late _FakeSyncedPreferences preferences;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
    preferences = _FakeSyncedPreferences();
  });
  tearDown(() => db.close());

  Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('sublist'),
          userId: const Value('test-user'),
        ),
      );

  Future<void> folder(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('project'),
          userId: const Value('test-user'),
        ),
      );

  /// The app with the Sublists list.
  Widget buildApp() {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        syncedPreferencesProvider.overrideWith(() => preferences),
        authTokenProvider.overrideWith(() => _MockAuthNotifier()),
      ],
      child: const MaterialApp(
        home: TagManagementScreen(kind: TagManagementKind.sublists),
      ),
    );
  }

  /// Takes the widget tree down, so the database streams it holds are
  /// cancelled and settled before the test ends.
  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  /// Opens the Sublist's sheet, and its Review dialog.
  Future<void> openReviewDialog(WidgetTester tester, String id) async {
    await tester.tap(find.byKey(Key('tag_management_row_$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tag_review_frequency')));
    await tester.pumpAndSettle();
  }

  group('how often a Sublist is reviewed', () {
    testWidgets('a Sublist nobody has said otherwise is reviewed weekly', (
      tester,
    ) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      expect(find.text('Reviewed weekly'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('choosing every four weeks stores it, and the row says so', (
      tester,
    ) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await openReviewDialog(tester, 's1');
      await tester.tap(find.text('Every N weeks'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('sublist_review_weeks_field')),
        '4',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(preferences.values[sublistReviewEveryWeeksKey('s1')], 4);
      expect(find.text('Reviewed every 4 weeks'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('choosing never stores it, and the row says so', (
      tester,
    ) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await openReviewDialog(tester, 's1');
      await tester.tap(find.text('Never'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(preferences.values[sublistReviewEveryWeeksKey('s1')],
          kSublistReviewNever);
      expect(find.text('Never reviewed. Browse only.'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('cancelling stores nothing', (tester) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await openReviewDialog(tester, 's1');
      await tester.tap(find.text('Every N weeks'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('sublist_review_weeks_field')),
        '4',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(preferences.values.containsKey(sublistReviewEveryWeeksKey('s1')),
          isFalse);
      expect(find.text('Reviewed weekly'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('an interval outside 2 to 52 weeks cannot be saved', (
      tester,
    ) async {
      await sublist('s1', 'Books');

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await openReviewDialog(tester, 's1');
      await tester.tap(find.text('Every N weeks'));
      await tester.pumpAndSettle();

      for (final weeks in ['1', '53']) {
        await tester.enterText(
          find.byKey(const Key('sublist_review_weeks_field')),
          weeks,
        );
        await tester.pumpAndSettle();

        final save = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Save'),
        );
        expect(save.onPressed, isNull,
            reason: '$weeks weeks is not an interval the app can hold');
      }

      expect(preferences.values.containsKey(sublistReviewEveryWeeksKey('s1')),
          isFalse);
      await dispose(tester);
    });

    testWidgets('the dialog opens on the frequency the Sublist has', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      preferences.values[sublistReviewEveryWeeksKey('s1')] = 4;

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await openReviewDialog(tester, 's1');

      expect(
        tester
            .widget<TextField>(find.byKey(const Key('sublist_review_weeks_field')))
            .controller
            ?.text,
        '4',
        reason: 'the Sublist\'s own interval is what the dialog offers',
      );
      await dispose(tester);
    });

    testWidgets('a choice the user made is kept when the preferences arrive late', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      final sublistTag = (await db.tagDao.getTagsByIds({'s1'})).first;
      final arriving = _LateSyncedPreferences();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            syncedPreferencesProvider.overrideWith(() => arriving),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        SublistReviewFrequencyDialog(tag: sublistTag),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Never'));
      await tester.pumpAndSettle();

      // The preferences arrive now, holding an interval of four weeks.
      arriving.arrive({sublistReviewEveryWeeksKey('s1'): 4});
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextField>(find.byKey(const Key('sublist_review_weeks_field')))
            .controller
            ?.text,
        isEmpty,
        reason: 'the stored frequency does not overrule the user\'s choice',
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(arriving.values[sublistReviewEveryWeeksKey('s1')],
          kSublistReviewNever);
      await dispose(tester);
    });

    testWidgets('the stored frequency is not overwritten before it is read', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      final sublistTag = (await db.tagDao.getTagsByIds({'s1'})).first;
      final arriving = _LateSyncedPreferences();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            syncedPreferencesProvider.overrideWith(() => arriving),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        SublistReviewFrequencyDialog(tag: sublistTag),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final save = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Save'),
      );
      expect(save.onPressed, isNull,
          reason: 'the dialog has not read the stored frequency yet, so it '
              'cannot say what it would overwrite');

      // The preferences arrive now, holding "never".
      arriving.arrive({sublistReviewEveryWeeksKey('s1'): kSublistReviewNever});
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(arriving.values[sublistReviewEveryWeeksKey('s1')],
          kSublistReviewNever,
          reason: 'the stored frequency is the one the dialog writes back');
      await dispose(tester);
    });

    testWidgets('a failed save is reported, and the dialog stays open', (
      tester,
    ) async {
      await sublist('s1', 'Books');
      final sublistTag = (await db.tagDao.getTagsByIds({'s1'})).first;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            syncedPreferencesProvider
                .overrideWith(() => _FailingSyncedPreferences()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) =>
                        SublistReviewFrequencyDialog(tag: sublistTag),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(find.text('Could not save the review frequency.'),
          findsOneWidget);
      expect(find.byType(SublistReviewFrequencyDialog), findsOneWidget,
          reason: 'the choice is still in the dialog, so it can be saved '
              'again');
      await dispose(tester);
    });

    testWidgets("a Folder's sheet has no Review action", (tester) async {
      await folder('f1', 'Work');
      final folderTag = (await db.tagDao.getTagsByIds({'f1'})).first;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            syncedPreferencesProvider.overrideWith(() => preferences),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => TagManagementSheet(tag: folderTag),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tag_review_frequency')), findsNothing);
      expect(find.text('Review'), findsNothing);
      await dispose(tester);
    });
  });
}
