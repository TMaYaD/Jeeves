import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/action_draft.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/inbox/inbox_clarify_screen.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/state_surfaces.dart';
import 'package:jeeves/sync/domain_op_capture.dart'
    show RecordingDomainOpCapture;
import 'package:jeeves/models/sublist_choice.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

// Use 'local' to match CurrentUserIdNotifier's default build() value.
const _userId = 'local';

TodosCompanion _companion({
  required String id,
  required String title,
  String? notes,
  String? energyLevel,
  int? timeEstimate,
}) {
  final now = DateTime.now();
  return TodosCompanion(
    id: Value(id),
    title: Value(title),
    notes: notes != null ? Value(notes) : const Value.absent(),
    energyLevel:
        energyLevel != null ? Value(energyLevel) : const Value.absent(),
    timeEstimate:
        timeEstimate != null ? Value(timeEstimate) : const Value.absent(),
    captureSource: const Value('manual'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  );
}

/// An Inbox Capture: `clarified_at` NULL. Captures carry only title and
/// notes — energy, time estimate and due date are Outcome attributes the
/// clarify card collects as draft state (ADR-0006).
CapturesCompanion _captureCompanion({
  required String id,
  required String title,
  String? notes,
}) {
  final now = DateTime.now();
  return CapturesCompanion(
    id: Value(id),
    title: Value(title),
    notes: notes != null ? Value(notes) : const Value.absent(),
    captureSource: const Value('manual'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  );
}

/// The Outcome a Capture was clarified into, via the provenance link.
Future<Todo?> _outcomeOf(GtdDatabase db, String captureId) async {
  final ids = await db.captureDao.outcomeIdsForCapture(captureId);
  if (ids.isEmpty) return null;
  return db.todoDao.getTodo(ids.single);
}

/// An Outcome's **raw** `energy_level` / `time_estimate` columns.
///
/// Deliberately a raw `select(db.todos)` and never [_outcomeOf] / `getTodo`:
/// those carry the D2 projection, which COALESCEs the *current Action's* value
/// over the column. A claim about what the column holds, read through the
/// projection, would resolve on the Action's own value and pass whether or not
/// the column was ever written — unfalsifiable.
Future<({String? energy, int? time})> _rawEffortColumns(
  GtdDatabase db,
  String outcomeId,
) async {
  final row = await (db.select(db.todos)..where((t) => t.id.equals(outcomeId)))
      .getSingle();
  return (energy: row.energyLevel, time: row.timeEstimate);
}

/// Scrolls [label] into view and taps it.
///
/// The destination buttons sit below the fold on the 800x600 test surface,
/// far enough down that they are not built at all until scrolled toward.
/// Being built still isn't enough to be tappable: a ListView builds children
/// within its cacheExtent while they remain below the viewport, and a tap at
/// such a widget's centre hit-tests empty space instead. Hence
/// drag-until-built, then ensureVisible.
Future<void> _scrollAndTap(WidgetTester tester, String label) async {
  for (var i = 0; i < 15 && find.text(label).evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.text(label), findsOneWidget,
      reason: 'the $label button never came into view');
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

/// Scrolls the button labelled [label] into view.
///
/// The routing bar sits below the fold on the 800x600 test surface, and the
/// clarify card grew a field — the Place chip (#1078) — so the bar is not
/// built at all until the card is scrolled toward it. Being built still is
/// not enough to be tappable: a ListView builds children within its
/// cacheExtent while they remain below the viewport, and a tap at such a
/// widget's centre hit-tests empty space instead. Hence drag-until-built,
/// then ensureVisible.
Future<void> _scrollToButton(WidgetTester tester, String label) async {
  for (var i = 0; i < 15 && find.text(label).evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.text(label), findsOneWidget,
      reason: 'the $label button never came into view');
  await tester.ensureVisible(find.text(label));
  await tester.pumpAndSettle();
}

/// Scrolls a label inside [scope] into view and taps it.
///
/// The Priority picker and the energy picker say the same three words, so a
/// bare `find.text` is ambiguous — the finder is scoped to the picker. The
/// drag comes first because the card's list builds its children lazily.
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

/// Scrolls the card back to its top.
///
/// The card's fields sit at the top and its routing bar at the bottom, and
/// the lazy list builds only what is near the viewport — so a test that
/// scrolled to the bar has to scroll back to look at the fields.
Future<void> _scrollToTop(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 400));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

/// Scrolls the card to its bottom.
///
/// The last destination sits at the end of the card's lazy list, so a test
/// that asserts on it — or on its absence — has to bring the whole tail into
/// the built range first. Without that, "not found" would prove only that the
/// list was never scrolled.
Future<void> _scrollToBottom(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

/// The routing bar's destination labels, top to bottom, as the user sees them.
///
/// Read off the whole screen rather than from inside the bar: the order is a
/// claim about what the user sees, not about a widget tree. The labels are
/// filtered to the bar's own, because the card renders other buttons — "Set
/// date" — that are not destinations.
List<String> _destinationLabels(WidgetTester tester) {
  const barLabels = <String>{
    'Next Action',
    'Waiting For',
    'Someday',
    'Make it a Habit',
    'Already done',
    'Discard Capture',
    'Done with this Capture',
  };
  final found = <({double dy, String label})>[];
  for (final button in find.byType(OutlinedButton).evaluate()) {
    final texts = find
        .descendant(
          of: find.byElementPredicate((element) => element == button),
          matching: find.byType(Text),
        )
        .evaluate();
    if (texts.isEmpty) continue;
    final label = (texts.first.widget as Text).data;
    if (label == null || !barLabels.contains(label)) continue;
    found.add((
      dy: tester
          .getTopLeft(find.byElementPredicate((element) => element == button))
          .dy,
      label: label,
    ));
  }
  found.sort((a, b) => a.dy.compareTo(b.dy));
  return [for (final entry in found) entry.label];
}

/// Confirms [NextActionDialog] with whatever phrase it opened seeded with.
///
/// The clarify card leaves the default-on `nextActionDialog` modifier on for a
/// Capture (#689), so Next opens the dialog before anything is written.
/// Accepting the seed is what reproduces the pre-#689 title-as-action result,
/// which is what every test below that is *about something else* wants.
Future<void> _acceptNextActionDialog(WidgetTester tester) async {
  expect(find.byType(NextActionDialog), findsOneWidget,
      reason: 'Next on a Capture opens the dialog before it writes anything');
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
}

/// Ids still in the Inbox, read with a plain select — awaiting a live drift
/// `watch()` inside `testWidgets` never completes under the test binding's
/// clock.
Future<List<String>> _inboxIds(GtdDatabase db) async {
  final rows = await (db.select(db.captures)
        ..where((c) => c.clarifiedAt.isNull()))
      .get();
  return [for (final r in rows) r.id];
}

/// A [ClarificationService] whose Capture-clarify write always fails, so the
/// screen's error path can be exercised against a real failure rather than a
/// simulated one.
///
/// **Extends** the real [DaoClarificationService] rather than implementing the
/// interface: every other method is the production one, so a test that reaches
/// past the override is still driving real behaviour, and a method added to
/// [ClarificationService] does not break this file (#454).
class _FailingClarificationService extends DaoClarificationService {
  _FailingClarificationService(super.db);

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) =>
      Future<String>.error(StateError('write failed'));
}

/// A [ClarificationService] whose Capture-clarify write parks on [gate], so a
/// test can observe the UI mid-write. Real service underneath — see
/// [_FailingClarificationService].
class _BlockingClarificationService extends DaoClarificationService {
  _BlockingClarificationService(super.db, this.gate);

  final Future<void> gate;

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    await gate;
    return super.clarifyCaptureToOutcome(
      captureId,
      to: to,
      userId: userId,
      title: title,
      notes: notes,
      dueDate: dueDate,
      priority: priority,
      action: action,
      personTagIds: personTagIds,
      followUp: followUp,
      tagIds: tagIds,
      sublist: sublist,
      outcomeId: outcomeId,
      now: now,
    );
  }
}

/// A [ClarificationService] whose n-m writes park on [gate], so a test can
/// observe the screen while a destination or the closing verdict is still
/// being saved. Real service underneath — see [_FailingClarificationService].
///
/// The three n-m writes are overridden together because the surface's escapes
/// must hold for *every* one of them: a destination ([carveOutcome]) and both
/// verdicts ([completeCaptureClarification], [discardCapture]).
class _BlockingNmClarificationService extends DaoClarificationService {
  _BlockingNmClarificationService(super.db, this.gate);

  final Future<void> gate;

  @override
  Future<String> carveOutcome(
    String captureId, {
    required String userId,
    required String title,
    RoutingKind? to,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    await gate;
    return super.carveOutcome(
      captureId,
      userId: userId,
      title: title,
      to: to,
      notes: notes,
      dueDate: dueDate,
      priority: priority,
      action: action,
      personTagIds: personTagIds,
      followUp: followUp,
      tagIds: tagIds,
      sublist: sublist,
      outcomeId: outcomeId,
      now: now,
    );
  }

  @override
  Future<void> completeCaptureClarification(
    String captureId, {
    DateTime? now,
  }) async {
    await gate;
    return super.completeCaptureClarification(captureId, now: now);
  }

  @override
  Future<void> discardCapture(String captureId, {DateTime? now}) async {
    await gate;
    return super.discardCapture(captureId, now: now);
  }
}

/// Whether the app-bar back button is currently tappable.
bool _backEnabled(WidgetTester tester) =>
    tester
        .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new))
        .onPressed !=
    null;

