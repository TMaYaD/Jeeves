/// Widget tests for [ClarifyCard]'s routing behaviour.
///
/// The `nextActionDialog` opt-out is per-shape (#689). On a **Capture** the
/// default-on modifier is left in place: the Outcome and its Action are
/// distinct, so the user gets to say what the physical next step is. The
/// dialog opens seeded with the title mirror, so accepting it unchanged
/// reproduces the pre-#689 result and the row is never actionless on Next.
/// On an **Outcome** the card still excepts it (`if (!_isCapture)`) and Next
/// stays a one-tap route, with the title-as-action coupling in `_onAfterRoute`
/// supplying the phrase only while the Outcome is Actionless (#293).
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todosCollection;
import 'package:jeeves/sync/domain_op_capture.dart'
    show RecordingDomainOpCapture;
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/context_tag_picker.dart';
import 'package:jeeves/widgets/filing_report.dart';
import 'package:jeeves/widgets/meta_chip.dart' show formatDueDateLabel;
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/outcome_suggestion_row.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:jeeves/widgets/project_picker.dart';
import 'package:jeeves/widgets/state_surfaces.dart';
import 'package:jeeves/widgets/tag_text.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../helpers/fake_on_device_model.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// A [ClarifyMode] a test can flip while a card is open.
///
/// The real notifier derives from `syncedPreferencesProvider`, which is exactly
/// what makes the flip possible in production: the mode is a *synced*
/// preference, so a change made on another device lands mid-edit.
class _MutableClarifyMode extends ClarifyModeNotifier {
  _MutableClarifyMode(this._initial);

  final ClarifyMode _initial;

  @override
  ClarifyMode build() => _initial;

  void switchTo(ClarifyMode mode) => state = mode;
}

Future<Todo> _insertInboxTodo(
  GtdDatabase db, {
  required String id,
  String title = 'Buy milk',
  String? notes,
  String? energyLevel,
  int? priority,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        notes: notes != null ? Value(notes) : const Value.absent(),
        energyLevel:
            energyLevel != null ? Value(energyLevel) : const Value.absent(),
        priority: priority != null ? Value(priority) : const Value.absent(),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  return (await db.todoDao.getTodo(id))!;
}

/// An Outcome's **raw** `todos` row.
///
/// Deliberately a plain `select(db.todos)` and never `getTodo`: the latter
/// carries the D2 projection, which COALESCEs the current Action's value over
/// `energy_level` / `time_estimate`. A claim about what the column holds, read
/// through the projection, resolves on the Action's value instead and would
/// pass whether or not the column was ever written — unfalsifiable. Mirrors
/// `_rawEffortColumns` in `test/screens/inbox/inbox_clarify_screen_test.dart`.
Future<Todo> _rawTodoRow(GtdDatabase db, String todoId) =>
    (db.select(db.todos)..where((t) => t.id.equals(todoId))).getSingle();

/// A Capture's raw row — no projection involved, but read directly for the
/// same reason: the assertion should depend on nothing but the column.
Future<Capture> _rawCaptureRow(GtdDatabase db, String captureId) =>
    (db.select(db.captures)..where((c) => c.id.equals(captureId))).getSingle();

Future<Tag> _insertTag(
  GtdDatabase db, {
  required String id,
  required String name,
  required String type,
}) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: Value(type),
    userId: const Value(_userId),
  ));
  return (db.select(db.tags)..where((t) => t.id.equals(id))).getSingle();
}

Future<void> _assignTag(
  GtdDatabase db, {
  required String todoId,
  required String tagId,
}) =>
    db.tagDao.assignTag(todoId, tagId, _userId);

/// Reads the tag ids currently joined to [todoId] via `todo_tags`.
Future<Set<String>> _joinedTagIds(GtdDatabase db, String todoId) async {
  final rows = await (db.select(db.todoTags)
        ..where((t) => t.todoId.equals(todoId)))
      .get();
  return {for (final r in rows) r.tagId};
}

/// Reads the [Tag] rows joined to [todoId] — mirrors [taskTagsProvider]'s query
/// so tests can feed live DB state through a controllable stream (avoiding the
/// pending-timer that a real drift `watch()` leaves behind on dispose).
Future<List<Tag>> _tagsOf(GtdDatabase db, String todoId) {
  final query = db.select(db.tags).join([
    innerJoin(db.todoTags, db.todoTags.tagId.equalsExp(db.tags.id)),
  ])
    ..where(db.todoTags.todoId.equals(todoId));
  return query.map((row) => row.readTable(db.tags)).get();
}

/// Scrolls the card's ListView until the Next Action button is on-screen, then
/// taps it. The Tags section pushes the PROCESS TO bar below the initial
/// viewport, and a ListView doesn't build off-screen children.
Future<void> _tapNextAction(WidgetTester tester) async {
  final next = find.text('Next Action');
  await tester.scrollUntilVisible(
    next,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(next);
}

/// Pumps a bounded number of frames instead of [WidgetTester.pumpAndSettle].
///
/// The Capture clarify path writes through the real Drift database, and each
/// [GtdDatabase.notifyCapturesViewWrite] keeps drift's StreamQueryStore
/// emitting, so `pumpAndSettle` never reaches a quiet frame — it spins
/// synchronously and hangs the isolate hard enough that even the per-test
/// timeout can't fire. Bounded pumping is the same tactic the tag-editing
/// group's controlled streams use for the Outcome path.
///
/// It only pumps frames, so a row the widget writes is read after
/// `drainRealAsync`, not after this.
Future<void> _pumpFrames(WidgetTester tester, {int frames = 40}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Drops focus from whichever field currently holds it, then lets the
/// resulting write reach the database.
///
/// On the Outcome shape this is the *only* thing that saves title and notes
/// while the card is open (ADR-0023) — `tester.enterText` leaves the field
/// focused, so a test that types and asserts without this is asserting on the
/// pre-edit row.
///
/// The save is `unawaited`, so the fake frames alone only reach it by way of
/// the microtasks a `pump` happens to drain. The real event loop turn is what
/// makes "the write landed" a property of the helper rather than of how the
/// DAO happens to schedule itself.
Future<void> _loseFocus(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await _pumpFrames(tester, frames: 5);
  await tester.runAsync(() => pumpEventQueue());
}

/// The text the card currently holds in its title field.
String titleText(WidgetTester tester) =>
    tester
        .widget<TextField>(find.byKey(const Key('clarify_title')))
        .controller
        ?.text ??
    '';

/// The text the card currently holds in its notes field.
String notesText(WidgetTester tester) =>
    tester
        .widget<TextField>(find.byKey(const Key('clarify_notes')))
        .controller
        ?.text ??
    '';

/// Bounded scroll to bring [label] into the viewport, then tap it. The Tags
/// section pushes the PROCESS TO bar below the fold and a ListView doesn't
/// build off-screen children.
Future<void> _scrollAndTap(WidgetTester tester, String label) async {
  for (var i = 0; i < 15 && find.text(label).evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.text(label), findsOneWidget,
      reason: 'the $label button never came into view');
  // Being *built* isn't enough to be tappable: a ListView builds children
  // within its cacheExtent while they still sit below the viewport, and a tap
  // at such a widget's centre hit-tests the empty area instead — silently
  // doing nothing. ensureVisible scrolls it fully into view first.
  await tester.ensureVisible(find.text(label));
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(find.text(label));
}

/// Scrolls a label inside [scope] into view and taps it.
///
/// The Priority picker and the energy picker say the same three words, so a
/// bare `find.text` is ambiguous — the finder is scoped to the picker.
Future<void> _scrollAndTapIn(
  WidgetTester tester,
  Finder scope,
  String label,
) async {
  final target = find.descendant(of: scope, matching: find.text(label));
  for (var i = 0; i < 15 && target.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(target, findsOneWidget,
      reason: 'the $label button never came into view');
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(target);
}

/// Bounded scroll to bring [label] into the viewport, without tapping it.
///
/// The Tags section pushes the PROCESS TO bar below the fold, and a ListView
/// doesn't build off-screen children — so a test that asserts a button is
/// *absent* has to scroll to the bar first, or "not found" would prove only
/// that the list was never scrolled.
Future<void> _scrollTo(WidgetTester tester, String label) async {
  for (var i = 0; i < 15 && find.text(label).evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.text(label), findsOneWidget,
      reason: 'the $label button never came into view');
  await tester.ensureVisible(find.text(label));
  await tester.pump(const Duration(milliseconds: 50));
}

/// The vertical position of the button labelled [label], for comparing the
/// order two buttons appear in.
double _topOf(WidgetTester tester, String label) =>
    tester.getTopLeft(find.text(label)).dy;

/// Routes a **Capture** card to Next, accepting the dialog's seeded phrase.
///
/// On a Capture, Next is a two-step gesture (#689): the default-on
/// `nextActionDialog` modifier opens [NextActionDialog] seeded with the title
/// mirror, and Save commits the route. Saving unedited is the gesture that
/// reproduces the pre-#689 title-as-action result, which is why every test
/// here that is *about something else* uses this helper rather than typing a
/// phrase — those tests' subjects (tags, notes, effort, error paths) must not
/// silently change what the Action ends up as.
Future<void> _routeCaptureToNext(WidgetTester tester) async {
  await _scrollAndTap(tester, 'Next Action');
  await _pumpFrames(tester, frames: 10);
  await tester.tap(find.text('Save'));
  await _pumpFrames(tester);
}

/// Ids currently in the Inbox, read with a plain select rather than
/// `CaptureDao.watchInbox().first`. Awaiting a live drift `watch()` inside
/// `testWidgets` never completes — the test binding owns the clock, so the
/// stream's first event is never delivered and the isolate hangs hard enough
/// that the per-test timeout can't fire.
Future<List<String>> _inboxIds(GtdDatabase db) async {
  final rows = await (db.select(db.captures)
        ..where((c) => c.clarifiedAt.isNull()))
      .get();
  return [for (final r in rows) r.id];
}

Future<Capture> _insertCapture(
  GtdDatabase db, {
  required String id,
  String title = 'Buy milk',
  String? notes,
}) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value(title),
    notes: notes != null ? Value(notes) : const Value.absent(),
    captureSource: const Value('manual'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
  return (await db.captureDao.getCapture(id))!;
}

/// Harness for the re-clarify surface: an Outcome that has already been
/// through the flow once. Every edit autosaves straight to `todos`.
Widget _harness(
  GtdDatabase db, {
  required Todo todo,
  Future<void> Function(ProcessAction)? onAfterRoute,
  List<Tag> contextTags = const <Tag>[],
  List<Tag> projectTags = const <Tag>[],
  // Stream feeding `taskTagsProvider`. Tag-editing tests pass a StreamController
  // they own (and close in tearDown) so the card re-renders on demand without a
  // real drift `watch()` leaving a pending timer behind on dispose.
  Stream<List<Tag>>? taskTagsStream,
  // Stream feeding `taskDetailTodoProvider` — the card's live subject binding
  // on the re-clarify surface. Same rationale as `taskTagsStream`.
  Stream<Todo?>? todoStream,
  // Stream feeding `currentActionProvider` — the card's read of the Outcome's
  // current Action, which decides whether the Place and the time are on the
  // card. A test that changes the current Action while the card is up passes
  // a StreamController it owns, so the change lands on demand.
  Stream<Action?>? currentActionStream,
  // The people the Waiting For picker offers.
  List<Tag> personTags = const <Tag>[],
  // The phone's built-in model, for a test that must see it is never asked.
  FakeOnDeviceModel? model,
  // The app's clock. Passed by the tests that assert on a day counted from
  // today, so the card and the expectation share one reading.
  DateTime Function()? clock,
}) {
  return ProviderScope(
    overrides: [
      ...pinAllOnOneScreen,
      if (clock != null) clockProvider.overrideWithValue(clock),
      databaseProvider.overrideWithValue(db),
      if (model != null) onDeviceModelProvider.overrideWithValue(model),
      // Static streams so drift's StreamQueryStore doesn't leave a pending
      // timer behind on dispose.
      taskDetailTodoProvider(todo.id).overrideWith(
        (_) => todoStream ?? Stream.value(todo),
      ),
      // The card watches the Outcome's current Action to know whether the
      // Place and the time have an Action to ride on.
      ...clarifyHostOverrides(db, todo.id,
          currentActionStream: currentActionStream),
      personTagsProvider.overrideWith((_) => Stream.value(personTags)),
      contextTagsProvider.overrideWith((_) => Stream.value(contextTags)),
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([
        for (final t in contextTags) TagWithCount(tag: t, count: 0),
      ])),
      projectTagsProvider.overrideWith((_) => Stream.value(projectTags)),
      taskTagsProvider(todo.id).overrideWith(
        (_) => taskTagsStream ?? Stream.value(const <Tag>[]),
      ),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: ClarifyCard.forOutcome(
          todoId: todo.id,
          onAfterRoute: onAfterRoute,
        ),
      ),
    ),
  );
}

/// The overrides [_captureHarness] gives its scope, so a test that must keep
/// one container alive across an unmount can build a scope of its own.
List<Override> _captureOverrides(
  GtdDatabase db, {
  required Capture capture,
  List<Tag> contextTags = const <Tag>[],
  List<Tag> projectTags = const <Tag>[],
  Stream<List<Tag>>? tagHintsStream,
  Stream<Capture?>? captureStream,
  ClarifyModeNotifier? clarifyMode,
  Stream<List<CarvedOutcome>>? carvedOutcomes,
  List<Tag> personTags = const <Tag>[],
  FakeOnDeviceModel? model,
}) =>
    [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      captureProvider(capture.id).overrideWith(
        (_) => captureStream ?? Stream.value(capture),
      ),
      captureTagHintsProvider(capture.id).overrideWith(
        (_) => tagHintsStream ?? Stream.value(const <Tag>[]),
      ),
      if (clarifyMode != null)
        clarifyModeProvider.overrideWith(() => clarifyMode),
      if (carvedOutcomes != null)
        carvedOutcomesProvider(capture.id).overrideWith((_) => carvedOutcomes),
      if (model != null) onDeviceModelProvider.overrideWithValue(model),
      personTagsProvider.overrideWith((_) => Stream.value(personTags)),
      contextTagsProvider.overrideWith((_) => Stream.value(contextTags)),
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([
        for (final t in contextTags) TagWithCount(tag: t, count: 0),
      ])),
      projectTagsProvider.overrideWith((_) => Stream.value(projectTags)),
    ];

