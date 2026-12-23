/// Shared harness for the record-surface screen tests (Done, Trash).
///
/// Both screens are thin [GtdListScreen] wrappers over a Label-filtered DAO
/// stream, so their tests share the same wiring: an in-memory database, a
/// clarified seed row, and a two-route router (the surface under test plus a
/// stub task-detail route for tap-through asserts).
library;

// `Value` only: drift's DSL also exports a `Column`, which would make the
// Flutter one below ambiguous.
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/screens/common/filtered_scaffold.dart';

const _userId = 'local';

GtdDatabase openInMemoryDb() => GtdDatabase(NativeDatabase.memory());

/// A Label filter that starts with [seed] selected but is otherwise the real
/// one, so the surface under test can still clear it.
class _SeededTagFilterNotifier extends TagFilterNotifier {
  _SeededTagFilterNotifier(this._seed);

  final Set<String> _seed;

  @override
  Set<String> build() => _seed;
}

/// Inserts a clarified, active todo — the neutral starting state the
/// record-surface tests mutate into done/trashed via DAO calls.
Future<void> insertClarifiedTodo(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now().toUtc();
  await db.into(db.todos).insert(TodosCompanion(
    id: Value(id),
    title: Value(title),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

/// Inserts a context Label, so a surface's list can be narrowed by it.
Future<void> insertContextTag(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: const Value('context'),
    userId: const Value(_userId),
  ));
}

/// Builds a record-surface [screen] hosted at [path], with a stub
/// `/task/:id` route that renders `Detail <id>` for tap-through asserts.
///
/// The surface is hosted in the shell's own page frame, [FilteredScaffold], so
/// the active-filter strip comes from the frame the shell gives it rather
/// than from a strip the screen draws itself. [filtered] is false for the
/// Folder page, which the shell hosts unfiltered.
///
/// [selectedTagIds] seeds the Label filter, so the surface under test starts
/// with those Labels narrowing its list.
Widget buildRecordSurfaceApp(
  GtdDatabase db, {
  required String path,
  required Widget screen,
  Set<String> selectedTagIds = const {},
  bool filtered = true,
}) {
  final router = GoRouter(
    initialLocation: path,
    routes: [
      GoRoute(
        path: path,
        builder: (_, _) => FilteredScaffold(
          filtered: filtered,
          appBarBuilder: (_) => AppBar(),
          bodyBuilder: (context, activeFilterBar) => Column(
            children: [activeFilterBar, Expanded(child: screen)],
          ),
        ),
      ),
      GoRoute(
        path: '/task/:id',
        builder: (context, state) => Scaffold(
          body: Text('Detail ${state.pathParameters['id']}'),
        ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      tagFilterProvider
          .overrideWith(() => _SeededTagFilterNotifier(selectedTagIds)),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

/// Unmounts the screen so the streaming providers dispose — and their drift
/// stream-close timers fire — before the test framework's end-of-test
/// pending-timer invariant check runs.
Future<void> disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}