/// A [ClarifyModeNotifier] pinned to one mode.
///
/// The real notifier reads the synced preference, which is a database round
/// trip; a test that needs a specific mode says which one it wants.
class _FixedClarifyMode extends ClarifyModeNotifier {
  _FixedClarifyMode(this.mode);
  final ClarifyMode mode;
  @override
  ClarifyMode build() => mode;
}

/// Feeds [captureProvider] without subscribing to a live drift `watch()`.
///
/// The screen binds to the Capture live, so the stream behind that provider is
/// what a test uses to make the row change (or disappear) underneath an open
/// screen. A real `watch()` would leave drift's StreamQueryStore holding a
/// pending timer and hang `pumpAndSettle` (docs/TESTING.md), so tests write to
/// the database and then push the re-read row — or `null` for a delete — down
/// this controller themselves.
class _CaptureFeed {
  final _controller = StreamController<Capture?>.broadcast();

  Stream<Capture?> get stream => _controller.stream;

  /// Re-reads [captureId] from local storage and emits it, exactly as a live
  /// query would after a write lands.
  Future<void> emitFrom(GtdDatabase db, String captureId) async =>
      _controller.add(await db.captureDao.getCapture(captureId));

  /// The row is gone from local storage. That is the complete signal the UI
  /// gets — it carries no notion of *why* (ARCHITECTURE.md § two-stage
  /// boundary).
  void emitMissing() => _controller.add(null);