/// Harness for the Inbox surface: a Capture on its first pass. Routing creates
/// a new Outcome rather than editing one (ADR-0006).
Widget _captureHarness(
  GtdDatabase db, {
  required Capture capture,
  Future<void> Function(ProcessAction)? onAfterRoute,
  List<Tag> contextTags = const <Tag>[],
  List<Tag> projectTags = const <Tag>[],
  Stream<List<Tag>>? tagHintsStream,
  // Stream feeding `captureProvider` — the card's live subject binding. Tests
  // that change (or delete) the row underneath an open card own a controller
  // here and push the re-read row down it, exactly as a live drift `watch()`
  // would, without leaving a pending timer behind on dispose.
  Stream<Capture?>? captureStream,
  // A real store, as the ceremony hosts pass. Left null everywhere else, which
  // is what the standalone screen and the Re-clarify route do.
  ClarifyRetention? retention,
  // The ceremony default. The standalone screen's `draftInputOnly` is
  // exercised by clarify_surface_parity_test.dart.
  ClarifyTagSection tagSection = ClarifyTagSection.editablePickers,
  Future<String?> Function({required String title, String? notes})? onMakeHabit,
  Future<void> Function(String habitId)? onHabitMade,
  // The host's exit after a Capture is completed without choosing a routing
  // destination. Held open by tests that need to observe the card while the
  // exit is still running.
  Future<void> Function()? onCaptureCompleted,
  // The clarify-mode preference, when a test needs to flip it under an open
  // card. Left null everywhere else, where the real notifier's default
  // (`oneToOne`) is what every other test in this file exercises.
  ClarifyModeNotifier? clarifyMode,
  // Feeds `carvedOutcomesProvider`, which only the n-m body subscribes to.
  // Required whenever a test reaches that body: the real provider is a live
  // drift `watch()` and leaves a pending timer behind on dispose.
  Stream<List<CarvedOutcome>>? carvedOutcomes,
  // The people the Waiting For picker offers.
  List<Tag> personTags = const <Tag>[],
  // The phone's built-in model, standing in for the one this host has not got.
  FakeOnDeviceModel? model,
}) {
  return ProviderScope(
    overrides: _captureOverrides(
      db,
      capture: capture,
      contextTags: contextTags,
      projectTags: projectTags,
      tagHintsStream: tagHintsStream,
      captureStream: captureStream,
      clarifyMode: clarifyMode,
      carvedOutcomes: carvedOutcomes,
      personTags: personTags,
      model: model,
    ),
    child: MaterialApp(
      home: Scaffold(
        body: ClarifyCard.forCapture(
          captureId: capture.id,
          tagSection: tagSection,
          onAfterRoute: onAfterRoute,
          retention: retention,
          onMakeHabit: onMakeHabit,
          onHabitMade: onHabitMade,
          onCaptureCompleted: onCaptureCompleted,
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(configureSqliteForTests);

  group('ClarifyCard — Make it a Habit (#999)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('is absent when the host sets no onMakeHabit', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      // Scroll the bar into view first: the bar sits below the fold, so
      // without this "not found" would prove only that the list was never
      // scrolled.
      await _scrollTo(tester, 'Someday');

      expect(find.text('Make it a Habit'), findsNothing);

      // The other buttons keep their order when the host offers no Habit
      // button (#1066).
      expect(
        _topOf(tester, 'Next Action'),
        lessThan(_topOf(tester, 'Waiting For')),
      );
      expect(
        _topOf(tester, 'Waiting For'),
        lessThan(_topOf(tester, 'Someday')),
      );
      expect(
        _topOf(tester, 'Someday'),
        lessThan(_topOf(tester, 'Already done')),
      );
      expect(
        _topOf(tester, 'Already done'),
        lessThan(_topOf(tester, 'Discard Capture')),
      );
    });

    testWidgets('passes the live title and notes to the host', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      String? madeTitle;
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) async {
          madeTitle = title;
          return null;
        },
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      expect(madeTitle, 'Stretch');
    });

    testWidgets('is disabled while the title is blank', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      var calls = 0;
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) async {
          calls++;
          return null;
        },
      ));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(find.byType(TextField).first, '   ');
      await _pumpFrames(tester, frames: 3);

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 3);

      expect(calls, 0);
    });

    testWidgets('a failure shows a message and leaves the card usable',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) async => throw StateError('no'),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      expect(find.textContaining("It's still in your Inbox"), findsOneWidget);
    });

    // #1065: the write and the host's exit are two hooks, so the card can drop
    // this Capture's retained draft in between. Without that, a wizard's
    // cursor advance disposes the card and stashes the spent draft back for a
    // Capture that has already been clarified.
    testWidgets('backing out keeps the draft and leaves the button usable',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      final retention = ClarifyRetention();
      var calls = 0;
      var exits = 0;
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        retention: retention,
        onMakeHabit: ({required title, notes}) async {
          calls++;
          return null;
        },
        onHabitMade: (_) async => exits++,
      ));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Stretch daily');
      await tester.pump();

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      expect(calls, 1);
      expect(exits, 0, reason: 'nothing was written, so the host stays');
      // The button is usable again: a second tap reaches the host.
      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);
      expect(calls, 2);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
      expect(retention.read('x')?.title, 'Stretch daily');
    });

    testWidgets('a made Habit exits through the host and spends the draft',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      final retention = ClarifyRetention();
      String? exitedWith;
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        retention: retention,
        onMakeHabit: ({required title, notes}) async => 'h1',
        onHabitMade: (habitId) async => exitedWith = habitId,
      ));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Stretch daily');
      await tester.pump();

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      expect(exitedWith, 'h1');

      // The host's exit disposes the card; the spent draft must not come back.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
      expect(retention.read('x'), isNull);
    });

    testWidgets('a failing exit says the Habit was saved', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) async => 'h1',
        onHabitMade: (_) async => throw StateError('no'),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      expect(find.textContaining('Saved, but finishing up failed.'),
          findsOneWidget);
    });
    /// Runs the two-finger gesture on [label] and checks that the release
    /// writes nothing, and that the controls work again once the Habit save
    /// has settled.
    ///
    /// [settle] ends the parked Habit save: a failure, or a success.
    ///
    /// [habitSaved] says what the parked save reports once it settles: a real
    /// Habit id (the success path), or `null` (the user backed out). A failure
    /// settles with an error, so the save reports nothing at all.
    Future<void> heldReleaseWritesNothing(
      WidgetTester tester, {
      required String label,
      required bool habitSaved,
      required void Function(Completer<void> gate) settle,
    }) async {
      // The destination and the Habit button must both be on screen for the
      // two fingers to land on them.
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      final gate = Completer<void>();
      String? madeHabitId;
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        // The parked save settles only when [gate] completes. It reports a
        // real Habit id when the save succeeds, and `null` when the user
        // backs out — the two are different paths, and the host is told which
        // one happened.
        onMakeHabit: ({required title, notes}) async {
          await gate.future;
          return habitSaved ? 'h1' : null;
        },
        onHabitMade: (habitId) async => madeHabitId = habitId,
      ));
      await _pumpFrames(tester, frames: 5);

      expect(find.text(label), findsOneWidget);
      expect(find.text('Make it a Habit'), findsOneWidget);

      // One finger rests on the control, the other starts the Habit save.
      final held =
          await tester.startGesture(tester.getCenter(find.text(label)));
      await _pumpFrames(tester, frames: 3);
      await tester.tap(find.text('Make it a Habit'));
      await _pumpFrames(tester, frames: 5);

      // The first finger lifts inside the save window: its release still
      // reaches the control it landed on.
      await held.up();
      await _pumpFrames(tester, frames: 5);

      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull,
          reason: 'no verdict may start beside the Habit save');
      expect(await db.captureDao.outcomeIdsForCapture('x'), isEmpty,
          reason: 'no destination may start beside the Habit save');

      // Held, not disabled: once the save has settled the controls work again.
      settle(gate);
      await _pumpFrames(tester, frames: 10);

      // The host is told the Habit id on a real success, and nothing on a
      // back-out or a failure.
      expect(madeHabitId, habitSaved ? 'h1' : null);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester, frames: 10);
      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNotNull);
    }

    // Blocking the pointer only stops *new* hit tests: a tap whose finger went
    // down before the Habit save started still delivers its release to the
    // button it landed on. So the lock has to be read when the action runs.
    testWidgets(
        'a tap already under the finger on a destination does not start while '
        'a Habit is being saved', (tester) async {
      await heldReleaseWritesNothing(
        tester,
        label: 'Someday',
        habitSaved: false,
        settle: (gate) => gate.completeError(StateError('habit write failed')),
      );
    });

    testWidgets(
        'a tap already under the finger on the closing verdict does not start '
        'while a Habit is being saved', (tester) async {
      await heldReleaseWritesNothing(
        tester,
        label: 'Discard Capture',
        habitSaved: false,
        settle: (gate) => gate.completeError(StateError('habit write failed')),
      );
    });

    testWidgets(
        'a tap already under the finger on a destination does not start while '
        'a Habit is being saved, and the destination works again once the save '
        'succeeds', (tester) async {
      await heldReleaseWritesNothing(
        tester,
        label: 'Someday',
        habitSaved: true,
        settle: (gate) => gate.complete(),
      );
    });

    testWidgets(
        'a tap already under the finger on the closing verdict does not start '
        'while a Habit is being saved, and the destination works again once the '
        'save succeeds', (tester) async {
      await heldReleaseWritesNothing(
        tester,
        label: 'Discard Capture',
        habitSaved: true,
        settle: (gate) => gate.complete(),
      );
    });

    // The user backs out of the Habit save: the host reports no Habit id, so
    // the card keeps its draft and stays usable.
    testWidgets(
        'a tap already under the finger on a destination does not start while '
        'a Habit is being saved, and the destination works again when the user '
        'backs out of the save', (tester) async {
      await heldReleaseWritesNothing(
        tester,
        label: 'Someday',
        habitSaved: false,
        settle: (gate) => gate.complete(),
      );
    });

  });

  group('ClarifyCard — Add to an existing Outcome (#1191)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// Drains the real event loop, then draws frames: the picker and the
    /// draft page read the store for real.
    Future<void> settle(WidgetTester tester, {int rounds = 8}) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('sits after Someday and above the Habit button', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) async => null,
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollTo(tester, 'Add to an existing Outcome');

      expect(
        _topOf(tester, 'Someday'),
        lessThan(_topOf(tester, 'Add to an existing Outcome')),
      );
      expect(
        _topOf(tester, 'Add to an existing Outcome'),
        lessThan(_topOf(tester, 'Make it a Habit')),
      );
      expect(
        _topOf(tester, 'Make it a Habit'),
        lessThan(_topOf(tester, 'Already done')),
      );
    });

    testWidgets('is absent on the Outcome shape', (tester) async {
      final todo = await _insertInboxTodo(db, id: 'o1', title: 'Existing');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      await _scrollTo(tester, 'Someday');

      expect(find.text('Add to an existing Outcome'), findsNothing);
    });

    testWidgets('is disabled while the title is blank', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(find.byKey(const Key('clarify_title')), '   ');
      await _pumpFrames(tester, frames: 3);

      await _scrollTo(tester, 'Add to an existing Outcome');
      final button = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Add to an existing Outcome'),
          matching: find.byType(OutlinedButton),
        ),
      );

      expect(button.onPressed, isNull);
    });

    testWidgets('carries the title reworded on the card into the draft',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Floor the hallway',
        userId: _userId,
        notes: 'Measured: 12 m2',
      );
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(
        find.byKey(const Key('clarify_title')),
        'Try the cork underlay',
      );
      await _pumpFrames(tester, frames: 3);

      await _scrollAndTap(tester, 'Add to an existing Outcome');
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'hall',
      );
      await settle(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);

      final draft = tester
          .widget<TextField>(find.byKey(const Key('capture_note_draft')))
          .controller!
          .text;
      expect(draft, 'Measured: 12 m2\n\nTry the cork underlay');
      // Nothing is written until Save.
      expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 12 m2');
    });

    testWidgets('does not offer an Outcome the Capture already claims',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Floor the hallway',
        userId: _userId,
        notes: 'Measured: 12 m2',
      );
      await db.captureDao.linkOutcome('x', 'o1', _userId);
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Add to an existing Outcome');
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'hall',
      );
      await settle(tester);

      expect(find.byKey(const Key('outcome_match_o1')), findsNothing);
      expect(find.text('No matching Outcomes'), findsOneWidget);
    });

    testWidgets('keeps destinations disabled while the host exit runs',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Floor the hallway',
        userId: _userId,
        notes: 'Measured: 12 m2',
      );
      final hostExit = Completer<void>();
      addTearDown(() {
        if (!hostExit.isCompleted) hostExit.complete();
      });
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onCaptureCompleted: () => hostExit.future,
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Add to an existing Outcome');
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'hall',
      );
      await settle(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);
      await tester.tap(find.text('Save'));
      // Long enough for the draft's own exit transition, while the host exit
      // below stays parked.
      await settle(tester, rounds: 30);

      expect(find.byKey(const Key('capture_note_draft')), findsNothing);
      for (final label in [
        'Someday',
        'Add to an existing Outcome',
        'Already done',
      ]) {
        final button = tester.widget<OutlinedButton>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(OutlinedButton),
          ),
        );
        expect(button.onPressed, isNull, reason: '$label stayed enabled');
      }

      hostExit.complete();
      await settle(tester);
    });

    testWidgets('a tap already on its way does not open the picker while a '
        'write of this Capture runs', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      final habitGate = Completer<String?>();
      addTearDown(() {
        if (!habitGate.isCompleted) habitGate.complete(null);
      });
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onMakeHabit: ({required title, notes}) => habitGate.future,
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollTo(tester, 'Add to an existing Outcome');
      final addButton = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Add to an existing Outcome'),
          matching: find.byType(OutlinedButton),
        ),
      );
      final onPressed = addButton.onPressed;
      expect(onPressed, isNotNull);

      // Another write of this Capture starts: the Habit button's save is
      // parked, so the card is busy.
      await _scrollAndTap(tester, 'Make it a Habit');
      await _pumpFrames(tester, frames: 5);

      // The tap that was already on its way now arrives.
      onPressed!();
      await settle(tester);

      expect(find.byKey(const Key('outcome_picker_search')), findsNothing,
          reason: 'the picker opened while a write was running');
      expect(find.text('Add to an existing Outcome'), findsOneWidget);

      habitGate.complete(null);
      await settle(tester);
    });

    testWidgets('a failure to read the Capture\'s links is reported',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Stretch');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      // The read of the Capture's links fails: the table is gone.
      await db.customStatement('DROP TABLE capture_outcomes');

      await _scrollAndTap(tester, 'Add to an existing Outcome');
      await settle(tester);

      expect(find.textContaining("Couldn't open your Outcomes"), findsOneWidget);
      expect(find.byKey(const Key('outcome_picker_search')), findsNothing);
    });
  });

  group('ClarifyCard — Next on a Capture asks for the action (#689)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('tapping Next opens the dialog seeded with the title',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);

      expect(find.byType(NextActionDialog), findsOneWidget);
      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byType(NextActionDialog),
          matching: find.byType(TextField),
        ),
      );
      expect(field.controller?.text, 'Buy milk',
          reason: 'the seed is the draft mirror, so accepting it as-is keeps '
              'the pre-#689 result');
      // A Capture has no Outcome yet, so there is no Action to "update".
      expect(find.text('Set next action'), findsOneWidget);
    });

    testWidgets('the typed phrase becomes the new Outcome\'s current Action',
        (tester) async {
      // The point of the issue: "car insurance renewal" is the outcome, "call
      // the broker" is the physical next step, and the user gets to say so.
      final capture =
          await _insertCapture(db, id: 'x', title: 'Car insurance renewal');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);
      await tester.enterText(
        find.descendant(
          of: find.byType(NextActionDialog),
          matching: find.byType(TextField),
        ),
        'Call the broker for a quote',
      );
      await tester.tap(find.text('Save'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      final outcomeIds = await db.captureDao.outcomeIdsForCapture('x');
      expect(outcomeIds, hasLength(1));
      final outcomeId = outcomeIds.single;
      expect((await db.todoDao.getTodo(outcomeId))?.title,
          'Car insurance renewal',
          reason: 'the phrase names the Action, not the Outcome');
      expect((await db.actionDao.getCurrentAction(outcomeId))?.actionText,
          'Call the broker for a quote');
      // The modifier is what routed, so that is what the host is told.
      expect(fired, [ProcessAction.nextActionDialog]);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNotNull);
      expect(await _inboxIds(db), isEmpty);
    });

    testWidgets('saving the seed unchanged reproduces the title-as-action row',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await _routeCaptureToNext(tester);

      await drainRealAsync(tester);
      // Clarifying a Capture *creates* an Outcome rather than flipping a
      // column (ADR-0006): exactly one, linked back and routed.
      final outcomeIds = await db.captureDao.outcomeIdsForCapture('x');
      expect(outcomeIds, hasLength(1));
      final row = await db.todoDao.getTodo(outcomeIds.single);
      expect(row?.intent, 'next');
      expect(
          (await db.actionDao.getCurrentAction(outcomeIds.single))?.actionText,
          'Buy milk',
          reason: 'the row still never lands on Next actionless');
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNotNull);
      expect(await _inboxIds(db), isEmpty);
      expect(fired, [ProcessAction.nextActionDialog]);
    });

    testWidgets('cancelling the dialog leaves the Capture in the Inbox',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);
      await tester.tap(find.text('Cancel'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      // Cancel is not a blank save: nothing is minted, nothing is stamped and
      // the host is never told to advance.
      expect(await db.captureDao.outcomeIdsForCapture('x'), isEmpty);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull);
      expect(await _inboxIds(db), ['x']);
      expect(fired, isEmpty);
    });

    testWidgets('with a blank title Next is disabled and opens no dialog',
        (tester) async {
      // Why #689 adds no blank-title guard of its own: the arm #691 left
      // stalling in `_nextWithDialog` is unreachable from this surface, so a
      // second runtime check would be dead code. The affordance is the guard,
      // and this is what pins it.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(find.byKey(const Key('clarify_title')), '   ');
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);

      expect(find.byType(NextActionDialog), findsNothing);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('x'), isEmpty);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull);
    });

    testWidgets(
        'on an Outcome Next opens the dialog; a blank Save keeps the '
        'title-as-action mirror (#723)', (tester) async {
      // #723 turns the dialog modifier on for the Outcome arm too, so the
      // planned queue can be offered here. With no queue, a blank Save still
      // reproduces the title-as-action fallback — the row never lands on Next
      // Actionless — now sourced from the live title inside the dialog handler.
      final todo = await _insertInboxTodo(db, id: 'o1', title: 'Plan party');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);
      expect(find.byType(NextActionDialog), findsOneWidget);

      await tester.tap(find.text('Save'));
      await _pumpFrames(tester);

      // The routing write has to land before the hook fires, so the hook is
      // only counted once the real event queue has drained.
      await drainRealAsync(tester);
      expect(fired, [ProcessAction.nextActionDialog]);
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
      expect((await db.actionDao.getCurrentAction('o1'))?.actionText,
          'Plan party');
    });

    testWidgets('Discard stamps the Capture without creating an Outcome',
        (tester) async {
      final capture = await _insertCapture(db, id: 'junk', title: 'Noise');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      // On a Capture the action is labelled "Discard Capture", not "Trash":
      // it creates no Outcome, so it never reaches the Trash List, and it ends
      // the Capture rather than routing one Outcome.
      await _scrollAndTap(tester, 'Discard Capture');
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      // Discarding a Capture is a stamp-only verdict, not a created-then-
      // trashed Outcome. Nothing lands on the Trash List, which stays a
      // record of Outcomes.
      expect(await db.select(db.todos).get(), isEmpty);
      expect(await db.captureDao.outcomeIdsForCapture('junk'), isEmpty);
      // The Capture itself survives as the record of the discard.
      expect((await db.captureDao.getCapture('junk'))!.clarifiedAt, isNotNull);
      expect(await _inboxIds(db), isEmpty);
      expect(fired, [ProcessAction.trash]);
    });

    testWidgets('Already done creates a completed Outcome and no Action',
        (tester) async {
      final capture = await _insertCapture(db, id: 'finished', title: 'Done it');
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Already done');
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      // A Capture that is already finished becomes a completed Outcome: one
      // Outcome, its Completion recorded, and no Action — there is no next
      // step left to take.
      final outcomeId =
          (await db.captureDao.outcomeIdsForCapture('finished')).single;
      final outcome = await _rawTodoRow(db, outcomeId);
      expect(outcome.title, 'Done it');
      expect(outcome.doneAt, isNotNull);
      expect(await db.select(db.actions).get(), isEmpty);

      // The Capture leaves the Inbox: its clarify act is over.
      expect((await db.captureDao.getCapture('finished'))!.clarifiedAt,
          isNotNull);
      expect(await _inboxIds(db), isEmpty);
      expect(fired, [ProcessAction.done]);
    });

    testWidgets('a blank title leaves Already done disabled', (tester) async {
      final capture = await _insertCapture(db, id: 'blank', title: 'Something');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(find.byType(TextField).first, '   ');
      await _pumpFrames(tester, frames: 3);

      // Scrolled to the last button of the bar, so both of the buttons the
      // assertions read are built.
      await _scrollTo(tester, 'Discard Capture');

      final alreadyDone = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Already done'),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(alreadyDone.onPressed, isNull,
          reason: 'a destination that creates an Outcome needs a title');

      // Discard stays enabled: the user can throw away an unnamed item.
      final discard = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Discard Capture'),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(discard.onPressed, isNotNull);
    });

    testWidgets(
        'a tag added just before routing still reaches the new Outcome',
        (tester) async {
      final capture = await _insertCapture(db, id: 'racy', title: 'Ship it');
      final ctx = await _insertTag(db, id: 'c1', name: 'work', type: 'context');

      // A controller that emits the initial (empty) hints and nothing more —
      // standing in for the real stream not having caught up yet. The picker
      // callback's DAO write is `unawaited`, so without a synchronously
      // maintained draft the route below would carry the pre-tap hints and
      // silently drop the tag from the Outcome.
      final hints = StreamController<List<Tag>>();
      addTearDown(hints.close);
      hints.add(const <Tag>[]);

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        contextTags: [ctx],
        tagHintsStream: hints.stream,
      ));
      await _pumpFrames(tester, frames: 5);

      await _openContextCloud(tester);
      await tester.ensureVisible(find.text('@work'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('@work'));
      await tester.pump();

      await _routeCaptureToNext(tester);

      await drainRealAsync(tester);
      final outcomeId =
          (await db.captureDao.outcomeIdsForCapture('racy')).single;
      expect(await _joinedTagIds(db, outcomeId), contains('c1'));
    });

    testWidgets('tag hints on the Capture seed the new Outcome\'s tags',
        (tester) async {
      final capture = await _insertCapture(db, id: 'hinted', title: 'Ship it');
      final ctx = await _insertTag(db, id: 'c1', name: 'work', type: 'context');
      await db.captureDao.assignTagHint('hinted', 'c1', _userId);

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        contextTags: [ctx],
        tagHintsStream: Stream.value([ctx]),
      ));
      await _pumpFrames(tester, frames: 5);

      await _routeCaptureToNext(tester);

      await drainRealAsync(tester);
      final outcomeId =
          (await db.captureDao.outcomeIdsForCapture('hinted')).single;
      expect(await _joinedTagIds(db, outcomeId), contains('c1'),
          reason: 'a tag hint is a hint *for* clarification — it carries onto '
              'the Outcome the Capture becomes');
    });
  });

  group('ClarifyCard — re-clarify does not clobber a deliberate phrase', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        're-clarify does NOT clobber an existing current Action',
        (tester) async {
      // Seed a previously-clarified row that already has a deliberate phrase.
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('rc-mirror-1'),
            title: const Value('Plan party'),
            intent: const Value('next'),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      // The Action row is what the mirror guard consults (ADR-0001 story 3).
      await seedCurrentAction(
        db,
        outcomeId: 'rc-mirror-1',
        text: 'Email guest list',
        userId: _userId,
        id: 'rc-mirror-1-action',
        createdAt: now,
      );
      final todo = (await db.todoDao.getTodo('rc-mirror-1'))!;

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
      ));
      await tester.pumpAndSettle();

      await _tapNextAction(tester);
      await tester.pumpAndSettle();
      // #723: the Outcome arm now opens the dialog on Next. A blank Save routes
      // and applies the title-as-action fallback — but the fallback is
      // Actionless-guarded, so the deliberate phrase survives.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // The Action grain is what the mirror guard consults and what every read
      // surface renders, so it is the assertion that pins the behaviour.
      await drainRealAsync(tester);
      final action = await db.actionDao.getCurrentAction('rc-mirror-1');
      expect(action?.actionText, 'Email guest list',
          reason: 're-clarify must not overwrite a deliberate phrase with the '
              'title');

      final row = await db.todoDao.getTodo('rc-mirror-1');
      expect(row?.intent, 'next');
    });

    testWidgets(
        're-clarify DOES set the current Action from the title when previously '
        'Actionless', (tester) async {
      await _insertInboxTodo(
        db,
        id: 'rc-mirror-2',
        title: 'Decide on venue',
      );
      // Promote into a clarified-but-actionless state to mirror the
      // production scenario the guard targets.
      await db.todoDao
          .applyRouting('rc-mirror-2', to: RoutingKind.nextAction);
      final fresh = (await db.todoDao.getTodo('rc-mirror-2'))!;

      await tester.pumpWidget(_harness(
        db,
        todo: fresh,
      ));
      await tester.pumpAndSettle();

      await _tapNextAction(tester);
      await tester.pumpAndSettle();
      // #723: the Outcome arm now opens the dialog on Next; a blank Save applies
      // the title-as-action fallback to the Actionless row.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      await drainRealAsync(tester);
      expect((await db.actionDao.getCurrentAction('rc-mirror-2'))?.actionText,
          'Decide on venue',
          reason: 'an Actionless Outcome on re-clarify has its Action filled '
              'from the title so the row leaves with a defined action');
    });
  });

  group('ClarifyCard — the field set changing under the card (#1289)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        'the routing bar still routes when the Place and the time leave the '
        'card while its dialog is open', (tester) async {
      // The Place and the time ride the Outcome's current Action, so they
      // leave the card when the Action goes — and they sit among the card's
      // field rows. A row list that loses a child moves every row after it,
      // and the routing bar was one of them: the move tore the bar down and
      // built a new one, so the dialog the user had open landed on the
      // torn-down state and Save closed it without routing anything
      // (#1289).
      // A viewport tall enough for the whole card: a ListView builds its
      // children lazily, and a field that is off screen is not in the tree at
      // all — so the field set would not change under the card.
      tester.view.physicalSize = const Size(500, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final todo = await _insertInboxTodo(db, id: 'o1', title: 'Plan party');
      await seedCurrentAction(
        db,
        outcomeId: 'o1',
        text: 'Email guest list',
        userId: _userId,
      );
      // A broadcast controller, so a provider that is created again can
      // listen again.
      final actions = StreamController<Action?>.broadcast();
      addTearDown(actions.close);
      final fired = <ProcessAction>[];

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        currentActionStream: actions.stream,
        onAfterRoute: (action) async => fired.add(action),
      ));
      await _pumpFrames(tester, frames: 5);

      await drainRealAsync(tester);
      // The Outcome has a current Action, so the Place and the time are here.
      actions.add(await db.actionDao.getCurrentAction('o1'));
      await _pumpFrames(tester, frames: 5);
      expect(find.text('PLACE'), findsOneWidget);
      expect(find.text('TIME'), findsOneWidget);

      await _scrollAndTap(tester, 'Next Action');
      await _pumpFrames(tester, frames: 10);
      expect(find.byType(NextActionDialog), findsOneWidget);

      // The Action goes while the dialog is open: the Place and the time
      // leave the card and every row after them moves up.
      actions.add(null);
      await _pumpFrames(tester, frames: 5);
      expect(find.text('PLACE'), findsNothing);
      expect(find.text('TIME'), findsNothing);

      await tester.tap(find.text('Save'));
      await _pumpFrames(tester, frames: 10);

      // The verdict the dialog asked for still lands. The routing write has to
      // land before the hook fires, so the hook is only counted once the real
      // event queue has drained.
      await drainRealAsync(tester);
      expect(fired, [ProcessAction.nextActionDialog]);
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    });
  });

  group('ClarifyCard — tag editing (#304)', () {
    late GtdDatabase db;
    // A controller we own so re-renders are deterministic and no drift `watch()`
    // timer survives disposal. Seed it before pumping and re-emit real DB state
    // after each mutation.
    late StreamController<List<Tag>> tagsCtrl;

    setUp(() {
      db = _openInMemory();
      tagsCtrl = StreamController<List<Tag>>();
    });
    tearDown(() async {
      await tagsCtrl.close();
      await db.close();
    });

    // Re-emit the live join-table state so the pickers rebuild against it.
    // pumpAndSettle so the StreamController event is delivered to the provider
    // (async) before the assertion inspects the rebuilt widget tree.
    Future<void> refreshTags(WidgetTester tester, String todoId) async {
      await drainRealAsync(tester);
      tagsCtrl.add(await _tagsOf(db, todoId));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'renders Project and Labels headings with empty-state placeholders',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-empty');

      await tester.pumpWidget(
        _harness(db, todo: todo, taskTagsStream: tagsCtrl.stream),
      );
      await tester.pumpAndSettle();

      expect(find.text('FOLDER'), findsOneWidget);
      expect(find.text('LABELS'), findsOneWidget);
      // Project picker's optional-state affordance.
      expect(find.text('No folder'), findsOneWidget);
      // Context picker's "add a tag" placeholder chip.
      expect(find.byKey(const Key('context_tag_picker_add')), findsOneWidget);

      // The order is the point: the Project picker sits under PROJECT and the
      // Label picker under LABELS. Without it, a single heading over both
      // pickers would still pass the two assertions above.
      final projectHeadingY = tester.getTopLeft(find.text('FOLDER')).dy;
      final projectPickerY =
          tester.getTopLeft(find.byType(ProjectPickerWidget)).dy;
      final labelsHeadingY = tester.getTopLeft(find.text('LABELS')).dy;
      final labelPickerY =
          tester.getTopLeft(find.byType(ContextTagPickerWidget)).dy;
      expect(projectHeadingY, lessThan(projectPickerY));
      expect(projectPickerY, lessThan(labelsHeadingY));
      expect(labelsHeadingY, lessThan(labelPickerY));

      // No visible copy of the old word is left on the card.
      expect(find.textContaining(RegExp('project', caseSensitive: false)),
          findsNothing);
    });

    testWidgets('assigning a context tag persists via DAO and renders selected',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-ctx-assign');
      final ctx = await _insertTag(db, id: 'c1', name: 'home', type: 'context');

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        contextTags: [ctx],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      await _openContextCloud(tester);
      await tester.tap(find.text('@home'));
      await tester.pumpAndSettle();
      await refreshTags(tester, 't-ctx-assign');

      expect(await _joinedTagIds(db, 't-ctx-assign'), contains('c1'));
      // The cloud's chip for an applied tag renders as a badge.
      final cloudChip = find.descendant(
        of: find.byKey(const Key('context_tag_picker_cloud')),
        matching: find.byKey(const Key('tag_chip_c1')),
      );
      expect(tester.widget<TagText>(cloudChip).selected, isTrue);
    });

    testWidgets('detaching a context tag removes the join row', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-ctx-remove');
      final ctx = await _insertTag(db, id: 'c1', name: 'home', type: 'context');
      await _assignTag(db, todoId: 't-ctx-remove', tagId: 'c1');
      tagsCtrl.add([ctx]);

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        contextTags: [ctx],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      // Tapping the applied chip in the picker's row removes it.
      await tester.tap(find.text('@home'));
      await tester.pumpAndSettle();
      await refreshTags(tester, 't-ctx-remove');

      expect(await _joinedTagIds(db, 't-ctx-remove'), isNot(contains('c1')));
    });

    testWidgets('assigning a project tag persists via DAO', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-proj-assign');
      final proj =
          await _insertTag(db, id: 'p1', name: 'Website', type: 'project');

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        projectTags: [proj],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      // Open the project picker dialog and select the project.
      await tester.tap(find.text('No folder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Website').last);
      await tester.pumpAndSettle();
      await refreshTags(tester, 't-proj-assign');

      expect(await _joinedTagIds(db, 't-proj-assign'), contains('p1'));
    });

    testWidgets('switching projects respects the single-project rule',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-proj-switch');
      final p1 = await _insertTag(db, id: 'p1', name: 'Alpha', type: 'project');
      final p2 = await _insertTag(db, id: 'p2', name: 'Beta', type: 'project');
      await _assignTag(db, todoId: 't-proj-switch', tagId: 'p1');
      tagsCtrl.add([p1]);

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        projectTags: [p1, p2],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Beta').last);
      await tester.pumpAndSettle();
      await refreshTags(tester, 't-proj-switch');

      final joined = await _joinedTagIds(db, 't-proj-switch');
      expect(joined, contains('p2'));
      expect(joined, isNot(contains('p1')),
          reason: 'enforceSingleProject swaps the old project for the new one');
    });

    // Orthogonality invariant (ARCHITECTURE.md): tag edits must not touch the
    // intent axis (next/maybe/trash), the delegate axis (person-tag join
    // rows), or the current Action. The invariant is independent of which intent
    // the row holds, so one representative value ('next') exercises the same
    // code path all three would.
    testWidgets('tag edits leave intent and delegate axis unchanged',
        (tester) async {
      const intent = 'next';
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('orth-$intent'),
            title: const Value('Task'),
            intent: const Value(intent),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      // The next-action axis lives on the `actions` table. Seeding it there
      // (rather than on the retired cursor column) is what makes the
      // orthogonality claim below actually protect anything.
      await seedCurrentAction(
        db,
        outcomeId: 'orth-$intent',
        text: 'Do the thing',
        userId: _userId,
      );
      final todo = (await db.todoDao.getTodo('orth-$intent'))!;
      final ctx =
          await _insertTag(db, id: 'c1', name: 'home', type: 'context');
      final proj =
          await _insertTag(db, id: 'p1', name: 'Website', type: 'project');
      // A pre-existing person tag on the row: it must survive every edit.
      final person =
          await _insertTag(db, id: 'per1', name: 'Alice', type: 'person');
      await _assignTag(db, todoId: 'orth-$intent', tagId: 'per1');
      tagsCtrl.add([person]);

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        contextTags: [ctx],
        projectTags: [proj],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      Future<void> expectInvariants() async {
        final row = await db.todoDao.getTodo('orth-$intent');
        expect(row?.intent, intent);
        expect((await db.actionDao.getCurrentAction('orth-$intent'))?.actionText,
            'Do the thing');
        expect(await _joinedTagIds(db, 'orth-$intent'), contains(person.id),
            reason: 'the delegate axis (person tag) is untouched');
      }

      // Assign context.
      await _openContextCloud(tester);
      await tester.tap(find.text('@home'));
      await tester.pumpAndSettle();
      await refreshTags(tester, 'orth-$intent');
      await expectInvariants();

      // Detach context.
      final cloudChip = find.descendant(
        of: find.byKey(const Key('context_tag_picker_cloud')),
        matching: find.byKey(const Key('tag_chip_c1')),
      );
      await tester.tap(cloudChip);
      await tester.pumpAndSettle();
      await refreshTags(tester, 'orth-$intent');
      await expectInvariants();

      // Assign project (scroll back up past the open tag cloud).
      await tester.scrollUntilVisible(find.text('No folder'), -200,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('No folder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Website').last);
      await tester.pumpAndSettle();
      await refreshTags(tester, 'orth-$intent');
      await expectInvariants();

      // Clear project.
      await tester.tap(find.text('Website'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove folder'));
      await tester.pumpAndSettle();
      await refreshTags(tester, 'orth-$intent');
      await expectInvariants();
    });

    testWidgets('tag edits autosave — no Save button in the Tags section',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-autosave');
      final ctx = await _insertTag(db, id: 'c1', name: 'home', type: 'context');

      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        contextTags: [ctx],
        taskTagsStream: tagsCtrl.stream,
      ));
      await tester.pumpAndSettle();

      await _openContextCloud(tester);
      await tester.tap(find.text('@home'));
      await tester.pumpAndSettle();
      await refreshTags(tester, 't-autosave');

      // Persisted with no intermediate Save affordance.
      expect(await _joinedTagIds(db, 't-autosave'), contains('c1'));
      expect(find.widgetWithText(ElevatedButton, 'Save'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);
    });

    testWidgets('person-tag editing is NOT available on the card',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't-no-person');
      // Seed a person tag; it must not be selectable from the card.
      await _insertTag(db, id: 'per1', name: 'Alice', type: 'person');

      await tester.pumpWidget(
        _harness(db, todo: todo, taskTagsStream: tagsCtrl.stream),
      );
      await tester.pumpAndSettle();

      // No person-tag chip and no path to the person picker sheet.
      expect(find.text('@Alice'), findsNothing);
      expect(find.byType(PersonTagPickerSheet), findsNothing);
    });

    // A project or label change that does not land must say so (#1259). The
    // chips read the live tag stream, so what they show after a failure is
    // already what is stored — only the message is missing.
    group('a failed tag change is reported', () {
      /// Lets the `unawaited` tag write reach the database and fail.
      Future<void> settleSave(WidgetTester tester) async {
        await tester.runAsync(() => pumpEventQueue());
        await _pumpFrames(tester, frames: 4);
      }

      Future<void> failWritesTo(GtdDatabase db, String table, String event) =>
          db.customStatement(
            'CREATE TRIGGER ${table}_${event}_fails BEFORE $event ON $table '
            "BEGIN SELECT RAISE(ABORT, '$table is unwritable'); END",
          );

      testWidgets('assigning a label that fails says so and stores no link',
          (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-label-insert');
        final ctx = await _insertTag(db, id: 'c1', name: 'home', type: 'context');

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          contextTags: [ctx],
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        await failWritesTo(db, 'todo_tags', 'INSERT');
        await _openContextCloud(tester);
        await tester.tap(find.text('@home'));
        await settleSave(tester);

        expect(find.text("Couldn't save the labels. Try again."),
            findsOneWidget);
        expect(await _joinedTagIds(db, 't-label-insert'), isNot(contains('c1')));
        final cloudChip = find.descendant(
          of: find.byKey(const Key('context_tag_picker_cloud')),
          matching: find.byKey(const Key('tag_chip_c1')),
        );
        expect(tester.widget<TagText>(cloudChip).selected, isFalse,
            reason: 'the label is not applied, so the cloud must not badge it');
      });

      testWidgets('removing a label that fails says so and keeps the link',
          (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-label-delete');
        final ctx = await _insertTag(db, id: 'c1', name: 'home', type: 'context');
        await _assignTag(db, todoId: 't-label-delete', tagId: 'c1');
        tagsCtrl.add([ctx]);

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          contextTags: [ctx],
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        await failWritesTo(db, 'todo_tags', 'DELETE');
        // Tapping the applied chip in the picker's row removes it.
        await tester.tap(find.text('@home'));
        await settleSave(tester);

        expect(find.text("Couldn't save the labels. Try again."),
            findsOneWidget);
        expect(await _joinedTagIds(db, 't-label-delete'), contains('c1'));
        expect(find.text('@home'), findsOneWidget,
            reason: 'the label is still applied, so it still shows');
      });

      testWidgets('switching project that fails says so and keeps the old '
          'project', (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-proj-switch-fails');
        final p1 = await _insertTag(db, id: 'p1', name: 'Alpha', type: 'project');
        final p2 = await _insertTag(db, id: 'p2', name: 'Beta', type: 'project');
        await _assignTag(db, todoId: 't-proj-switch-fails', tagId: 'p1');
        tagsCtrl.add([p1]);

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          projectTags: [p1, p2],
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        // The insert fails, so the removal of the old project must roll back
        // with it — they are one transaction.
        await failWritesTo(db, 'todo_tags', 'INSERT');
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta').last);
        await settleSave(tester);

        expect(find.byKey(filingFailedSnackBarKey), findsOneWidget);
        final joined = await _joinedTagIds(db, 't-proj-switch-fails');
        expect(joined, contains('p1'),
            reason: 'the old project is still stored');
        expect(joined, isNot(contains('p2')));
        // The picker's own row, not a bare text finder: the dialog that just
        // closed lists the same project names.
        expect(
          tester
              .widget<ProjectPickerWidget>(find.byType(ProjectPickerWidget))
              .currentTag
              ?.name,
          'Alpha',
        );
      });

      testWidgets('removing the project that fails says so and keeps it',
          (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-proj-remove-fails');
        final p1 = await _insertTag(db, id: 'p1', name: 'Alpha', type: 'project');
        await _assignTag(db, todoId: 't-proj-remove-fails', tagId: 'p1');
        tagsCtrl.add([p1]);

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          projectTags: [p1],
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        await failWritesTo(db, 'todo_tags', 'DELETE');
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove folder'));
        await settleSave(tester);

        expect(find.byKey(filingFailedSnackBarKey), findsOneWidget);
        expect(await _joinedTagIds(db, 't-proj-remove-fails'), contains('p1'));
        expect(
          tester
              .widget<ProjectPickerWidget>(find.byType(ProjectPickerWidget))
              .currentTag
              ?.name,
          'Alpha',
        );
      });

      testWidgets('creating a project that fails says so and leaves no '
          'project', (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-proj-create-fails');

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        await failWritesTo(db, 'tags', 'INSERT');
        await tester.tap(find.text('No folder'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('New folder'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Gamma');
        await tester.tap(find.text('Create'));
        await settleSave(tester);

        expect(find.text("Couldn't save the folder. Try again."),
            findsOneWidget);
        expect(find.text('No folder'), findsOneWidget);
        expect(await _joinedTagIds(db, 't-proj-create-fails'), isEmpty);
      });

      testWidgets('a project picked after the Outcome is deleted is not '
          'reported as a failed save', (tester) async {
        final todo = await _insertInboxTodo(db, id: 't-proj-deleted');
        final p1 = await _insertTag(db, id: 'p1', name: 'Alpha', type: 'project');

        await tester.pumpWidget(_harness(
          db,
          todo: todo,
          projectTags: [p1],
          taskTagsStream: tagsCtrl.stream,
        ));
        await tester.pumpAndSettle();

        await tester.runAsync(() => db.todoDao.deleteOutcome('t-proj-deleted'));
        await tester.tap(find.text('No folder'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alpha').last);
        await settleSave(tester);

        expect(find.textContaining("Couldn't save"), findsNothing,
            reason: 'a deleted Outcome is dropped silently, as it is today');
        expect(await _joinedTagIds(db, 't-proj-deleted'), isEmpty);
      });
    });
  });

  // The card seeded its fields from the first subject it saw and then ignored
  // the row for the rest of its life, so a change underneath it was invisible
  // and a delete left it looking editable. It now reconciles on every
  // emission (#427).
  group('ClarifyCard — live subject binding', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('Capture card adopts a change to an untouched field',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final feed = StreamController<Capture?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, captureStream: feed.stream),
      );
      feed.add(capture);
      await _pumpFrames(tester, frames: 5);
      expect(titleText(tester), 'Buy milk');

      // The row changes in local storage. Where the change came from is not
      // something this card can know, or needs to.
      await db.captureDao
          .updateFields('x', title: 'Buy oat milk', notes: 'Barista');
      await drainRealAsync(tester);
      feed.add(await db.captureDao.getCapture('x'));
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy oat milk');
      expect(notesText(tester), 'Barista');
    });

    testWidgets('Capture card leaves the field being edited alone',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final feed = StreamController<Capture?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, captureStream: feed.stream),
      );
      feed.add(capture);
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy almond milk');
      await tester.pump();

      await db.captureDao
          .updateFields('x', title: 'Buy oat milk', notes: 'Barista');
      await drainRealAsync(tester);
      feed.add(await db.captureDao.getCapture('x'));
      await _pumpFrames(tester, frames: 5);

      // Dirty field keeps the user's edit; the clean one takes the change.
      expect(titleText(tester), 'Buy almond milk');
      expect(notesText(tester), 'Barista');
    });

    testWidgets('Capture card stops being editable once the row is gone',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final feed = StreamController<Capture?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, captureStream: feed.stream),
      );
      feed.add(capture);
      await _pumpFrames(tester, frames: 5);
      expect(find.byKey(const Key('clarify_title')), findsOneWidget);

      await (db.delete(db.captures)..where((c) => c.id.equals('x'))).go();
      feed.add(null);
      await _pumpFrames(tester, frames: 5);

      expect(find.byKey(const Key('clarify_title')), findsNothing);
      expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
    });

    testWidgets('Outcome card adopts a change to an untouched field',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);

      await db.todoDao
          .updateFields('t', title: 'Buy oat milk', energyLevel: 'low');
      await drainRealAsync(tester);
      feed.add(await db.todoDao.getTodo('t'));
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy oat milk');
      // Energy is an Outcome column, so it reconciles the same way the text
      // does — the picker reflects the stored value.
      expect(
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected,
        'low',
      );
    });

    testWidgets('Outcome card stops being editable once the row is gone',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(find.byKey(const Key('clarify_title')), findsOneWidget);

      await db.todoDao.deleteOutcome('t');
      feed.add(null);
      await _pumpFrames(tester, frames: 5);

      expect(find.byKey(const Key('clarify_title')), findsNothing);
      expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
    });

    testWidgets('a failed Capture query renders an error, not a spinner',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final feed = StreamController<Capture?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, captureStream: feed.stream),
      );
      feed.addError(Exception('watch failed'));
      await _pumpFrames(tester, frames: 5);

      expect(find.byKey(ErrorSurface.surfaceKey), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // An error is not an absence — the row may well still be there.
      expect(find.byKey(const Key('clarify_subject_missing')), findsNothing);
    });

    testWidgets('a failed Outcome query renders an error, not a spinner',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.addError(Exception('watch failed'));
      await _pumpFrames(tester, frames: 5);

      expect(find.byKey(ErrorSurface.surfaceKey), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(const Key('clarify_subject_missing')), findsNothing);
    });
  });

  // Both DAOs read a bare `null` as "no change" and take a `clear*` flag to
  // null a column. The card used to omit those flags, so clearing a field
  // either wrote nothing at all (energy) or wrote `''` (notes). Each test
  // below seeds a non-null value first — without the seed the assertion would
  // hold whether or not the write happened.
  group('ClarifyCard — clearing a field nulls the column', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('deselecting energy on an Outcome nulls energy_level',
        (tester) async {
      final todo =
          await _insertInboxTodo(db, id: 't', energyLevel: 'high');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected,
        'high',
        reason: 'the seeded value must reach the picker, or the deselect '
            'below is not a deselect',
      );

      // Tapping the selected chip deselects it — the picker reports `null`.
      // The finder is scoped to the energy picker: the Priority picker above
      // it says the same three words.
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyEnergyPicker),
        'High',
      );
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect((await _rawTodoRow(db, 't')).energyLevel, isNull);

      // Second order: the write also has to move `_lastSavedEnergy`, or the
      // card's clean/dirty test reads the field as permanently dirty and no
      // incoming change is ever applied to it again.
      await db.todoDao.updateFields('t', energyLevel: 'low');
      feed.add(await db.todoDao.getTodo('t'));
      await _pumpFrames(tester, frames: 5);

      expect(
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected,
        'low',
        reason: 'the energy field must still adopt incoming changes after a '
            'deselect — it is clean, not dirty',
      );
    });

    testWidgets('a Priority picked on an Outcome saves, and a second tap '
        'stores null', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        isNull,
        reason: 'a fresh Outcome carries no Priority',
      );

      // Picking a level writes it.
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyPriorityPicker),
        'High',
      );
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect((await _rawTodoRow(db, 't')).priority, 1);

      // Tapping the selected level again takes it away.
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyPriorityPicker),
        'High',
      );
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect((await _rawTodoRow(db, 't')).priority, isNull);

      // A Priority arriving from sync shows, because the field is clean —
      // the write above moved the baseline with it.
      await db.todoDao.updateFields('t', priority: OutcomePriority.low);
      feed.add(await db.todoDao.getTodo('t'));
      await _pumpFrames(tester, frames: 5);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        OutcomePriority.low,
        reason: 'the Priority field must still adopt incoming changes after '
            'a deselect — it is clean, not dirty',
      );
    });

    testWidgets('clearing notes on an Outcome nulls the column, not empty '
        'string', (tester) async {
      final todo =
          await _insertInboxTodo(db, id: 't', notes: 'Ask the barista');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(notesText(tester), 'Ask the barista',
          reason: 'the seeded notes must reach the field, or clearing it '
              'below is not a clear');

      await tester.enterText(find.byKey(const Key('clarify_notes')), '');
      await _loseFocus(tester);

      expect((await _rawTodoRow(db, 't')).notes, isNull);
    });
  });

  // A Capture is the raw record of what the user captured. Clarification
  // produces structure from it; it never edits it (ADR-0023). These tests are
  // the pin for that: whatever is typed, and however the card is left, the
  // `captures` row must still hold what was seeded.
  //
  // `updated_at` is the sharpest available signal — CaptureDao.updateFields
  // always stamps it on any write — so an unchanged value means no write of
  // any kind reached the row, not merely that the columns happened to match.
  group('ClarifyCard \u2014 a Capture is never written (ADR-0023)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// Tears the card down and gives any fire-and-forget write a turn of the
    /// *real* event loop to land, so "nothing was written" is a claim about
    /// the write never being issued rather than about the test not waiting.
    Future<void> unmountAndDrain(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
    }

    testWidgets('typing a new title never reaches the row \u2014 not on a timer, '
        'not on dispose', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final seededUpdatedAt = capture.updatedAt;
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      // Past a focus loss and well past the debounce the card used to arm \u2014
      // the two triggers that used to write.
      await _loseFocus(tester);
      await _pumpFrames(tester);

      final beforeUnmount = await _rawCaptureRow(db, 'x');
      expect(beforeUnmount.title, 'Buy milk');
      expect(beforeUnmount.updatedAt, seededUpdatedAt);

      // Asserted before *and* after the unmount: a single post-unmount check
      // could not tell a live debounce from a dispose flush.
      await unmountAndDrain(tester);

      final afterUnmount = await _rawCaptureRow(db, 'x');
      expect(afterUnmount.title, 'Buy milk',
          reason: 'the Inbox shows what was captured, not the working copy');
      expect(afterUnmount.updatedAt, seededUpdatedAt);
    });

    testWidgets('clearing notes never reaches the row', (tester) async {
      final capture =
          await _insertCapture(db, id: 'x', notes: 'Ask the barista');
      final seededUpdatedAt = capture.updatedAt;
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);
      expect(notesText(tester), 'Ask the barista',
          reason: 'the seeded notes must reach the field, or clearing it '
              'below is not a clear');

      await tester.enterText(find.byKey(const Key('clarify_notes')), '');
      await _loseFocus(tester);
      await unmountAndDrain(tester);

      final row = await _rawCaptureRow(db, 'x');
      expect(row.notes, 'Ask the barista');
      expect(row.updatedAt, seededUpdatedAt);
    });

    testWidgets('the edit still reaches the Outcome the Capture is routed to',
        (tester) async {
      // The other half of the rule, and why it is not simply data loss: what
      // the user typed is the *interpretation*, and the interpretation is what
      // the Outcome is made of.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      await _routeCaptureToNext(tester);

      await drainRealAsync(tester);
      final outcomeId = (await db.captureDao.outcomeIdsForCapture('x')).single;
      expect((await _rawTodoRow(db, outcomeId)).title, 'Buy oat milk');
      expect((await _rawCaptureRow(db, 'x')).title, 'Buy milk',
          reason: 'routing is the moment the Capture is most tempting to '
              'rewrite, and the one where provenance matters most');
    });
  });

  // An Outcome is not provenance \u2014 editing one is ordinary editing, so
  // re-clarify saves title and notes the way `task_detail_screen` and
  // `active_focus_screen` do: on focus loss (ADR-0023).
  //
  // `dispose()` backs that up so the save does not depend on the Navigator
  // handing focus over on a pop — framework behaviour we do not own, whose
  // failure mode is a silent lost edit. It used to open by reading `databaseProvider`
  // off `ref`, which never worked \u2014 `StatefulElement.unmount()` marks the
  // element defunct before calling `state.dispose()`, and Riverpod asserts on
  // exactly that, so the write was never issued and the edit was lost with only
  // an uncaught teardown error to show for it (#529).
  group('ClarifyCard \u2014 an Outcome saves its text on focus loss', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// Tears the card down and lets its fire-and-forget flush reach the
    /// database. The flush is `unawaited`, so it needs a turn of the *real*
    /// event loop to land.
    Future<void> unmountWhileFocused(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
    }

    testWidgets('a title edit saves when the field loses focus',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      // Asserted *before* any unmount, or the dispose flush below would be
      // indistinguishable from the focus-loss save.
      await _loseFocus(tester);

      expect((await _rawTodoRow(db, 't')).title, 'Buy oat milk');
    });

    testWidgets('a title edit still saves when the card is torn down with the '
        'field focused', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      // No focus loss \u2014 straight to teardown, which is what a route pop does.
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await unmountWhileFocused(tester);

      expect((await _rawTodoRow(db, 't')).title, 'Buy oat milk');
    });

    testWidgets('notes cleared with the field focused still null the column',
        (tester) async {
      final todo =
          await _insertInboxTodo(db, id: 't', notes: 'Ask the barista');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);
      expect(notesText(tester), 'Ask the barista',
          reason: 'the seeded notes must reach the field, or clearing it '
              'below is not a clear');

      await tester.enterText(find.byKey(const Key('clarify_notes')), '');
      await unmountWhileFocused(tester);

      // `clearNotes` (#528): without the flag an emptied field stores `''`,
      // which every `notes == null` read treats as "has notes".
      expect((await _rawTodoRow(db, 't')).notes, isNull);
    });

    // Nothing else pins the other side of the dispose guard: a clean unmount,
    // with no edit at all, must issue no write. If the guard were ever made
    // unconditional, every unmount would bump `updated_at` on a row the user
    // never touched \u2014 which feeds sync arbitration and the trash list's
    // `ORDER BY COALESCE(last_clarified_at, updated_at, created_at)`.
    testWidgets('a clean dispose issues no write', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      final seededUpdatedAt = todo.updatedAt;
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      await unmountWhileFocused(tester);

      expect((await _rawTodoRow(db, 't')).updatedAt, seededUpdatedAt);
    });

    // A write must not outlive its subject (#447). The row is really deleted
    // while an edit is still in the field; the dispose flush finds it gone and
    // authors no op for the deleted entity.
    testWidgets('a title edit pending when the Outcome is deleted is dropped',
        (tester) async {
      final capture = RecordingDomainOpCapture();
      final todo = (await tester.runAsync(() async {
        await db.close();
        db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
        return _insertInboxTodo(db, id: 't', title: 'Buy milk');
      }))!;
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');

      await tester.runAsync(() => db.todoDao.deleteOutcome('t'));
      capture.clear();
      await unmountWhileFocused(tester);

      expect(await tester.runAsync(() => db.todoDao.getTodo('t')), isNull);
      expect(capture.forCollection(todosCollection), isEmpty);
    });

    testWidgets('a failing flush is logged rather than thrown into teardown',
        (tester) async {
      // The flush is `unawaited` and runs from `dispose()`, so a throwing DAO
      // has nowhere to go: the card is gone, `context` with it, and a SnackBar
      // is impossible. Uncaught, it escapes as an unhandled async error during
      // teardown — which reads as a framework fault rather than a lost edit,
      // and in a test takes an unrelated case down with it.
      final todo = await _insertInboxTodo(db, id: 't', title: 'Buy milk');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');

      // Closing the database is the one way to fail this write from outside
      // the card: it is issued after `dispose()` has already run, so nothing
      // in the widget tree is left to intercept.
      await db.close();
      await unmountWhileFocused(tester);

      expect(tester.takeException(), isNull);
    });
  });

  // The card hands its post-route bookkeeping to [ProcessToHandlers] as that
  // widget's own `onAfterRoute`, and keeps no error boundary of its own around
  // the host hook — the bar already runs it behind one. This is what makes the
  // absence safe rather than a swallowed failure.
  group('ClarifyCard — a failing host hook is still reported', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('the routing lands and the failure is reported', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        onAfterRoute: (_) async => throw StateError('cursor advance failed'),
      ));
      await _pumpFrames(tester, frames: 5);

      await _routeCaptureToNext(tester);

      expect(
        find.textContaining('Saved, but finishing up failed'),
        findsOneWidget,
        reason: 'the hook threw, and the user has to be told the bookkeeping '
            'did not finish',
      );
      expect(await _inboxIds(db), isEmpty,
          reason: 'the verdict itself landed — "try again" would be wrong '
              'advice, which is why this is not the write-failed message');
    });
  });

  // A Capture's text is never persisted (ADR-0023), so without retention Back
  // inside a Ceremony performance re-seeds the card from the untouched row and
  // the typing is gone. These tests drive the real unmount/remount — a test
  // that never unmounts cannot tell working retention from a State that simply
  // survived.
  group('ClarifyCard \u2014 retained drafts survive an unmount', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('typing, leaving and coming back finds the draft',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.enterText(
          find.byKey(const Key('clarify_notes')), 'Barista recommends it');
      await tester.pump();

      // Leave the card entirely, exactly as retreating the item cursor does
      // (the ValueKey changes, so the State is disposed).
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy oat milk');
      expect(notesText(tester), 'Barista recommends it');
      await drainRealAsync(tester);
      // …and still nothing was written to the row on the way through.
      expect((await _rawCaptureRow(db, 'x')).title, 'Buy milk');
    });

    testWidgets('the draft-only attributes come back too', (tester) async {
      // Energy, estimate and due date have no column on a Capture, so before
      // retention they were lost on every unmount, silently.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyEnergyPicker),
        'High',
      );
      await tester.pump();
      expect(find.byType(ClarifyEstimatePicker), findsOneWidget);
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyEstimatePicker),
        '30m',
      );
      await tester.pump();

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);

      expect(
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected,
        'high',
      );
      expect(
        tester
            .widget<ClarifyEstimateChip>(
                find.widgetWithText(ClarifyEstimateChip, '30m'))
            .selected,
        isTrue,
      );
    });

    testWidgets('a change that landed on a clean field is adopted on re-seed',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      // Only the notes are touched, so the title stays clean.
      await tester.enterText(find.byKey(const Key('clarify_notes')), 'Barista');
      await tester.pump();

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      // The row changes while no card is open — a replicated write, say.
      await db.captureDao.updateFields('x', title: 'Buy oat milk');
      final changed = (await db.captureDao.getCapture('x'))!;

      await tester.pumpWidget(
        _captureHarness(db, capture: changed, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy oat milk',
          reason: 'the clean field takes the incoming change');
      expect(notesText(tester), 'Barista',
          reason: 'the dirty field keeps the typing');
    });

    testWidgets('a dirty field is not clobbered by an incoming change',
        (tester) async {
      // Three distinct strings: seeded, typed, incoming. If any two coincide
      // the assertion holds whichever branch ran.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy almond milk');
      await tester.pump();

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      await db.captureDao.updateFields('x', title: 'Buy oat milk');
      final changed = (await db.captureDao.getCapture('x'))!;
      final feed = StreamController<Capture?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(_captureHarness(
        db,
        capture: changed,
        retention: retention,
        captureStream: feed.stream,
      ));
      feed.add(changed);
      await _pumpFrames(tester, frames: 5);
      expect(titleText(tester), 'Buy almond milk');

      // A *further* incoming change must still leave the field alone: the
      // card's live listener is not a one-shot. This says nothing about the
      // stale-baseline rule inside `seedFrom` — the card measures dirty as
      // "controller text ≠ baseline", so an advanced baseline would still read
      // dirty here and the push would still be ignored. That rule is provable
      // only where the baseline itself is observable, in
      // clarify_retention_test.dart.
      await db.captureDao.updateFields('x', title: 'Buy soy milk');
      await drainRealAsync(tester);
      feed.add(await db.captureDao.getCapture('x'));
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy almond milk');
    });

    testWidgets('the verdict discards the draft', (tester) async {
      // The card only stashes from `dispose()`, so a test that types and
      // routes without ever unmounting asserts against a store that has never
      // held an entry — `isNull` before, during and after, whatever the
      // production code does. The unmount/remount below is what makes the
      // discard falsifiable, and it is also the real scenario: type on a
      // Capture, step Back (stashing it), step forward, then route. Without
      // the discard that entry outlives its own verdict and seeds the card
      // again on any later visit, in either ceremony — the store is shared.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      // Back: the draft lands in the store.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
      expect(retention.read('x')?.title, 'Buy oat milk',
          reason: 'the entry the verdict has to clear must exist first');

      // Forward again, onto the same Capture, and route it.
      //
      // Next now reports `nextActionDialog` rather than plain `next` (#689),
      // which is exactly what makes this the regression test for
      // `ProcessActionEndsCaptureClarification`. While that extension answered
      // `false` for the modifier, `_discardRetainedDraft` would return early
      // here and the `dispose` below would stash the spent draft straight
      // back — a leak invisible to every other assertion in this file.
      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);
      await _routeCaptureToNext(tester);

      expect(retention.read('x'), isNull,
          reason: 'the verdict spends the draft: the interpretation is on the '
              'Outcome now');

      // …and the dispose that follows the verdict — the host advances its
      // cursor moments later — must not put it straight back.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      expect(retention.read('x'), isNull);
    });

    // `clarifyMode` is a *synced* preference, so it can flip while a card is
    // open — a change made on another device, or in Settings on this one.
    // ADR-0023 names three points at which a retained draft is discarded
    // (verdict, performance reset, process death); a mode flip is not one of
    // them, and it must not become one by accident.
    testWidgets('a flip to n-m mid-edit still stashes the typing',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();
      final mode = _MutableClarifyMode(ClarifyMode.oneToOne);
      final carved = StreamController<List<CarvedOutcome>>.broadcast();
      addTearDown(carved.close);

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        retention: retention,
        clarifyMode: mode,
        carvedOutcomes: carved.stream,
      ));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      // The preference changes underneath the open card. The n-m body renders
      // no text fields, so the typing is off screen from here on — but it is
      // still in the controller, and flipping back would show it again.
      mode.switchTo(ClarifyMode.nToM);
      await _pumpFrames(tester, frames: 5);
      carved.add(const []);
      await _pumpFrames(tester, frames: 5);
      expect(find.byKey(const Key('capture_text')), findsOneWidget,
          reason: 'the flip has to actually reach the n-m body, or the stash '
              'below is the ordinary 1-1 one');

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      expect(retention.read('x')?.title, 'Buy oat milk',
          reason: 'changing a display preference is not a verdict — it must '
              'not throw away what the user typed');
    });

    testWidgets('a pass through n-m leaves an existing draft intact',
        (tester) async {
      // The other half of the same removal: with the n-m body seeded from the
      // store like any other (`_initialiseFrom` runs before the mode is even
      // read), stashing on the way out writes the draft straight back rather
      // than clobbering it with the row.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');
      final retention = ClarifyRetention();
      final carved = StreamController<List<CarvedOutcome>>.broadcast();
      addTearDown(carved.close);
      retention.stash(
        'x',
        const RetainedClarifyDraft(
          title: 'Buy oat milk',
          notes: 'Barista recommends it',
          baselineTitle: 'Buy milk',
          baselineNotes: '',
        ),
      );

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        retention: retention,
        clarifyMode: _MutableClarifyMode(ClarifyMode.nToM),
        carvedOutcomes: carved.stream,
      ));
      await _pumpFrames(tester, frames: 5);
      carved.add(const []);
      await _pumpFrames(tester, frames: 5);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());

      // Back in 1-1, the draft must read exactly as it did before the n-m
      // visit — including its *dirty* state, which is what stops the row's
      // title from being adopted over the typing.
      await tester.pumpWidget(
        _captureHarness(db, capture: capture, retention: retention),
      );
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy oat milk');
      expect(notesText(tester), 'Barista recommends it');
    });

    testWidgets('with no store, leaving discards the typing', (tester) async {
      // The standalone screen and the Re-clarify route pass no store, so the
      // absence has to actually mean something.
      final capture = await _insertCapture(db, id: 'x', title: 'Buy milk');

      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpWidget(_captureHarness(db, capture: capture));
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), 'Buy milk');
    });
  });

  // A save that fails must say so, and the card must go back to what is
  // stored (#1259). Each test seeds a non-empty stored value first: without one
  // "shows the stored value" cannot be told apart from "shows nothing".
  group('ClarifyCard — a failed save is reported and the stored value shows '
      '(#1259)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// Makes every write that touches [column] fail, and only those — closing
    /// the database would break the reads the assertions below need.
    Future<void> failWritesTo(String column) => db.customStatement(
          'CREATE TRIGGER ${column}_save_fails BEFORE UPDATE OF $column '
          "ON todos BEGIN SELECT RAISE(ABORT, '$column is unwritable'); END",
        );

    Future<void> allowWritesTo(String column) =>
        db.customStatement('DROP TRIGGER ${column}_save_fails');

    /// Lets the `unawaited` save reach the database, fail, and report.
    Future<void> settleSave(WidgetTester tester) async {
      await _pumpFrames(tester);
      await tester.runAsync(() => pumpEventQueue());
      await _pumpFrames(tester, frames: 5);
    }

    /// Scrolls the card's list until [target] is built — the due-date row sits
    /// below the Priority, energy and estimate pickers, and a ListView does not
    /// build children it has not scrolled near.
    Future<void> reveal(WidgetTester tester, Finder target) async {
      for (var i = 0; i < 15 && target.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    String? energyShown(WidgetTester tester) =>
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected;

    testWidgets('a failed energy save says so and shows the stored level',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', energyLevel: 'high');
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(energyShown(tester), 'high',
          reason: 'the seeded value must reach the picker, or the pick below '
              'is not a change');

      await failWritesTo('energy_level');
      await _scrollAndTapIn(tester, find.byType(ClarifyEnergyPicker), 'Low');
      await settleSave(tester);

      expect(find.text("Couldn't save the energy level. Try again."),
          findsOneWidget);
      expect(energyShown(tester), 'high',
          reason: 'the card must show what is stored, not what was picked');
      expect((await _rawTodoRow(db, 't')).energyLevel, 'high');

      // The field is still live: a value arriving from storage after the
      // failure is adopted, so the failure has not left it permanently stuck.
      await allowWritesTo('energy_level');
      await db.todoDao.updateFields('t', energyLevel: 'low');
      feed.add(await db.todoDao.getTodo('t'));
      await _pumpFrames(tester, frames: 5);
      expect(energyShown(tester), 'low');
    });

    testWidgets('an estimate stored off the chips selects it and is kept',
        (tester) async {
      await _insertInboxTodo(db, id: 't');
      await db.todoDao.updateFields('t', timeEstimate: 45);
      final todo = (await db.todoDao.getTodo('t'))!;
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);

      // 45 is not one of the presets, so the picker draws a chip for it, and
      // that chip is the chosen one (#1504).
      expect(
        tester
            .widget<ClarifyEstimatePicker>(find.byType(ClarifyEstimatePicker))
            .selectedMinutes,
        45,
      );
      final chosen = tester
          .widgetList<ClarifyEstimateChip>(find.byType(ClarifyEstimateChip))
          .where((chip) => chip.selected)
          .map((chip) => chip.label);
      expect(chosen, ['45m']);

      // Opening and closing the picker without a tap keeps the value.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      expect((await _rawTodoRow(db, 't')).timeEstimate, 45);
    });

    testWidgets('a failed time-estimate save says so and shows the stored '
        'estimate', (tester) async {
      await _insertInboxTodo(db, id: 't');
      await db.todoDao.updateFields('t', timeEstimate: 30);
      final todo = (await db.todoDao.getTodo('t'))!;
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(
        tester
            .widget<ClarifyEstimatePicker>(find.byType(ClarifyEstimatePicker))
            .selectedMinutes,
        30,
      );

      await failWritesTo('time_estimate');
      await _scrollAndTapIn(tester, find.byType(ClarifyEstimatePicker), '1h');
      await settleSave(tester);

      expect(find.text("Couldn't save the time estimate. Try again."),
          findsOneWidget);
      expect(
        tester
            .widget<ClarifyEstimatePicker>(find.byType(ClarifyEstimatePicker))
            .selectedMinutes,
        30,
      );
      expect((await _rawTodoRow(db, 't')).timeEstimate, 30);
    });

    testWidgets('a failed Priority save says so and shows the stored level',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', priority: 1);
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        OutcomePriority.high,
      );

      await failWritesTo('priority');
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyPriorityPicker),
        'Low',
      );
      await settleSave(tester);

      expect(
          find.text("Couldn't save the Priority. Try again."), findsOneWidget);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        OutcomePriority.high,
      );
      expect((await _rawTodoRow(db, 't')).priority, 1);
    });

    testWidgets('a failed due-date clear says so and shows the stored date',
        (tester) async {
      await _insertInboxTodo(db, id: 't');
      final stored = DateTime.now().add(const Duration(days: 3));
      await db.todoDao.updateFields('t', dueDate: stored);
      final todo = (await db.todoDao.getTodo('t'))!;
      final feed = StreamController<Todo?>.broadcast();
      addTearDown(feed.close);

      await tester.pumpWidget(
        _harness(db, todo: todo, todoStream: feed.stream),
      );
      feed.add(todo);
      await _pumpFrames(tester, frames: 5);
      await reveal(tester, find.text(formatDueDateLabel(stored)));
      expect(find.text(formatDueDateLabel(stored)), findsOneWidget,
          reason: 'the seeded date must reach the button, or clearing it below '
              'is not a clear');
      expect(find.byType(ClarifyDueDateField), findsOneWidget,
          reason: 'the card renders the shared due-date field');

      await failWritesTo('due_date');
      final clear = find.byTooltip('Clear date');
      await tester.ensureVisible(clear);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(clear);
      await settleSave(tester);

      expect(
          find.text("Couldn't save the due date. Try again."), findsOneWidget);
      expect(find.text(formatDueDateLabel(stored)), findsOneWidget);
      expect((await _rawTodoRow(db, 't')).dueDate, isNotNull);
    });

    testWidgets('an energy level picked after the Outcome is deleted is not '
        'reported as a failed save', (tester) async {
      final todo = await _insertInboxTodo(db, id: 't', energyLevel: 'high');
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      // The card keeps showing its subject from a static stream, so the row
      // going is invisible to it — exactly the situation #447 covers.
      await tester.runAsync(() => db.todoDao.deleteOutcome('t'));
      await _scrollAndTapIn(tester, find.byType(ClarifyEnergyPicker), 'Low');
      await settleSave(tester);

      expect(find.textContaining("Couldn't save"), findsNothing,
          reason: 'a deleted Outcome is dropped silently, as it is today');
    });
  });

  // The clarify due picker offers today through a year ahead, so it has to
  // open on a day inside those bounds (#1508). An Outcome whose due date was
  // set elsewhere to more than a year ahead must still be editable here.
  group('ClarifyCard — the due-date picker opens inside its bounds (#1508)',
      () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        'a due date beyond a year ahead opens the picker on the last allowed '
        'day', (tester) async {
      // Calendar arithmetic, so a daylight-saving change inside the span
      // cannot move the day this expects.
      final now = DateTime(2026, 11, 23, 12);
      final beyond = DateTime(now.year, now.month, now.day + 400);
      final lastAllowed = DateTime(now.year, now.month, now.day + 365);

      final seeded =
          (await tester.runAsync(() => _insertInboxTodo(db, id: 't')))!;
      await tester.runAsync(
          () => db.todoDao.updateFields('t', dueDate: beyond));
      final todo =
          (await tester.runAsync(() => db.todoDao.getTodo('t'))) ?? seeded;
      await tester.pumpWidget(_harness(db, todo: todo, clock: () => now));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, formatDueDateLabel(beyond));
      await _pumpFrames(tester, frames: 10);

      expect(tester.takeException(), isNull,
          reason: 'a stored date outside the bounds must not trip the picker');
      expect(find.byType(DatePickerDialog), findsOneWidget);

      await tester.tap(find.text('OK'));
      await _pumpFrames(tester, frames: 10);
      await tester.runAsync(() => pumpEventQueue());

      final stored = (await tester.runAsync(() => _rawTodoRow(db, 't')))?.dueDate;
      expect(stored, isNotNull);
      expect(DateUtils.dateOnly(stored!.toLocal()), lastAllowed);
    });
  });

  // A value chosen in a picker that was opened before the subject went must not
  // land (#447). The row is really deleted while the modal is up; confirming it
  // then reaches the write seam, which finds the subject gone.
  group('ClarifyCard \u2014 a picker open when the subject is deleted', () {
    late GtdDatabase db;
    late RecordingDomainOpCapture capture;

    setUp(() {
      capture = RecordingDomainOpCapture();
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    });
    tearDown(() async => db.close());

    testWidgets('a due date picked after the Outcome is deleted is dropped',
        (tester) async {
      final todo = (await tester
          .runAsync(() => _insertInboxTodo(db, id: 't', title: 'Buy milk')))!;
      await tester.pumpWidget(_harness(db, todo: todo));
      await _pumpFrames(tester, frames: 5);

      // The due-date button sits below the Priority, energy and estimate
      // pickers, so the card's list may not have built it yet — scroll it
      // into view before tapping it.
      await _scrollAndTap(tester, 'Set date');
      await _pumpFrames(tester, frames: 10);
      expect(find.text('Set due date'), findsOneWidget);

      await tester.runAsync(() => db.todoDao.deleteOutcome('t'));
      capture.clear();
      await tester.tap(find.text('OK'));
      await _pumpFrames(tester, frames: 10);
      await tester.runAsync(() => pumpEventQueue());

      expect(await tester.runAsync(() => db.todoDao.getTodo('t')), isNull);
      expect(capture.forCollection(todosCollection), isEmpty);
      expect(find.textContaining("Couldn't save"), findsNothing,
          reason: 'a deleted Outcome is not a failed save');
    });

    testWidgets('a project picked after the Capture is deleted leaves no hint',
        (tester) async {
      final project = (await tester.runAsync(
          () => _insertTag(db, id: 'p1', name: 'Home', type: 'project')))!;
      final captured = (await tester
          .runAsync(() => _insertCapture(db, id: 'x', title: 'Buy milk')))!;
      await tester.pumpWidget(
          _captureHarness(db, capture: captured, projectTags: [project]));
      await _pumpFrames(tester, frames: 5);

      await tester.ensureVisible(find.text('No folder'));
      await tester.tap(find.text('No folder'));
      await _pumpFrames(tester, frames: 10);
      expect(find.text('Select folder'), findsOneWidget);

      await tester.runAsync(
          () => (db.delete(db.captures)..where((c) => c.id.equals('x'))).go());
      await tester.tap(find.text('Home'));
      await _pumpFrames(tester, frames: 10);
      await tester.runAsync(() => pumpEventQueue());

      final hints =
          await tester.runAsync(() => db.select(db.captureTags).get());
      expect(hints, isEmpty);
    });
  });

  group('ClarifyCard — Waiting For routes with the title-as-action fallback '
      'in one transaction (#709)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        'a failed Action write leaves the route unwritten, shows the failure '
        'and does not advance the host', (tester) async {
      final todo = await _insertInboxTodo(db, id: 'wf709', title: 'Chase quote');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));
      await db.customStatement(
        'CREATE TRIGGER actions_insert_fails BEFORE INSERT ON actions '
        "BEGIN SELECT RAISE(ABORT, 'actions is unwritable'); END",
      );
      final fired = <ProcessAction>[];
      await tester.pumpWidget(_harness(
        db,
        todo: todo,
        personTags: [
          Tag(
            id: 'alice',
            name: 'Alice',
            type: 'person',
            userId: _userId,
          ),
        ],
        onAfterRoute: (a) async => fired.add(a),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Waiting For');
      await _pumpFrames(tester, frames: 10);
      await tester.tap(find.text('Alice'));
      await _pumpFrames(tester, frames: 5);
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      final row = await db.todoDao.getTodo('wf709');
      expect(row?.lastClarifiedAt, todo.lastClarifiedAt,
          reason: 'the route and the Action commit together or not at all');
      expect(await db.todoDao.getPersonTagIdsForTodo('wf709'), isEmpty);
      expect(await db.actionDao.getCurrentAction('wf709'), isNull);
      expect(find.text('Operation failed. Please try again.'),
          findsOneWidget);
      expect(find.textContaining('Routed, but'), findsNothing,
          reason: 'the route did not land, so the partial-success text is a lie');
      expect(fired, isEmpty,
          reason: 'the review must not advance past a write that did not land');
    });
  });

  group('ClarifyCard — a stored person hint seeds Waiting For (#438)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets(
        'the hint in capture_tags preselects the picker and the delegate '
        'lands on the Outcome', (tester) async {
      final capture = await _insertCapture(db, id: 'ph', title: 'Chase quote');
      final alice =
          await _insertTag(db, id: 'alice', name: 'Alice', type: 'person');
      final bob = await _insertTag(db, id: 'bob', name: 'Bob', type: 'person');
      await db.captureDao.assignTagHint('ph', 'alice', _userId);

      await tester.pumpWidget(_captureHarness(
        db,
        capture: capture,
        personTags: [alice, bob],
        // The hint is read from storage, not injected into a draft.
        tagHintsStream:
            Stream.fromFuture(db.captureDao.tagHintsForCapture('ph')),
      ));
      await _pumpFrames(tester, frames: 5);

      await _scrollAndTap(tester, 'Waiting For');
      await _pumpFrames(tester, frames: 10);

      bool checked(String name) => tester
          .widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name))
          .value!;
      expect(checked('Alice'), isTrue);
      expect(checked('Bob'), isFalse);

      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      final outcomeId = (await db.captureDao.outcomeIdsForCapture('ph')).single;
      expect(await db.todoDao.getPersonTagIdsForTodo(outcomeId), {'alice'});
    });
  });

  // The suggested Outcome title from the phone's built-in model (#1433). The
  // row belongs to a Capture: an Outcome being re-clarified already has a
  // title, so the model is never asked for one.
  group('ClarifyCard — the suggested Outcome (#1433)', () {
    const suggestion = 'Teeth cleaned and checked for the year';

    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    testWidgets('Use puts the suggestion in the title field', (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'call dentist');
      final model = FakeOnDeviceModel(answer: suggestion);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, model: model),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);

      await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
      await _pumpFrames(tester, frames: 5);

      expect(titleText(tester), suggestion);
      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      await drainRealAsync(tester);
      expect((await _rawCaptureRow(db, 'x')).title, 'call dentist',
          reason: 'a suggestion never writes the Capture');
    });

    testWidgets('an accepted suggestion survives leaving and coming back',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'call dentist');
      final retention = ClarifyRetention();
      final model = FakeOnDeviceModel(answer: suggestion);
      // One container across the unmount, as a ceremony host has: the
      // suggestion lives in memory for as long as the app does.
      final container = ProviderContainer(
        overrides: _captureOverrides(db, capture: capture, model: model),
      );
      addTearDown(container.dispose);

      Widget card() => UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: ClarifyCard.forCapture(
                  captureId: capture.id,
                  tagSection: ClarifyTagSection.editablePickers,
                  retention: retention,
                ),
              ),
            ),
          );

      await tester.pumpWidget(card());
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());
      await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
      await _pumpFrames(tester, frames: 5);
      expect(titleText(tester), suggestion);

      // Leave the card entirely, exactly as retreating the item cursor does.
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const SizedBox()),
      );
      await tester.runAsync(() => pumpEventQueue());

      await tester.pumpWidget(card());
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      expect(titleText(tester), suggestion,
          reason: 'the retained draft carries the accepted title');
      expect(find.byKey(const Key('outcome_suggestion')), findsNothing,
          reason: 'an accepted suggestion is not offered again');
      expect(model.prompts, hasLength(1),
          reason: 'the model is asked once');
    });

    testWidgets('an accepted suggestion is not offered again after scrolling',
        (tester) async {
      // A short window, so the row near the top of the card can be scrolled
      // past the list's cache and built again on the way back.
      tester.view.physicalSize = const Size(400, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capture = await _insertCapture(db, id: 'x', title: 'call dentist');
      final model = FakeOnDeviceModel(answer: suggestion);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, model: model),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
      await _pumpFrames(tester, frames: 5);
      // The person words the suggestion their own way before filing it.
      await tester.enterText(
        find.byKey(const Key('clarify_title')),
        'Teeth cleaned',
      );
      await _pumpFrames(tester, frames: 5);

      // The card's body is a ListView, so scrolling far enough drops the row
      // and coming back builds a new one from what the card last built. A
      // card that never told its row the field had moved on would offer the
      // accepted suggestion a second time here.
      //
      // A row that is merely off screen still lives in the list's cache, so
      // it is looked for offstage too: only past the cache is it really gone.
      final list = find.byType(Scrollable).first;
      final row = find.byType(OutcomeSuggestionRow, skipOffstage: false);
      for (var i = 0; i < 20 && row.evaluate().isNotEmpty; i++) {
        await tester.drag(list, const Offset(0, -400));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        row,
        findsNothing,
        reason: 'the row never left the list cache, so this proves nothing',
      );

      // Back far enough for the title field to be on screen again, which puts
      // the row right under it back on screen too.
      final title = find.byKey(const Key('clarify_title'));
      for (var i = 0; i < 20 && title.evaluate().isEmpty; i++) {
        await tester.drag(list, const Offset(0, 400));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _pumpFrames(tester, frames: 5);

      expect(row, findsOneWidget);
      expect(find.byKey(const Key('outcome_suggestion')), findsNothing,
          reason: 'an accepted suggestion is not offered again');
      expect(model.prompts, hasLength(1),
          reason: 'the model is asked once');
    });

    testWidgets('a phone without the model leaves the fields where they were',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'call dentist');
      final model = FakeOnDeviceModel(ready: false);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, model: model),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      expect(model.prompts, isEmpty);
      // The row owns its spacing, so a row that draws nothing leaves the
      // space between the two fields exactly as it has always been.
      expect(
        tester.getTopLeft(find.byKey(const Key('clarify_notes'))).dy -
            tester.getBottomLeft(find.byKey(const Key('clarify_title'))).dy,
        12,
        reason: 'a phone without the model sees the card as it was',
      );
    });

    testWidgets('a visible suggestion leaves 12 px before the notes field',
        (tester) async {
      final capture = await _insertCapture(db, id: 'x', title: 'call dentist');
      final model = FakeOnDeviceModel(answer: suggestion);

      await tester.pumpWidget(
        _captureHarness(db, capture: capture, model: model),
      );
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
      // The tinted frame the person sees. The row's key sits on the box that
      // also holds its own 8 px top margin, so the frame is measured inside.
      final frame = find
          .descendant(
            of: find.byKey(const Key('outcome_suggestion')),
            matching: find.byType(DecoratedBox),
          )
          .first;
      // The row sits directly under the title field and brings its own 8 px
      // above; the 12 px below it is the card's own field spacing, so the
      // frame never touches the notes field. Same as the many-to-many form.
      expect(
        tester.getTopLeft(frame).dy -
            tester.getBottomLeft(find.byKey(const Key('clarify_title'))).dy,
        8,
        reason: 'the row brings its own space above and the card adds none',
      );
      expect(
        tester.getTopLeft(find.byKey(const Key('clarify_notes'))).dy -
            tester.getBottomLeft(frame).dy,
        12,
        reason: 'the suggestion must not touch the notes field',
      );
    });

    testWidgets('re-clarifying an Outcome never asks the model',
        (tester) async {
      final todo = await _insertInboxTodo(db, id: 'o1', title: 'Buy milk');
      final model = FakeOnDeviceModel(answer: suggestion);

      await tester.pumpWidget(_harness(db, todo: todo, model: model));
      await _pumpFrames(tester, frames: 5);
      await tester.runAsync(() => pumpEventQueue());

      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      expect(model.prompts, isEmpty,
          reason: 'an Outcome already has its title');
    });
  });
}

/// Opens the context picker's tag cloud (the dotted `+`), without settling:
/// callers that pump frames by hand must not wait on live streams.
Future<void> _openContextCloud(WidgetTester tester) async {
  final plus = find.byKey(const Key('context_tag_picker_add'));
  await tester.ensureVisible(plus);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(plus);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}