  /// The live query itself failed. Distinct from [emitMissing]: local storage
  /// has not said the row is gone, it has not said anything.
  void emitError() => _controller.addError(Exception('watch failed'));

  Future<void> close() => _controller.close();
}

/// An Inbox that holds a live listener on the subject, so the autoDispose
/// [captureProvider] is already in `AsyncData` when the clarify screen mounts.
class _LiveSubjectInbox extends ConsumerWidget {
  const _LiveSubjectInbox({required this.captureId});

  final String captureId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(captureProvider(captureId));
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => context.push('/inbox/$captureId/clarify'),
          child: const Text('Clarify'),
        ),
      ),
    );
  }
}

Widget _buildApp(
  GtdDatabase db,
  String captureId, {
  ClarificationService? clarificationService,
  List<Tag>? personTags,
  _CaptureFeed? captureFeed,
  // Starts on the Inbox with a live listener already bound to the subject, so
  // the autoDispose provider is holding data by the time the clarify screen
  // mounts. Reproduces the real ordering: the screen is not always the thing
  // that brings the subject into existence.
  bool subjectAlreadyLive = false,
  // The clarify mode the card renders in. Left null where the real notifier's
  // default (one-to-one) is what the test wants; set to reach the n-m body.
  ClarifyMode? clarifyMode,
  // Feeds `carvedOutcomesProvider`, which only the n-m body subscribes to.
  // The real provider is a live drift `watch()` and leaves a pending timer
  // behind on dispose, so an n-m test has to feed it a one-shot stream.
  Stream<List<CarvedOutcome>>? carvedOutcomes,
}) {
  return ProviderScope(
    overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      // The screen's live subject binding. Default to a one-shot read of the
      // stored row: enough for the screen to render, with no pending timer.
      captureProvider(captureId).overrideWith(
        (_) => captureFeed?.stream ??
            Stream.fromFuture(db.captureDao.getCapture(captureId)),
      ),
      if (clarificationService != null)
        clarificationServiceProvider.overrideWithValue(clarificationService),
      // Only the Waiting For flow opens the person picker. Override with a
      // single-value stream there so drift's StreamQueryStore (which leaves a
      // pending timer behind on dispose) is never subscribed to.
      if (personTags != null)
        personTagsProvider.overrideWith((ref) => Stream.value(personTags)),
      if (clarifyMode != null)
        clarifyModeProvider.overrideWith(() => _FixedClarifyMode(clarifyMode)),
      if (carvedOutcomes != null)
        carvedOutcomesProvider(captureId).overrideWith((_) => carvedOutcomes),
    ],
    child: MaterialApp.router(
      routerConfig: GoRouter(
        // Nest the clarify route under /inbox so pop() has a page to return to.
        initialLocation: subjectAlreadyLive
            ? '/inbox'
            : '/inbox/$captureId/clarify',
        routes: [
          GoRoute(
            path: '/inbox',
            builder: (context, _) => subjectAlreadyLive
                ? _LiveSubjectInbox(captureId: captureId)
                : const Scaffold(body: Text('Inbox')),
            routes: [
              GoRoute(
                path: ':id/clarify',
                builder: (context, state) =>
                    InboxClarifyScreen(captureId: state.pathParameters['id']!),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// The n-m choices whose save must hold the screen's escapes (#1254).
///
/// A destination ([_NmChoice.endsClarify] false) carves an Outcome and leaves
/// the Capture in the Inbox; a verdict ends the clarify act and the screen
/// leaves with it.
class _NmChoice {
  const _NmChoice({
    required this.label,
    this.linkedOutcome = false,
    this.needsTitle = false,
    this.endsClarify = false,
  });

  final String label;

  /// Whether the Capture already claims an Outcome — which is what turns the
  /// verdict into "Done with this Capture" and collapses the form.
  final bool linkedOutcome;

  /// Whether the form must name an Outcome first, so the destination is live.
  final bool needsTitle;

  final bool endsClarify;
}

const _nmChoices = <_NmChoice>[
  // Someday opens no dialog, so it is the plainest destination to hold open.
  _NmChoice(label: 'Someday', needsTitle: true),
  _NmChoice(label: 'Discard Capture', endsClarify: true),
  _NmChoice(
    label: 'Done with this Capture',
    linkedOutcome: true,
    endsClarify: true,
  ),
];

void main() {
  setUpAll(configureSqliteForTests);

  group('InboxClarifyScreen', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() => db.close());

    testWidgets('pins the global capture action in the bar (#458)',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      // Direct find.byKey: the pinned slot never overflows.
      expect(find.byKey(const Key('capture_action')), findsOneWidget);
    });

    testWidgets(
        'Next Action carves a linked Outcome, stamps the Capture, and clears '
        'the Inbox', (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // Clarifying creates an Outcome rather than flipping a column, and the
      // link back to the Capture is the provenance record (ADR-0006).
      await drainRealAsync(tester);
      final outcome = await _outcomeOf(db, 'x');
      expect(outcome, isNotNull);
      expect(outcome!.lastClarifiedAt, isNotNull);
      expect(outcome.title, 'Buy milk');
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNotNull);
      // And the clarified Capture leaves the Inbox.
      expect(await _inboxIds(db), isEmpty);
    });

    testWidgets('Waiting For delegates the Capture and returns to the Inbox',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Ask Bob'));
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));

      await tester.pumpWidget(_buildApp(
        db,
        'x',
        personTags: [
          Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId),
        ],
      ));
      await tester.pumpAndSettle();

      // Waiting For sits below the default 800x600 test viewport.
      await _scrollToButton(tester, 'Waiting For');
      await tester.tap(find.text('Waiting For'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      // The picker's confirm is a FilledButton labelled "Done"; the route bar
      // carries its own "Done" — disambiguate by widget type.
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();

      // The whole chain: the picker returns the selection, the routing write
      // carves the Outcome with the delegate attached, and only then does the
      // screen pop — so the Inbox is what the user lands on.
      await drainRealAsync(tester);
      final outcome = await _outcomeOf(db, 'x');
      expect(outcome, isNotNull);
      expect(
        await db.todoDao.getPersonTagIdsForTodo(outcome!.id),
        contains('alice'),
      );
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNotNull);
      expect(find.text('Inbox'), findsOneWidget);
    });

    testWidgets('discarding an untitled Capture keeps its original title',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Half a thought'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('clarify_title')), '');
      await tester.pump();

      await _scrollAndTap(tester, 'Discard Capture');

      // Discard stays enabled with a blank title so an unnamed fragment can be
      // thrown away — but the Capture is the provenance record of *what* was
      // discarded, so the blank must not be written over it.
      await drainRealAsync(tester);
      final capture = (await db.captureDao.getCapture('x'))!;
      expect(capture.clarifiedAt, isNotNull);
      expect(capture.title, 'Half a thought');
    });

    // The destination list holds decisions. "Skip" was never one of them —
    // it only left the screen — so it is gone from both modes (#1067).
    for (final mode in ClarifyMode.values) {
      testWidgets('the destinations offer no Skip (${mode.name})',
          (tester) async {
        await db.captureDao
            .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

        await tester.pumpWidget(_buildApp(
          db,
          'x',
          clarifyMode: mode,
          // The n-m body subscribes to the carved Outcomes; the real provider
          // is a live drift watch that leaves a pending timer behind.
          carvedOutcomes: Stream.value(const <CarvedOutcome>[]),
        ));
        await tester.pumpAndSettle();

        await _scrollToBottom(tester);

        // The last destination is built, so "no Skip" is an observation and
        // not a list that was never scrolled.
        expect(find.text('Make it a Habit'), findsOneWidget);
        expect(find.text('Skip'), findsNothing);
      });
    }

    // #1066: the destinations are read as one list, and "Make it a Habit"
    // sits among them — after Someday, before the closing verdict.
    for (final mode in ClarifyMode.values) {
      testWidgets('the destinations sit in order (${mode.name})',
          (tester) async {
        await db.captureDao
            .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

        await tester.pumpWidget(_buildApp(
          db,
          'x',
          clarifyMode: mode,
          // The n-m body subscribes to the carved Outcomes; the real provider
          // is a live drift watch that leaves a pending timer behind.
          carvedOutcomes: Stream.value(const <CarvedOutcome>[]),
        ));
        await tester.pumpAndSettle();

        await _scrollToBottom(tester);

        expect(_destinationLabels(tester), [
          'Next Action',
          'Waiting For',
          'Someday',
          'Make it a Habit',
          'Already done',
          'Discard Capture',
        ]);
      });
    }

    testWidgets(
        'Make it a Habit sits above the completing verdict in n-m mode',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Buy milk',
        userId: _userId,
      );
      await db.captureDao.linkOutcome('x', 'o1', _userId);

      // The real provider is a live drift watch, which leaves a pending timer
      // behind on dispose — so the link list is read once, inside `runAsync`
      // (the only way real async completes in a widget-test body), and fed as
      // a one-shot stream.
      final carved = await tester.runAsync(
        () => db.captureDao.watchCarvedOutcomes('x').first,
      );
      expect(carved, isNotNull);

      await tester.pumpWidget(_buildApp(
        db,
        'x',
        clarifyMode: ClarifyMode.nToM,
        carvedOutcomes: Stream.value(carved!),
      ));
      await tester.pumpAndSettle();

      await _scrollToBottom(tester);

      // The Capture has already yielded an Outcome, so the closing verdict
      // is "Done with this Capture" and the destinations are hidden.
      expect(_destinationLabels(tester), [
        'Make it a Habit',
        'Done with this Capture',
      ]);
    });

    // #1254: in n-m mode the bar never told the screen it was saving, so Back
    // stayed live while a destination or the closing verdict was written —
    // the write then landed against a screen the user had already left, with
    // no feedback and nowhere for a failure to report.
    //
    // Each choice is driven with the save held open, and then both ways: it
    // succeeds, and it fails. The failure half is what shows the escapes come
    // back — a guard that latched shut would strand the user on the screen.
    for (final choice in _nmChoices) {
      for (final succeeds in [true, false]) {
        testWidgets(
            'Back and platform back hold while "${choice.label}" is saved in n-m '
            '(${succeeds ? 'and reopen when it lands' : 'and reopen when it fails'})',
            (tester) async {
          await db.captureDao
              .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));
          if (choice.linkedOutcome) {
            await db.todoDao.insertOutcome(
              id: 'o1',
              title: 'Buy milk',
              userId: _userId,
            );
            await db.captureDao.linkOutcome('x', 'o1', _userId);
          }

          // The real provider is a live drift watch, which leaves a pending
          // timer behind on dispose — so the link list is read once, inside
          // `runAsync`, and fed as a one-shot stream.
          final carved = choice.linkedOutcome
              ? await tester.runAsync(
                  () => db.captureDao.watchCarvedOutcomes('x').first,
                )
              : const <CarvedOutcome>[];

          final gate = Completer<void>();
          await tester.pumpWidget(_buildApp(
            db,
            'x',
            clarificationService: _BlockingNmClarificationService(db, gate.future),
            clarifyMode: ClarifyMode.nToM,
            carvedOutcomes: Stream.value(carved!),
          ));
          await tester.pumpAndSettle();

          // A destination carves an Outcome, so the form must name one —
          // otherwise the buttons are disabled for a blank title and the tap
          // below would prove nothing.
          if (choice.needsTitle) {
            await tester.enterText(
                find.byKey(const Key('outcome_title')), 'Book the flights');
            await tester.pumpAndSettle();
          }

          expect(_backEnabled(tester), isTrue,
              reason: 'nothing is being saved yet');

          await _scrollToButton(tester, choice.label);
          await tester.tap(find.text(choice.label));
          await tester.pump();

          expect(_backEnabled(tester), isFalse,
              reason: 'the escapes shut with the tap that started the write');

          // Platform back is the escape no widget owns, so drive it for real
          // rather than reading `canPop` off the PopScope. `pumpAndSettle`,
          // not `pump`: the pop is an animated route transition, so one frame
          // would leave the outgoing screen in the tree either way.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(InboxClarifyScreen), findsOneWidget,
              reason: 'system back must not pop the screen mid-write');

          if (succeeds) {
            gate.complete();
          } else {
            gate.completeError(StateError('write failed'));
          }
          await tester.pumpAndSettle();

          if (succeeds && choice.endsClarify) {
            // A verdict leaves: the screen pops itself once the write lands,
            // so there is no back arrow left to reopen. This is also the proof
            // that the guard stops the *user's* back and not the screen's own
            // exit.
            expect(find.byType(InboxClarifyScreen), findsNothing);
            await drainRealAsync(tester);
            expect((await db.captureDao.getCapture('x'))!.clarifiedAt,
                isNotNull);
            return;
          }

          if (!succeeds) {
            // The bar owns the tap, so it reports the failure itself.
            expect(find.text('Operation failed. Please try again.'),
                findsOneWidget);
          }
          expect(_backEnabled(tester), isTrue,
              reason: 'the escapes reopen once the write has settled');

          expect(find.byType(InboxClarifyScreen), findsOneWidget);
          await drainRealAsync(tester);
          expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull,
              reason: 'only a verdict ends the clarify act');
          if (succeeds) {
            // A destination carves one Outcome and leaves the Capture in the
            // Inbox for the next one.
            expect(await db.captureDao.outcomeIdsForCapture('x'), hasLength(1));
          }

          // And the escapes really work again.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(InboxClarifyScreen), findsNothing);
        });
      }
    }

    // The escapes must shut with the tap, not a frame later: the guard has to
    // be read when the back arrives, because a rebuild has not happened yet
    // between the tap that starts a write and a back that lands in the same
    // frame. The loop above pumps before it sends back, so it cannot see this
    // window; this one does not pump at all.
    for (final platformBack in [true, false]) {
      testWidgets(
          '${platformBack ? 'platform back' : 'the app-bar back arrow'} arriving '
          'before the first rebuild does not leave while "Someday" is saved '
          'in n-m', (tester) async {
        await db.captureDao
            .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

        final gate = Completer<void>();
        await tester.pumpWidget(_buildApp(
          db,
          'x',
          clarificationService: _BlockingNmClarificationService(db, gate.future),
          clarifyMode: ClarifyMode.nToM,
          carvedOutcomes: Stream.value(const <CarvedOutcome>[]),
        ));
        await tester.pumpAndSettle();

        await tester.enterText(
            find.byKey(const Key('outcome_title')), 'Book the flights');
        await tester.pumpAndSettle();

        await _scrollToButton(tester, 'Someday');
        await tester.tap(find.text('Someday'));
        // No pump: the screen has not rebuilt since the tap, so a guard that is
        // only read at build time still says the screen may leave.
        if (platformBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(
              find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new));
        }
        await tester.pumpAndSettle();

        expect(find.byType(InboxClarifyScreen), findsOneWidget,
            reason: 'the write is still in flight, so the screen must stay');
        await drainRealAsync(tester);
        expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull);

        gate.complete();
        await tester.pumpAndSettle();

        // And the escape still works once the write has landed.
        expect(_backEnabled(tester), isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(InboxClarifyScreen), findsNothing);
      });
    }

    for (final platformBack in [false, true]) {
      testWidgets(
          '${platformBack ? 'Platform back' : 'The app-bar back arrow'} '
          'leaves the Capture in the Inbox and carves nothing', (tester) async {
        await db.captureDao
            .insertCapture(_captureCompanion(id: 'x', title: 'Deferred'));

        await tester.pumpWidget(_buildApp(db, 'x'));
        await tester.pumpAndSettle();

        if (platformBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(
              find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new));
        }
        await tester.pumpAndSettle();

        // The screen is gone, and the Capture is untouched: no verdict, no
        // Outcome, and it is still in the Inbox.
        expect(find.byType(InboxClarifyScreen), findsNothing);
        await drainRealAsync(tester);
        expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull);
        expect(await _outcomeOf(db, 'x'), isNull);
        expect(await _inboxIds(db), ['x']);
      });
    }

    testWidgets(
        'the pinned capture action is suppressed while a write is in flight',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      final gate = Completer<void>();
      await tester.pumpWidget(_buildApp(
        db,
        'x',
        clarificationService: _BlockingClarificationService(db, gate.future),
      ));
      await tester.pumpAndSettle();

      // Present before routing starts — the capture action lives in the bar, so
      // it needs no scrolling.
      expect(find.byKey(const Key('capture_action')), findsOneWidget);

      await _scrollToButton(tester, 'Next Action');
      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pump();

      // Capture opens a modal from this route; leaving it live mid-write is the
      // same exposure the back arrow is gated against. Suppress it alongside
      // that one, so no Capture sheet can be opened over an already-clarified
      // subject during the guarded window.
      expect(find.byKey(const Key('capture_action')), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      expect(await _outcomeOf(db, 'x'), isNotNull);
    });

    testWidgets('every navigation escape is shut while a write is in flight',
        (tester) async {
      await db.captureDao.insertCapture(
        _captureCompanion(id: 'x', title: 'Buy milk'),
      );

      final gate = Completer<void>();
      await tester.pumpWidget(_buildApp(
        db,
        'x',
        clarificationService: _BlockingClarificationService(db, gate.future),
      ));
      await tester.pumpAndSettle();

      // Edit the title so the write in flight is carrying something: the
      // routing verdict reads the draft at tap time and mints the Outcome
      // from it.
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'New title');
      await tester.pump();
      expect(_backEnabled(tester), isTrue);

      await _scrollToButton(tester, 'Next Action');
      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();

      // The guarded window opens with the *tap*, not with the write: the
      // routing verdict latches before [NextActionDialog] is shown, so the
      // escapes are already shut while the user is still typing the phrase.
      expect(_backEnabled(tester), isFalse,
          reason: 'the dialog is inside the guarded window too');

      // Save before driving platform back, or the pop would land on the
      // dialog — the topmost route — and say nothing about the screen's own
      // guard. Settle so the dialog is fully gone by the time it is driven.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(NextActionDialog), findsNothing);

      // The app-bar button and platform back are separate escapes; either
      // one popping here leaves the routing verdict landing against a screen
      // the user has already left — the tap gives no feedback and a failure
      // has nowhere to report.
      expect(_backEnabled(tester), isFalse);

      // Platform back is the escape no widget owns, so drive it for real
      // rather than reading `canPop` off the PopScope. Assert on the app-bar
      // title, not a ListView child: the `ensureVisible` above scrolled the
      // title field out of the cache extent, so it is no longer built.
      // `pumpAndSettle`, not `pump`: the pop is an animated route transition,
      // so a single frame leaves the outgoing screen still in the tree and the
      // assertion below would hold whether or not the guard did anything.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Clarify'), findsOneWidget,
          reason: 'system back must not pop the screen mid-write');

      gate.complete();
      await tester.pumpAndSettle();

      // The edit lands on the Outcome — that is what clarification produces.
      await drainRealAsync(tester);
      expect((await _outcomeOf(db, 'x'))!.title, 'New title');
      // …and not on the Capture, which keeps the raw fragment (ADR-0023).
      expect((await db.captureDao.getCapture('x'))!.title, 'Buy milk');
    });

    testWidgets('empty title does not clarify the Capture', (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Has title'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('clarify_title')), '');
      await tester.pump();

      await _scrollToButton(tester, 'Next Action');
      await tester.tap(find.text('Next Action'), warnIfMissed: false);
      await tester.pumpAndSettle();

      // An Outcome must be nameable, so the button is disabled and the tap is
      // a no-op: the Capture stays in the Inbox, and the dialog never opens.
      // This is why #689 adds no blank-title guard of its own — the arm #691
      // left stalling in `_nextWithDialog` is unreachable from this surface,
      // so a second runtime check would be dead code.
      expect(find.byType(NextActionDialog), findsNothing);
      await drainRealAsync(tester);
      expect(await _outcomeOf(db, 'x'), isNull);
      expect((await db.captureDao.getCapture('x'))!.clarifiedAt, isNull);
      // The error is on the title field, at the top of the card.
      await _scrollToTop(tester);
      expect(find.text('Title is required to process'), findsOneWidget);
    });

    testWidgets('clarifying an untouched Capture invents no attributes',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      // The real service, with nothing wrapped around it: what the screen sent
      // is exactly what the row now holds, so the row is the assertion.
      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // Nothing was entered, so nothing may be fabricated into the Outcome.
      await drainRealAsync(tester);
      final outcome = (await _outcomeOf(db, 'x'))!;
      expect(outcome.notes, isNull);
      expect(outcome.dueDate, isNull);
      // Effort read raw: the D2 projection COALESCEs the current Action's
      // values over the columns, so `outcome.energyLevel` would resolve on the
      // Action and pass whether or not the column was written.
      expect(await _rawEffortColumns(db, outcome.id), (energy: null, time: null));
      // …and the birth Action invented none either — the draft carried no
      // effort, so neither grain may have any.
      final action = await db.actionDao.getCurrentAction(outcome.id);
      expect(action?.energyLevel, isNull);
      expect(action?.timeEstimate, isNull);
    });

    testWidgets('effort set on the card travels as one ActionDraft — onto the '
        'Outcome columns and through them onto the birth Action',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyEnergyPicker),
        'High',
      );
      await tester.pump();
      await _scrollAndTapIn(
        tester,
        find.byType(ClarifyEstimatePicker),
        '30m',
      );
      await tester.pump();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // That both grains carry the same pair is what says the card composed
      // one ActionDraft rather than three loose fields: the columns are
      // written from the draft and the birth Action is seeded from them, so
      // effort split across two paths would show up as a mismatch here.
      // ClarifyDraft.assemble's own unit tests pin the composition directly.
      //
      // The raw columns (D1/D3 draft store) — read raw, because a current
      // Action exists on this route and the projection's COALESCE would
      // resolve on *its* values no matter what the columns hold.
      await drainRealAsync(tester);
      final outcome = (await _outcomeOf(db, 'x'))!;
      expect(await _rawEffortColumns(db, outcome.id), (energy: 'high', time: 30));
      // … and the birth Action seeded from them, which only holds because
      // insertOutcome still runs before applyRouting.
      final action = await db.actionDao.getCurrentAction(outcome.id);
      expect(action?.actionText, 'Buy milk');
      expect(action?.energyLevel, 'high');
      expect(action?.timeEstimate, 30);
    });

    testWidgets('a failed write surfaces an error and does not pop',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(
        _buildApp(
          db,
          'x',
          clarificationService: _FailingClarificationService(db),
        ),
      );
      await tester.pumpAndSettle();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // The action bar owns the tap handler, so it must report the failure
      // itself — otherwise the write escapes as an unhandled async error and
      // the tap looks like it did nothing.
      expect(find.text('Operation failed. Please try again.'), findsOneWidget);
      // And the screen stays put, so the user's edits are not lost. The title
      // field is at the top of the card, which the routing bar is far below.
      await _scrollToTop(tester);
      expect(find.byKey(const Key('clarify_title')), findsOneWidget);
      await drainRealAsync(tester);
      expect(await _outcomeOf(db, 'x'), isNull);
    });
  });

  // The null = no-change contract: updateFields with no fields and no clear
  // flags must not stamp last_clarified_at. The widget "untouched" test can't
  // observe this because routing stamps the column afterwards, so assert it
  // directly against the service.
  group('DaoClarificationService.updateFields no-spurious-write contract', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() => db.close());

    test('a no-op updateFields does not stamp last_clarified_at', () async {
      await db.into(db.todos).insert(_companion(id: 'x', title: 'Buy milk'));
      final service = DaoClarificationService(db);

      await service.updateFields('x');

      final row =
          await (db.select(db.todos)..where((t) => t.id.equals('x')))
              .getSingle();
      expect(row.lastClarifiedAt, isNull);
    });

    test('clearNotes nulls the column and stamps', () async {
      await db.into(db.todos).insert(
        _companion(id: 'x', title: 'Buy milk', notes: 'Full fat'),
      );
      final service = DaoClarificationService(db);

      await service.updateFields('x', clearNotes: true);

      final row =
          await (db.select(db.todos)..where((t) => t.id.equals('x')))
              .getSingle();
      expect(row.notes, isNull);
      expect(row.lastClarifiedAt, isNotNull);
    });
  });

  // The screen used to read its Capture exactly once and hold the snapshot for
  // its whole lifetime, so a row that changed underneath it was invisible and
  // got overwritten on the way out. It now binds to the row live (#427).
  group('InboxClarifyScreen — live subject binding', () {
    late GtdDatabase db;
    late _CaptureFeed feed;

    setUp(() {
      db = _openInMemory();
      feed = _CaptureFeed();
    });
    tearDown(() async {
      await feed.close();
      await db.close();
    });

    testWidgets('an incoming edit is not overwritten by the routing save',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x', captureFeed: feed));
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();

      await db.captureDao.updateFields('x', title: 'Buy oat milk');
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // The save on the way out must carry the row's current title, not the
      // one this screen happened to load with.
      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('x'))!.title, 'Buy oat milk');
      expect((await _outcomeOf(db, 'x'))!.title, 'Buy oat milk');
    });

    testWidgets('notes cleared after an incoming edit reach the Outcome as null',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x', captureFeed: feed));
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();

      // Notes reach the row while the screen is open. Before #427 the screen
      // held a load-time snapshot that still said "no notes", so it never put
      // them in the field and the clear below would have been a no-op on an
      // already-empty box rather than a real clear.
      await db.captureDao.updateFields('x', notes: 'Full fat');
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('clarify_notes')))
            .controller
            ?.text,
        'Full fat',
        reason: 'the incoming notes must reach the clean field, or clearing '
            'it below is not a clear',
      );

      await tester.enterText(find.byKey(const Key('clarify_notes')), '');
      await tester.pumpAndSettle();

      await _scrollToButton(tester, 'Next Action');

      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      await _acceptNextActionDialog(tester);

      // The user's clear is an interpretation, so it lands on the Outcome…
      await drainRealAsync(tester);
      expect((await _outcomeOf(db, 'x'))!.notes, isNull);
      // …while the Capture keeps the fragment as it was (ADR-0023).
      expect((await db.captureDao.getCapture('x'))!.notes, 'Full fat');
    });

    testWidgets('a subject that disappears stops being editable',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x', captureFeed: feed));
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('clarify_title')), findsOneWidget);

      // The row is gone from local storage.
      await (db.delete(db.captures)..where((c) => c.id.equals('x'))).go();
      feed.emitMissing();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('clarify_title')), findsNothing);
      expect(find.text('Next Action'), findsNothing);
      expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
    });

    // The row goes while the card is still up (no emission has told it yet),
    // so the tap reaches the routing write. The Capture is refused at commit
    // time: no Outcome is minted and no link row is left behind (#447).
    testWidgets('a destination tapped after the Capture is deleted writes nothing',
        (tester) async {
      final capture = RecordingDomainOpCapture();
      final recordingDb =
          GtdDatabase(NativeDatabase.memory(), opCapture: capture);
      addTearDown(recordingDb.close);
      await tester.runAsync(() => recordingDb.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk')));

      await tester.pumpWidget(_buildApp(recordingDb, 'x', captureFeed: feed));
      await tester.runAsync(() => feed.emitFrom(recordingDb, 'x'));
      await tester.pumpAndSettle();

      await tester.runAsync(() => (recordingDb.delete(recordingDb.captures)
            ..where((c) => c.id.equals('x')))
          .go());
      capture.clear();
      await _scrollToButton(tester, 'Next Action');
      await tester.tap(find.text('Next Action'));
      await tester.pumpAndSettle();
      if (find.byType(NextActionDialog).evaluate().isNotEmpty) {
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() => pumpEventQueue());
      // The commit refuses a vanished Capture with a StateError; any other
      // exception is a real failure and must not be swallowed.
      final error = tester.takeException();
      expect(error == null || error is StateError, isTrue,
          reason: 'unexpected exception: $error');

      final todoRows =
          await tester.runAsync(() => recordingDb.select(recordingDb.todos).get());
      final linkRows = await tester
          .runAsync(() => recordingDb.select(recordingDb.captureOutcomes).get());
      expect(todoRows, isEmpty);
      expect(linkRows, isEmpty);
      expect(capture.recorded, isEmpty);
    });

    testWidgets('the missing state offers a way back to the Inbox',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x', captureFeed: feed));
      await feed.emitFrom(db, 'x');
      await tester.pumpAndSettle();

      await (db.delete(db.captures)..where((c) => c.id.equals('x'))).go();
      feed.emitMissing();
      await tester.pumpAndSettle();

      // Without a way out the user is stranded on a subject that no longer
      // exists — platform back is not an affordance the screen offers.
      await tester.tap(find.text('Back to Inbox'));
      await tester.pumpAndSettle();

      expect(find.text('Inbox'), findsOneWidget);
      expect(find.byKey(const Key('clarify_subject_missing')), findsNothing);
    });

    testWidgets('a failed subject query renders an error, not a spinner',
        (tester) async {
      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x', captureFeed: feed));
      feed.emitError();
      await tester.pumpAndSettle();

      expect(find.byKey(ErrorSurface.surfaceKey), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // An error is not an absence: the row may well still be there.
      expect(find.byKey(const Key('clarify_subject_missing')), findsNothing);
    });

    testWidgets(
        'the energy picker chips stay inside the screen at 320dp (#477 '
        'pre-existing overflow)', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await db.captureDao
          .insertCapture(_captureCompanion(id: 'x', title: 'Buy milk'));

      await tester.pumpWidget(_buildApp(db, 'x'));
      await tester.pumpAndSettle();

      final picker = tester.getRect(find.byType(ClarifyEnergyPicker));
      // Measured rather than inferred from `takeException()` — see
      // task_detail_screen_test.dart's note on why that is unreliable here.
      for (final label in ['Low', 'Medium', 'High']) {
        // The chip is scoped to the energy picker: the Priority picker above
        // it says the same three words.
        final chip = tester.getRect(find.ancestor(
          of: find.descendant(
            of: find.byType(ClarifyEnergyPicker),
            matching: find.text(label),
          ),
          matching: find.byType(AnimatedContainer),
        ));
        expect(chip.left, greaterThanOrEqualTo(picker.left),
            reason: '$label chip starts inside the picker');
        expect(chip.right, lessThanOrEqualTo(picker.right),
            reason:
                '$label chip must not overflow the picker at 320dp width');
        expect(chip.width, greaterThan(0.0),
            reason: '$label chip is not squeezed to nothing');
      }
    });
  });
}
