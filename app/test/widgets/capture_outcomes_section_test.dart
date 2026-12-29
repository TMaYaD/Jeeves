/// Widget tests for [CaptureOutcomesSection] — the n-m clarify surface (#434).
///
/// The surface's contract is entirely about *which* write a gesture performs,
/// so every test drives the real widget against a real Drift database and
/// asserts on the resulting rows. The only overrides are the provider streams
/// the surface binds to, fed from real DB reads through controllers the test
/// owns: awaiting a live drift `watch()` inside `testWidgets` never completes,
/// because the test binding owns the clock (docs/TESTING.md).
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_draft.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/capture_outcomes_section.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';
import 'package:jeeves/widgets/state_surfaces.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/meta_chip.dart' show formatDueDateLabel;
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:jeeves/models/sublist_choice.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../helpers/fake_on_device_model.dart';

const _userId = 'local';

/// What the phone's built-in model answers with in the tests below (#1433).
const _suggestion = 'Teeth cleaned and checked for the year';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<Capture> _insertCapture(
  GtdDatabase db,
  String id, {
  String title = 'Raw fragment',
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

/// One-shot read of the same rows [carvedOutcomesProvider] streams, so the
/// test can push a fresh snapshot down its own controller after each write.
Future<List<CarvedOutcome>> _readCarved(GtdDatabase db, String captureId) =>
    db.captureDao.watchCarvedOutcomes(captureId).first;

/// Pumps a bounded number of frames. The n-m surface writes through the real
/// database, and every `notifyCapturesViewWrite` keeps drift's query store
/// emitting, so `pumpAndSettle` never reaches a quiet frame.
///
/// It only pumps frames, so a row the widget writes is read after
/// `drainRealAsync`, not after this.
Future<void> _pumpFrames(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Whether a pointer at [location] would reach [target]: the hit test path has
/// to hold the target's render box or one of its descendants.
///
/// This is the question Flutter's own tap asks before it fires a gesture, asked
/// as a yes or no. A widget that is present but clipped away or covered by
/// something else answers no here.
bool _pointerReaches(WidgetTester tester, Finder target, Offset location) {
  final box = tester.renderObject(target);
  final hit = tester.hitTestOnBinding(location);
  return hit.path.any(
      (entry) => isRenderObjectAncestorOfTarget(box, entry.target));
}

/// Drains the real event loop, then draws frames: the picker and the draft
/// page read the store for real, which bounded fake-frame pumping alone never
/// sees.
Future<void> settle(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Pins [clarifyModeProvider] to a fixed mode, so the gating tests do not
/// depend on the synced-preferences store loading.
class _FixedClarifyMode extends ClarifyModeNotifier {
  _FixedClarifyMode(this.mode);
  final ClarifyMode mode;
  @override
  ClarifyMode build() => mode;
}

/// Pins [clarifyModeProvider] to a mode the test can change mid-session, the
/// way a synced preference arriving from another device does.
class _SwitchableClarifyMode extends ClarifyModeNotifier {
  _SwitchableClarifyMode(this.mode);

  ClarifyMode mode;

  @override
  ClarifyMode build() => mode;

  void switchTo(ClarifyMode next) => state = next;
}

/// The real service with each routing write parked on a gate of its own, in
/// call order, so a test can settle two overlapping saves in an order it
/// chooses.
class _SequencedClarificationService extends DaoClarificationService {
  _SequencedClarificationService(super.db);

  final gates = <Completer<void>>[];

  Future<void> _park() {
    final gate = Completer<void>();
    gates.add(gate);
    return gate.future;
  }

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
    await _park();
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
    await _park();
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

/// The real service with one write parked on a gate of its own, so a test can
/// hold a save open and watch what the surface does beside it.
///
/// A subclass rather than a fake: every other write on it is still the
/// production one. A gate completed with an error makes the write fail, which
/// is how the "it works again afterwards" half of the contract is observed.
class _HeldWritesService extends DaoClarificationService {
  _HeldWritesService(super.db);

  /// Held while a retraction is written.
  Completer<void>? retractGate;

  /// Held while the closing verdict is written.
  Completer<void>? verdictGate;

  @override
  Future<void> unlinkOutcome(
    String captureId,
    String outcomeId, {
    required bool deleteCarved,
  }) async {
    final gate = retractGate;
    if (gate != null) await gate.future;
    return super.unlinkOutcome(
      captureId,
      outcomeId,
      deleteCarved: deleteCarved,
    );
  }

  @override
  Future<void> completeCaptureClarification(
    String captureId, {
    DateTime? now,
  }) async {
    final gate = verdictGate;
    if (gate != null) await gate.future;
    return super.completeCaptureClarification(captureId, now: now);
  }
}

/// The real service with retraction made to fail, so the surface's own error
/// path is observable. A subclass rather than a fake: every other write on it
/// is still the production one.
class _FailingRetractService extends DaoClarificationService {
  _FailingRetractService(super.db);

  @override
  Future<void> unlinkOutcome(
    String captureId,
    String outcomeId, {
    required bool deleteCarved,
  }) async =>
      throw StateError('write failed');
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late StreamController<List<CarvedOutcome>> carved;

  setUp(() async {
    db = _openInMemory();
    carved = StreamController<List<CarvedOutcome>>.broadcast();
  });

  tearDown(() async {
    await carved.close();
    await db.close();
  });

  /// Mounts the surface for [capture] and seeds its link list from the DB.
  Future<void> pumpSection(
    WidgetTester tester,
    Capture capture, {
    VoidCallback? onCompleted,
    ValueChanged<bool>? onBusyChanged,
    Set<String> tagIds = const {},
    ClarificationService? service,
    // Leaves the link stream silent, so the surface stays on the loading
    // state and the test can drive it to error or to a first value itself.
    bool seedLinks = true,
    Size viewSize = const Size(1200, 4000),
    double textScale = 1,
    // The phone's built-in model, standing in for the one this host has not
    // got. Left null, the surface asks the real provider, which answers
    // "no model" on a test host.
    FakeOnDeviceModel? model,
    // A lock the host holds over the whole surface, read when an action runs.
    bool Function()? isHostLocked,
  }) async {
    tester.view.physicalSize = viewSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        carvedOutcomesProvider(capture.id).overrideWith((_) => carved.stream),
        if (service != null)
          clarificationServiceProvider.overrideWithValue(service),
        if (model != null) onDeviceModelProvider.overrideWithValue(model),
        personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: CaptureOutcomesSection(
              capture: capture,
              tagIds: tagIds,
              onCompleted: () async => onCompleted?.call(),
              onBusyChanged: onBusyChanged,
              isHostLocked: isHostLocked,
            ),
          ),
        ),
      ),
    ));
    if (seedLinks) carved.add(await _readCarved(db, capture.id));
    await _pumpFrames(tester);
  }

  /// Re-reads the links and pushes them down the controller, standing in for
  /// the live drift stream the production provider subscribes to.
  Future<void> refresh(WidgetTester tester, String captureId) async {
    carved.add(await _readCarved(db, captureId));
    await _pumpFrames(tester);
  }

  /// Names an Outcome in the form and routes it to Next Action — the gesture
  /// that commits a carve.
  ///
  /// Two taps since #689: Next opens [NextActionDialog] here exactly as it
  /// does on the 1-1 card, because whether the user may state their next
  /// action must not depend on a display preference (CONTEXT.md — the 1-1 /
  /// n-m split is a preference over the same model). Passing [actionText]
  /// types a distinct phrase; leaving it null accepts the seeded title mirror,
  /// which is what every test here that is about something else wants.
  Future<void> nameAndRoute(
    WidgetTester tester,
    String title, {
    String? actionText,
  }) async {
    await tester.enterText(find.byKey(const Key('outcome_title')), title);
    await _pumpFrames(tester);
    await tester.tap(find.text('Next Action'));
    await _pumpFrames(tester, frames: 10);
    if (actionText != null) {
      await tester.enterText(
        find.descendant(
          of: find.byType(NextActionDialog),
          matching: find.byType(TextField),
        ),
        actionText,
      );
    }
    await tester.tap(find.text('Save'));
    await _pumpFrames(tester);
  }

  group('the Capture is a record, not a field', () {
    testWidgets('renders the Capture text read-only with its metadata',
        (tester) async {
      final capture = await _insertCapture(db, 'c1',
          title: 'Sort out the trip', notes: 'before the deadline');
      await pumpSection(tester, capture);

      expect(find.byKey(const Key('capture_text')), findsOneWidget);
      expect(find.text('Sort out the trip'), findsOneWidget);
      expect(find.text('before the deadline'), findsOneWidget);
      expect(find.textContaining('Captured '), findsOneWidget);
      // The Capture's own text is provenance here — the record of what was
      // thought. Only the Outcome below it is editable.
      expect(find.widgetWithText(TextField, 'Sort out the trip'), findsNothing);
    });
  });

  group('the list, the call to add, and the form', () {
    testWidgets('an empty list renders nothing at all and opens the form',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      // No header and no empty state: there is nothing to say about an empty
      // list that the open form does not already say by being open. This is
      // also what makes 1-1 mode look unchanged.
      expect(find.text('OUTCOMES'), findsNothing);
      expect(find.text('No Outcomes yet'), findsNothing);
      expect(find.byKey(const Key('add_outcome_call')), findsNothing);
      // The first Outcome must not cost an extra tap.
      expect(find.byKey(const Key('outcome_title')), findsOneWidget);
    });

    testWidgets('routing the form collapses it into a row and offers the next',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await nameAndRoute(tester, 'Book the flights');
      await refresh(tester, 'c1');

      // The carve landed as a row…
      expect(find.text('OUTCOMES'), findsOneWidget);
      expect(find.text('Book the flights'), findsWidgets);
      // …the form collapsed…
      expect(find.byKey(const Key('outcome_title')), findsNothing);
      // …and the call to add another took its place.
      expect(find.byKey(const Key('add_outcome_call')), findsOneWidget);
    });

    testWidgets('the call to add swaps itself for the form in place',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);
      await nameAndRoute(tester, 'Book the flights');
      await refresh(tester, 'c1');

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('outcome_title')), findsOneWidget);
      expect(find.byKey(const Key('add_outcome_call')), findsNothing);
    });

    testWidgets('several carves accumulate — one Capture, several Outcomes',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await nameAndRoute(tester, 'First step');
      await refresh(tester, 'c1');
      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await nameAndRoute(tester, 'Second step');
      await refresh(tester, 'c1');

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(2));
      expect(find.text('First step'), findsWidgets);
      expect(find.text('Second step'), findsWidgets);
      // The Capture is still in the Inbox: only the verdict ends the act.
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    });

    testWidgets('a row shows the Outcome, its next action and its Context',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('t1'),
        name: const Value('@home'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Tidy the shed',
        userId: _userId,
        priority: OutcomePriority.high,
      );
      await db.todoDao.applyRouting(
        'o1',
        to: RoutingKind.nextAction,
        actionText: 'Clear the bench',
      );
      await db.tagDao.assignTag('o1', 't1', _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      await pumpSection(tester, capture);

      expect(find.text('Tidy the shed'), findsOneWidget);
      expect(find.text('Clear the bench'), findsOneWidget);
      expect(find.text('@home'), findsOneWidget);
      expect(find.byType(PriorityLabel), findsOneWidget);
    });

  });

  group('one field, two verbs', () {
    testWidgets('the typed title carves a new Outcome when routed',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await nameAndRoute(tester, 'Book the flights');

      final linked = await db.captureDao.outcomeIdsForCapture('c1');
      expect(linked, hasLength(1));
      expect(
        (await db.todoDao.getTodo(linked.single))!.title,
        'Book the flights',
      );
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    });

    testWidgets('picking a match and Link only merges into the existing Outcome',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await pumpSection(tester, capture);

      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);
      expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);
      await tester.tap(find.text('Link only'));
      await settle(tester);
      await refresh(tester, 'c1');

      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      // Merge links, never consumes: the Outcome is untouched and the Capture
      // survives.
      expect((await db.todoDao.getTodo('o1'))!.title, 'Plan the trip');
      expect(await db.captureDao.getCapture('c1'), isNotNull);
    });

    testWidgets('the create row is offered alongside a match', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await pumpSection(tester, capture);

      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);

      // One field, never a dead end: the user can always split instead of
      // merging into whatever happened to match.
      expect(find.byKey(const Key('outcome_create')), findsOneWidget);
      expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
    });

    testWidgets('an already-linked Outcome is not offered as a match',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);

      expect(find.byKey(const Key('outcome_match_o1')), findsNothing);
    });

    testWidgets("the Capture's own Outcomes do not use up the result page",
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      for (var i = 1; i <= 8; i++) {
        await db.todoDao.insertOutcome(
          id: 'x$i',
          title: 'Ship $i',
          userId: _userId,
        );
        await db.captureDao.linkOutcome('c1', 'x$i', _userId);
      }
      await db.todoDao.insertOutcome(
        id: 'x9',
        title: 'Ship 9',
        userId: _userId,
      );
      await pumpSection(tester, capture);

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.enterText(find.byKey(const Key('outcome_title')), 'Ship');
      await settle(tester);

      // The Capture's own Outcomes are excluded in the query, so they cannot
      // fill the eight-row page and hide an eligible Outcome.
      expect(find.byKey(const Key('outcome_match_x9')), findsOneWidget);
    });
  });

  group('adding a Capture to an existing Outcome (#1191)', () {
    testWidgets('a reworded draft is saved, linked, and does not end the '
        'clarify act', (tester) async {
      final capture =
          await _insertCapture(db, 'c1', title: 'Cork underlay', notes: '6 mm');
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Plan the trip',
        userId: _userId,
        notes: 'Measured: 12 m2',
      );
      await pumpSection(tester, capture);

      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);

      expect(
        tester
            .widget<TextField>(find.byKey(const Key('capture_note_draft')))
            .controller!
            .text,
        'Measured: 12 m2\n\nCork underlay\n6 mm',
      );
      await tester.enterText(
        find.byKey(const Key('capture_note_draft')),
        'Measured: 12 m2\n\nCork underlay, 6 mm',
      );
      await tester.tap(find.text('Save'));
      await settle(tester);
      await refresh(tester, 'c1');

      expect((await db.todoDao.getTodo('o1'))!.notes,
          'Measured: 12 m2\n\nCork underlay, 6 mm');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      // In n-m only the user's own verdict ends the clarify act.
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect(find.byKey(const Key('linked_outcome_o1')), findsOneWidget);
      expect(find.text('Done with this Capture'), findsOneWidget);
    });

    testWidgets('the destination works with an empty Outcome field',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'Cork underlay');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await pumpSection(tester, capture);

      await tester.tap(find.text('Add to an existing Outcome'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'Plan',
      );
      await settle(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);
      await tester.tap(find.text('Save'));
      await settle(tester);
      await refresh(tester, 'c1');

      expect((await db.todoDao.getTodo('o1'))!.notes, 'Cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    });

    testWidgets('an Outcome this Capture already claims is not offered',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'Cork underlay');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.tap(find.text('Add to an existing Outcome'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('outcome_picker_search')),
        'Plan',
      );
      await settle(tester);

      expect(find.byKey(const Key('outcome_match_o1')), findsNothing);
      expect(find.text('No matching Outcomes'), findsOneWidget);
    });

    testWidgets('the destination hides while the form is collapsed',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'Cork underlay');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      expect(find.text('Add to an existing Outcome'), findsNothing);
    });

    testWidgets('backing out of the draft links nothing and keeps the form',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'Cork underlay');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await pumpSection(tester, capture);

      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('capture_note_draft')),
        'Never saved',
      );
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await settle(tester);

      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      expect((await db.todoDao.getTodo('o1'))!.notes, isNull);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('outcome_title')))
            .controller!
            .text,
        'Plan',
        reason: 'the half-written form is still there',
      );
    });
  });

  group('the form carries the whole clarify draft', () {
    testWidgets('a due date picked on the form reads in the shared format',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.tap(find.text('Set date'));
      await _pumpFrames(tester, frames: 10);
      expect(find.byType(DatePickerDialog), findsOneWidget);
      // The date the picker itself opens on, read from the open dialog: the
      // picker starts at now + 24 hours and keeps only the calendar day, so
      // that day is not always tomorrow — on the day a daylight-saving hour
      // is repeated, 24 hours later is still today. Reading the dialog's own
      // date keeps the expectation equal to what the picker selects, in
      // every timezone.
      final picked = tester
          .widget<DatePickerDialog>(find.byType(DatePickerDialog))
          .initialDate!;
      await tester.tap(find.text('OK'));
      await _pumpFrames(tester, frames: 10);

      // The same words the clarify card's DUE DATE row shows.
      expect(find.text(formatDueDateLabel(picked)), findsOneWidget);
      // The hand-made ISO date is gone: it read as 2026-11-09, not as a date
      // a person would say.
      expect(
        find.text('${picked.year}-'
            '${picked.month.toString().padLeft(2, '0')}-'
            '${picked.day.toString().padLeft(2, '0')}'),
        findsNothing,
      );
      expect(find.byType(ClarifyDueDateField), findsOneWidget,
          reason: 'the form renders the shared due-date field');
    });

    testWidgets('a Priority picked on the form lands on the carve, and the '
        'next form starts empty', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Book the flights');
      await _pumpFrames(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyPriorityPicker),
          matching: find.text('Low'),
        ),
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('Next Action'));
      await _pumpFrames(tester, frames: 10);
      await tester.tap(find.text('Save'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      final id = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      expect((await db.todoDao.getTodo(id))!.priority, 3);
      await refresh(tester, 'c1');

      // The linked row shows the label the carve produced.
      expect(find.byType(PriorityLabel), findsOneWidget);
      expect(find.text('Low'), findsOneWidget);

      // The form for the next Outcome starts with nothing selected: the
      // Priority belonged to the Outcome just carved.
      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        isNull,
      );
    });

    testWidgets('a Priority picked on the form leaves an Outcome the user '
        'links to alone', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await pumpSection(tester, capture);

      await tester.enterText(find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyPriorityPicker),
          matching: find.text('Low'),
        ),
      );
      await _pumpFrames(tester);

      // Link the Capture to an Outcome that already exists. The Priority the
      // user picked belongs to the Outcome this form would have created, and
      // the Outcome they linked to is the user's own work.
      await tester.tap(find.byKey(const Key('outcome_match_o1')));
      await settle(tester);
      await tester.tap(find.text('Link only'));
      await settle(tester);
      await refresh(tester, 'c1');

      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect((await db.todoDao.getTodo('o1'))!.priority, isNull);
    });

    testWidgets('notes, energy and time estimate land on the carve',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Book the flights');
      await _pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_notes')), 'Morning departure');
      await _pumpFrames(tester);
      // Scoped to the energy picker: the Priority picker says the same three
      // words, so a bare `find.text` would find two.
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyEnergyPicker),
          matching: find.text('High'),
        ),
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('1h'));
      await _pumpFrames(tester);
      await tester.tap(find.text('Next Action'));
      await _pumpFrames(tester, frames: 10);
      await tester.tap(find.text('Save'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      // The pickers are on screen in this mode, so what they collect must
      // reach the Outcome — rendering a field whose value is silently dropped
      // is the bug this pins.
      final id = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      final outcome = (await db.todoDao.getTodo(id))!;
      expect(outcome.notes, 'Morning departure');
      expect(outcome.energyLevel, 'high');
      expect(outcome.timeEstimate, 60);
      expect(outcome.intent, 'next');
    });

    testWidgets('the estimate options share one row at 320dp', (tester) async {
      final capture = await _insertCapture(db, 'c1');

      for (final scale in [1.0, 2.0]) {
        await pumpSection(tester, capture,
            viewSize: const Size(320, 4000), textScale: scale);

        const labels = ['2m', '10m', '30m', '1h', '2h', '4h', '8h'];
        final picker = find.byType(ClarifyEstimatePicker);
        expect(picker, findsOneWidget);

        final pickerRect = tester.getRect(picker);
        double? top;
        var left = -1.0;
        double? height;
        for (final label in labels) {
          final rect = tester.getRect(find.descendant(
            of: picker,
            matching: find.widgetWithText(ClarifyEstimateChip, label),
          ));
          if (top != null) {
            expect(rect.top, top, reason: '$label shares the row');
          }
          expect(rect.left, greaterThan(left), reason: '$label comes after');
          if (height != null) {
            expect(rect.height, height,
                reason: '$label is as tall as the option before it '
                    'at ${scale}x text');
          }
          expect(rect.left, greaterThanOrEqualTo(pickerRect.left),
              reason: '$label stays inside the picker');
          expect(rect.right, lessThanOrEqualTo(pickerRect.right),
              reason: '$label stays inside the picker');
          top = rect.top;
          left = rect.left;
          height = rect.height;
        }
        expect(height, isNotNull, reason: 'the chips were measured');
        expect(
          pickerRect.right,
          lessThanOrEqualTo(320),
          reason: 'the estimate row stays inside the 320dp screen',
        );
        // The Capture form lays out clean at 320dp, its PROCESS TO bar
        // included (GitHub issue #1292).
        expect(tester.takeException(), isNull,
            reason: 'the form lays out clean at 320dp and ${scale}x text');
      }
    });

    testWidgets('the routing destination lands on the carve', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Learn guitar');
      await _pumpFrames(tester);
      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      final id = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      expect((await db.todoDao.getTodo(id))!.intent, 'maybe');
    });

    testWidgets('an unnamed Outcome cannot be routed', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.tap(find.text('Next Action'));
      await _pumpFrames(tester, frames: 10);

      // An Outcome must be nameable; a blank form creates nothing, and the
      // dialog never opens. This is what makes #691's blank-title stall
      // unreachable from here, so #689 duplicates no guard against it.
      expect(find.byType(NextActionDialog), findsNothing);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    });

    testWidgets('the carve carries the phrase typed into the dialog (#689)',
        (tester) async {
      // Whether the user may state their next action is not a display
      // preference: the n-m carve asks exactly as the 1-1 card does.
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await nameAndRoute(tester, 'Car insurance renewal',
          actionText: 'Call the broker for a quote');

      final id = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      expect((await db.todoDao.getTodo(id))!.title, 'Car insurance renewal');
      expect((await db.actionDao.getCurrentAction(id))?.actionText,
          'Call the broker for a quote');
    });

    testWidgets('the dialog opens seeded with the Outcome title', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Book the flights');
      await _pumpFrames(tester);
      await tester.tap(find.text('Next Action'));
      await _pumpFrames(tester, frames: 10);

      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byType(NextActionDialog),
          matching: find.byType(TextField),
        ),
      );
      expect(field.controller?.text, 'Book the flights',
          reason: 'accepting it unchanged keeps the pre-#689 carve');
      // Nothing exists yet to update.
      expect(find.text('Set next action'), findsOneWidget);
    });

    testWidgets('cancelling the dialog carves nothing', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Book the flights');
      await _pumpFrames(tester);
      await tester.tap(find.text('Next Action'));
      await _pumpFrames(tester, frames: 10);
      await tester.tap(find.text('Cancel'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      // The form is still open with the typing intact, so Cancel is a way
      // back rather than a way to lose work.
      expect(find.byKey(const Key('outcome_title')), findsOneWidget);
    });
  });

  group('the form fits a 320dp screen (#1292)', () {
    // A destination's label is a button's label, and the bar's buttons sit
    // in the width the phone has. A label that does not fit wraps onto a
    // second line; it never runs past the button.
    testWidgets('the open form lays out without an exception at 320dp',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');

      for (final scale in [1.0, 2.0]) {
        await pumpSection(tester, capture,
            viewSize: const Size(320, 800), textScale: scale);

        expect(tester.takeException(), isNull,
            reason: 'the open form lays out at 320dp and ${scale}x text');
      }
    });

    testWidgets('the bar lays out without an exception at 320dp',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      // One Outcome linked, so the bar carries its closing verdict — the
      // longest of its labels — instead of the empty-list one.
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Existing', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      for (final scale in [1.0, 2.0]) {
        await pumpSection(tester, capture,
            viewSize: const Size(320, 800), textScale: scale);

        expect(tester.takeException(), isNull,
            reason: 'the bar lays out at 320dp and ${scale}x text');

        // The verdict is a button on the bar like any other: it is there,
        // and it is live.
        final verdict = find.ancestor(
          of: find.text('Done with this Capture'),
          matching: find.byType(OutlinedButton),
        );
        expect(verdict, findsOneWidget,
            reason: 'the verdict is on the bar at 320dp');
        expect(tester.widget<OutlinedButton>(verdict).onPressed, isNotNull,
            reason: 'the verdict can be tapped');

        // A pointer has to reach it too: the bar scrolls, so the verdict is
        // brought into the viewport, and a pointer at its centre has to land
        // on the button itself.
        await tester.ensureVisible(verdict);
        await _pumpFrames(tester);
        expect(
          _pointerReaches(tester, verdict, tester.getCenter(verdict)),
          isTrue,
          reason: 'a pointer at the centre of the verdict reaches the button '
              'at 320dp and ${scale}x text',
        );
      }
    });

    testWidgets('every PROCESS TO option stays visible and tappable at 320dp',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');

      for (final scale in [1.0, 2.0]) {
        await pumpSection(tester, capture,
            viewSize: const Size(320, 800), textScale: scale);

        // A named Outcome, so every destination on the bar is live.
        await tester.enterText(
            find.byKey(const Key('outcome_title')), 'Book the flights');
        await _pumpFrames(tester);

        for (final option in const [
          'Next Action',
          'Waiting For',
          'Someday',
          'Add to an existing Outcome',
          'Already done',
          'Discard Capture',
        ]) {
          final button = find.ancestor(
            of: find.text(option),
            matching: find.byType(OutlinedButton),
          );
          expect(button, findsOneWidget, reason: '$option is on the bar');
          expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull,
              reason: '$option can be tapped');

          // On screen: the bar lives in a scrolling form, so the button is
          // brought into the viewport, and then it has to sit inside it —
          // a button that runs past the edge of a 320dp phone is clipped,
          // however enabled it is.
          await tester.ensureVisible(button);
          await _pumpFrames(tester);

          final rect = tester.getRect(button);
          expect(rect.left, greaterThanOrEqualTo(0),
              reason: '$option is not clipped on the left');
          expect(rect.right, lessThanOrEqualTo(320),
              reason: '$option is not clipped on the right');
          expect(rect.top, greaterThanOrEqualTo(0),
              reason: '$option is not clipped at the top');
          expect(rect.bottom, lessThanOrEqualTo(800),
              reason: '$option is not clipped at the bottom');

          // And reachable: a pointer at the centre of the button has to land
          // on the button. A button that is enabled but covered, or that the
          // label has pushed out of reach, fails here.
          expect(_pointerReaches(tester, button, rect.center), isTrue,
              reason: 'a pointer at the centre of $option reaches the button '
                  'at 320dp and ${scale}x text');
        }
      }
    });
  });

  group('routing narrows to four destinations', () {
    testWidgets('Trash is withheld while the form is open', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Existing', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);
      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);

      expect(find.text('Next Action'), findsOneWidget);
      expect(find.text('Waiting For'), findsOneWidget);
      expect(find.text('Someday'), findsOneWidget);
      // A Capture that is already finished is a destination like any other:
      // it carves an Outcome that is already complete.
      expect(find.text('Already done'), findsOneWidget);
      // Trashing an Outcome belongs on the Outcome's own surface, and the
      // Capture-level verdict is showing instead.
      expect(find.text('Trash'), findsNothing);
      expect(find.text('Done with this Capture'), findsOneWidget);
      // The verdict sits below the destination that precedes it.
      expect(
        tester.getTopLeft(find.text('Already done')).dy,
        lessThan(
          tester.getTopLeft(find.text('Done with this Capture')).dy,
        ),
      );
    });

    testWidgets('a blank Outcome name leaves Already done disabled',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      // The form is open from the start while the list is empty, and it is
      // unnamed: there is nothing to carve yet.
      final alreadyDone = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text('Already done'),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(alreadyDone.onPressed, isNull);
    });

    testWidgets('with the form collapsed only the verdict remains',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Existing', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      expect(find.text('Next Action'), findsNothing);
      expect(find.text('Waiting For'), findsNothing);
      expect(find.text('Someday'), findsNothing);
      expect(find.text('Already done'), findsNothing);
      expect(find.text('Done with this Capture'), findsOneWidget);
    });
  });

  group('Someday and the Sublist', () {
    testWidgets('Someday opens the Sublist chooser when there is a Sublist',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('books'),
        name: const Value('Books'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await pumpSection(tester, capture);
      // The form is open while the list is empty, so there is nothing to
      // open first.
      await tester.enterText(
        find.byKey(const Key('outcome_title')),
        'Read a book',
      );
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'));
      // The chooser reads the Sublists from the database for real, so the
      // real event queue has to turn before the sheet is up.
      await settle(tester);

      // The chooser opens over the form.
      expect(find.text('Move to Sublist'), findsOneWidget);

      await tester.tap(find.byKey(const Key('sublist_chooser_books')));
      await settle(tester);

      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.intent, 'maybe');
      final links = await db.tagDao.sublistOfOutcomes({todos.single.id});
      expect(links[todos.single.id], 'books',
          reason: 'the Outcome carved out of the Capture is filed under the '
              'Sublist the user chose');
    });

    testWidgets('Someday routes straight when there is no Sublist',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);
      await tester.enterText(
        find.byKey(const Key('outcome_title')),
        'Read a book',
      );
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'));
      await settle(tester);

      expect(find.text('Move to Sublist'), findsNothing,
          reason: 'there is no Sublist to choose from');
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(1));
      expect(todos.single.intent, 'maybe');
    });
  });

  group('the verdict', () {
    testWidgets('reads Discard Capture at zero Outcomes and stamps',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      var completed = false;
      await pumpSection(tester, capture, onCompleted: () => completed = true);

      expect(find.text('Discard Capture'), findsOneWidget);
      expect(find.text('Done with this Capture'), findsNothing);

      await tester.tap(find.text('Discard Capture'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      expect(await db.select(db.todos).get(), isEmpty);
      expect(completed, isTrue);
    });

    testWidgets('stays Discard Capture while the form is merely filled in',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Half a thought');
      await _pumpFrames(tester);

      // A half-written Outcome is not a linked one. The verdict tracks the
      // list, not the form.
      expect(find.text('Discard Capture'), findsOneWidget);
      expect(find.text('Done with this Capture'), findsNothing);
    });

    testWidgets('swaps to Done with this Capture once an Outcome is linked',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      expect(find.text('Done with this Capture'), findsOneWidget);
      expect(find.text('Discard Capture'), findsNothing);
    });

    testWidgets('Done stamps clarified_at and keeps every linked Outcome',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      var completed = false;
      await pumpSection(tester, capture, onCompleted: () => completed = true);

      await tester.tap(find.text('Done with this Capture'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(await db.todoDao.getTodo('o1'), isNotNull);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(completed, isTrue);
    });
  });

  // Discard drops this session's carves. Offering it against a list nobody
  // has successfully read would destroy Outcomes on the strength of a failed
  // query, so the destructive verdict is gated on the list being *known* —
  // loading and error are not "no Outcomes" (widgets/state_surfaces.dart).
  group('the verdict never rests on an unknown list', () {
    testWidgets('withholds Discard while the links are still loading',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture, seedLinks: false);

      expect(find.text('Discard Capture'), findsNothing);

      // The slot still holds the non-destructive verdict so the bar does not
      // jump when the answer lands, but it is not tappable while in flight.
      final btn = tester.widget<OutlinedButton>(find.ancestor(
        of: find.text('Done with this Capture'),
        matching: find.byType(OutlinedButton),
      ));
      expect(btn.onPressed, isNull);
    });

    testWidgets('withholds Discard when the links fail, and Done still works',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      var completed = false;
      await pumpSection(tester, capture,
          seedLinks: false, onCompleted: () => completed = true);
      carved.addError(StateError('links unavailable'));
      await _pumpFrames(tester);

      expect(find.byKey(ErrorSurface.surfaceKey), findsOneWidget);
      expect(find.text('Discard Capture'), findsNothing);

      // Done is the way out of the dead end, and it destroys nothing: the
      // Outcome the failed read never showed is still linked afterwards.
      await tester.tap(find.text('Done with this Capture'));
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(await db.todoDao.getTodo('o1'), isNotNull);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(completed, isTrue);
    });

    testWidgets('an error after a loaded-empty list still withholds Discard',
        (tester) async {
      // Error before absence: Riverpod retains the previous value alongside
      // the error, so an absence-first check would read this as a confirmed
      // "no Outcomes" and offer to discard on the strength of a stale answer.
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);
      expect(find.text('Discard Capture'), findsOneWidget);

      carved.addError(StateError('links went away'));
      await _pumpFrames(tester);

      expect(find.text('Discard Capture'), findsNothing);
      expect(find.text('Done with this Capture'), findsOneWidget);
    });
  });

  group('retraction cuts by provenance', () {
    testWidgets('retracting a session-carved Outcome deletes it',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpSection(tester, capture);

      await nameAndRoute(tester, 'Carved here');
      await refresh(tester, 'c1');

      final outcomeId = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      expect(find.byType(OutcomeRow), findsOneWidget);
      await tester.tap(find.descendant(
        of: find.byKey(Key('linked_outcome_$outcomeId')),
        matching: find.byIcon(Icons.close),
      ));
      await refresh(tester, 'c1');

      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      // Undoing the carve leaves nothing behind.
      expect(await db.todoDao.getTodo(outcomeId), isNull);
    });

    testWidgets('retracting a pre-existing Outcome only detaches it',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Existing work', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture);

      await tester.tap(find.descendant(
        of: find.byKey(const Key('linked_outcome_o1')),
        matching: find.byIcon(Icons.close),
      ));
      await refresh(tester, 'c1');

      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      // The user's existing work survives the unmerge.
      expect(await db.todoDao.getTodo('o1'), isNotNull);
    });

    // The Sublist chooser holds the carve open, and a sync can link another
    // Outcome to the Capture meanwhile. That one is not this session's to
    // delete.
    testWidgets(
        'an Outcome linked while the Sublist chooser is open only detaches',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('books'),
        name: const Value('Books'),
        type: const Value('sublist'),
        userId: const Value(_userId),
      ));
      await pumpSection(tester, capture);
      await tester.enterText(
        find.byKey(const Key('outcome_title')),
        'Carved here',
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('Someday'));
      await settle(tester);

      await tester.runAsync(() async {
        await db.todoDao
            .insertOutcome(id: 'o1', title: 'Synced in', userId: _userId);
        await db.captureDao.linkOutcome('c1', 'o1', _userId);
      });
      await tester.tap(find.byKey(const Key('sublist_chooser_books')));
      await settle(tester);
      await refresh(tester, 'c1');

      await tester.tap(find.descendant(
        of: find.byKey(const Key('linked_outcome_o1')),
        matching: find.byIcon(Icons.close),
      ));
      await settle(tester);

      expect(await db.captureDao.outcomeIdsForCapture('c1'), isNot(contains('o1')));
      expect(await db.todoDao.getTodo('o1'), isNotNull);
    });

    testWidgets('a failed retraction is reported and the surface stays usable',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Existing work', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await pumpSection(tester, capture,
          service: _FailingRetractService(db));

      await tester.tap(find.descendant(
        of: find.byKey(const Key('linked_outcome_o1')),
        matching: find.byIcon(Icons.close),
      ));
      await _pumpFrames(tester);

      // This surface owns the tap, so nothing above it can report the failure.
      // Swallowing it would leave the ✕ looking like it simply did nothing.
      expect(find.byKey(const Key('capture_outcomes_error')), findsOneWidget);
      // And the surface must not latch shut behind the throw.
      expect(find.text('Done with this Capture'), findsOneWidget);
    });
  });

  // One tap does one thing (#1262). A link to an Outcome and a destination are
  // two different gestures, and while one is being written the other must not
  // start — neither the tap that arrives during the write nor the finger that
  // was already down when it began.
  group('one tap does one thing while a link is saved (#1262)', () {
    /// The bar's Someday button, so a test can read whether it is shut.
    OutlinedButton somedayButton(WidgetTester tester) =>
        tester.widget<OutlinedButton>(find.ancestor(
          of: find.text('Someday'),
          matching: find.byType(OutlinedButton),
        ));

    testWidgets(
        'no destination or verdict starts while a link is being removed',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      final service = _HeldWritesService(db);
      final gate = Completer<void>();
      service.retractGate = gate;
      await pumpSection(tester, capture, service: service);

      // Name a second Outcome, so a destination would have something to
      // carve and the Capture would gain two Outcomes from one gesture.
      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Second');
      await _pumpFrames(tester);

      // The retraction is held open.
      await tester.tap(find.byTooltip('Remove from this Capture'));
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'), warnIfMissed: false);
      await tester.tap(
          find.text('Done with this Capture'), warnIfMissed: false);
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      // Nothing started: no Outcome was carved, the Capture is not finished,
      // and the bar is shut.
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(
        await db.select(db.todos).get(),
        hasLength(1),
        reason: 'no Outcome was carved beside the link write',
      );
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect(somedayButton(tester).onPressed, isNull);

      // The link write lands, and the bar works again.
      gate.complete();
      await _pumpFrames(tester);
      await refresh(tester, 'c1');
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      final ids = await db.captureDao.outcomeIdsForCapture('c1');
      expect(ids, hasLength(1));
      expect((await db.todoDao.getTodo(ids.single))!.title, 'Second');
    });

    testWidgets(
        'a finger already on a destination does not start while a link is '
        'being removed', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      final service = _HeldWritesService(db);
      final gate = Completer<void>();
      service.retractGate = gate;
      await pumpSection(tester, capture, service: service);

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Second');
      await _pumpFrames(tester);

      // Two fingers: one rests on Someday, the other removes the link.
      final someday = await tester.startGesture(
        tester.getCenter(find.text('Someday')),
      );
      await _pumpFrames(tester);
      await tester.tap(find.byTooltip('Remove from this Capture'));
      await _pumpFrames(tester);

      // The first finger lifts inside the link write. Its release still
      // reaches the Someday button.
      await someday.up();
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(
        await db.select(db.todos).get(),
        hasLength(1),
        reason: 'no destination may start beside the link write',
      );
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);

      // Held, not disabled: once the link write fails, the same tap works.
      gate.completeError(StateError('write failed'));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('capture_outcomes_error')), findsOneWidget);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(2));
    });

    testWidgets('no destination starts while the existing-Outcome picker is '
        'open', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      final busy = <bool>[];
      await pumpSection(tester, capture, onBusyChanged: busy.add);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Plan');
      await _pumpFrames(tester);

      // One finger rests on Someday, the other opens the picker.
      final someday = await tester.startGesture(
        tester.getCenter(find.text('Someday')),
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('Add to an existing Outcome'));
      await settle(tester);

      await someday.up();
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty,
          reason: 'no destination may start beside the picker');
      expect(busy.last, isTrue,
          reason: 'the host learns that a link is being written');

      // Backing out of the picker ends the window, and the bar works again.
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(busy.last, isFalse);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(1));
    });

    testWidgets('the form holds while a destination is being saved',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      final service = _SequencedClarificationService(db);
      await pumpSection(tester, capture, service: service);

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'First');
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      expect(service.gates, hasLength(1));

      // The form is shut while the destination saves.
      expect(
        tester.widget<TextField>(find.byKey(const Key('outcome_title'))).enabled,
        isFalse,
      );
      expect(
        tester.widget<TextField>(find.byKey(const Key('outcome_notes'))).enabled,
        isFalse,
      );

      // Nothing on the form may be changed either.
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyPriorityPicker),
          matching: find.text('Low'),
        ),
        warnIfMissed: false,
      );
      await tester.tap(find.text('Add to an existing Outcome'),
          warnIfMissed: false);
      await _pumpFrames(tester);
      expect(find.byKey(const Key('outcome_picker_search')), findsNothing);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        isNull,
      );

      // The save fails: the form comes back with what was typed.
      service.gates[0].completeError(StateError('write failed'));
      await _pumpFrames(tester);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('outcome_title')))
            .controller!
            .text,
        'First',
      );
      expect(
        tester.widget<TextField>(find.byKey(const Key('outcome_title'))).enabled,
        isTrue,
      );

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      expect(service.gates, hasLength(2));
      service.gates[1].complete();
      await _pumpFrames(tester);
      await refresh(tester, 'c1');

      await drainRealAsync(tester);
      final id = (await db.captureDao.outcomeIdsForCapture('c1')).single;
      expect((await db.todoDao.getTodo(id))!.priority, isNull,
          reason: 'the Priority picked during the save did nothing');
    });

    testWidgets('the list holds while a destination is being saved',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      final service = _SequencedClarificationService(db);
      await pumpSection(tester, capture, service: service);

      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Second');
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      expect(service.gates, hasLength(1));

      // The row's ✕ is shut while the destination saves.
      await tester.tap(find.byTooltip('Remove from this Capture'),
          warnIfMissed: false);
      await _pumpFrames(tester);

      service.gates[0].complete();
      await _pumpFrames(tester);
      await refresh(tester, 'c1');

      await drainRealAsync(tester);
      final ids = await db.captureDao.outcomeIdsForCapture('c1');
      expect(ids, hasLength(2));
      expect(ids, contains('o1'),
          reason: 'the link must survive the destination save');
    });

    testWidgets('the list holds while the closing verdict is being saved',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      final service = _HeldWritesService(db);
      final gate = Completer<void>();
      service.verdictGate = gate;
      await pumpSection(tester, capture, service: service);

      // The list holds an Outcome, so the form is collapsed and the verdict
      // is the completing one.
      expect(find.byKey(const Key('add_outcome_call')), findsOneWidget);

      await tester.tap(find.text('Done with this Capture'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('Remove from this Capture'),
          warnIfMissed: false);
      await tester.tap(find.byKey(const Key('add_outcome_call')),
          warnIfMissed: false);
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(find.byKey(const Key('outcome_title')), findsNothing,
          reason: 'the call to add must not have opened the form');
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);

      // The verdict fails: the list works again.
      gate.completeError(StateError('write failed'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('Remove from this Capture'));
      await _pumpFrames(tester);
      await refresh(tester, 'c1');
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    });
  });

  group('provenance', () {
    testWidgets('a merged Outcome carries a from-N-Captures chip',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await _insertCapture(db, 'c2');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Shared outcome', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await db.captureDao.linkOutcome('c2', 'o1', _userId);

      await pumpSection(tester, capture);

      expect(find.text('from 2 Captures'), findsOneWidget);
    });

    testWidgets('a solo Outcome carries no provenance chip', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Solo outcome', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);

      await pumpSection(tester, capture);

      expect(find.textContaining('from '), findsNothing);
    });
  });

  group('mode gating on ClarifyCard', () {
    /// Pins the 1-1 contract: the shipped clarify surface must not grow the
    /// n-m section, and the n-m surface must not keep PROCESS TO or the
    /// Capture's own editable fields.
    Widget cardHarness(
      ClarifyMode mode,
      Capture capture, {
      Future<String?> Function({required String title, String? notes})?
          onMakeHabit,
      ValueChanged<bool>? onProcessingChanged,
      ClarifyModeNotifier? modeNotifier,
      ClarificationService? service,
    }) =>
        ProviderScope(
          overrides: [
            ...pinAllOnOneScreen,
            databaseProvider.overrideWithValue(db),
            clarifyModeProvider.overrideWith(
                () => modeNotifier ?? _FixedClarifyMode(mode)),
            if (service != null)
              clarificationServiceProvider.overrideWithValue(service),
            captureProvider(capture.id)
                .overrideWith((_) => Stream.value(capture)),
            captureTagHintsProvider(capture.id)
                .overrideWith((_) => Stream.value(const <Tag>[])),
            carvedOutcomesProvider(capture.id)
                .overrideWith((_) => carved.stream),
            personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
            contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
            projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ClarifyCard.forCapture(
                captureId: capture.id,
                tagSection: ClarifyTagSection.editablePickers,
                onMakeHabit: onMakeHabit,
                onProcessingChanged: onProcessingChanged,
              ),
            ),
          ),
        );

    // The card is a tall ListView, which does not build children far below
    // the viewport — each test below gives the window enough height that the
    // whole card is laid out and the assertions can see the bottom section.
    Future<void> pumpCard(
      WidgetTester tester,
      ClarifyMode mode,
      Capture capture, {
      Future<String?> Function({required String title, String? notes})?
          onMakeHabit,
      // The link list to emit, for a test that needs the form collapsed.
      List<CarvedOutcome>? linked,
      ValueChanged<bool>? onProcessingChanged,
      ClarifyModeNotifier? modeNotifier,
      ClarificationService? service,
    }) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(cardHarness(
        mode,
        capture,
        onMakeHabit: onMakeHabit,
        onProcessingChanged: onProcessingChanged,
        modeNotifier: modeNotifier,
        service: service,
      ));
      // The card resolves the Capture before it builds the section, so the
      // section subscribes a frame later than the widget tree appears.
      // `carved` is a broadcast controller and replays nothing, so seeding it
      // any earlier drops the list on the floor and leaves the section stuck
      // loading — which is now visible, because loading no longer passes
      // itself off as an empty list.
      await _pumpFrames(tester);
      carved.add(linked ?? const []);
      await _pumpFrames(tester);
    }

    /// The title field's live [EditableText], so a test can read its focus and
    /// its controller rather than the [TextField] wrapper.
    EditableText titleField(WidgetTester tester) => tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('outcome_title')),
            matching: find.byType(EditableText),
          ),
        );

    // #1254: making a Habit ends the clarify, so nothing else on this Capture
    // may start beside it. Blocking the pointer alone is not enough — a field
    // or button that already holds focus stays open to the keyboard.
    testWidgets(
        'nothing on the form or the bar starts while a Habit is being saved',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Stretch mat', userId: _userId);

      final gate = Completer<void>();
      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        onMakeHabit: ({required String title, String? notes}) async {
          await gate.future;
          return null;
        },
      );

      // Naming the Outcome makes every destination live and offers the merge
      // suggestion, so a blocked tap below cannot pass because the control was
      // disabled for a blank title.
      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Stretch');
      await _pumpFrames(tester);
      expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget);
      expect(titleField(tester).focusNode.hasFocus, isTrue);

      await tester.tap(find.text('Make it a Habit'));
      await _pumpFrames(tester);

      // The keyboard goes with the pointer.
      expect(titleField(tester).focusNode.hasFocus, isFalse,
          reason: 'a focused field must not stay open to the keyboard');
      await tester.tap(find.byKey(const Key('outcome_title')),
          warnIfMissed: false);
      await _pumpFrames(tester);
      expect(titleField(tester).focusNode.hasFocus, isFalse,
          reason: 'tapping the field must not give the focus back');

      await tester.tap(find.byKey(const Key('outcome_match_o1')),
          warnIfMissed: false);
      // The Priority and energy pickers say the same three words, so each tap
      // is scoped to its own picker.
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyPriorityPicker),
          matching: find.text('High'),
        ),
        warnIfMissed: false,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(ClarifyEnergyPicker),
          matching: find.text('High'),
        ),
        warnIfMissed: false,
      );
      await tester.tap(find.text('30m'), warnIfMissed: false);
      await tester.tap(find.text('Set date'), warnIfMissed: false);
      for (final label in [
        'Next Action',
        'Waiting For',
        'Someday',
        'Already done',
        'Discard Capture',
      ]) {
        await tester.tap(find.text(label), warnIfMissed: false);
      }
      await _pumpFrames(tester);

      // Nothing opened and nothing was collected…
      expect(find.byType(NextActionDialog), findsNothing);
      expect(find.byType(DatePickerDialog), findsNothing);
      expect(find.byType(PersonTagPickerSheet), findsNothing);
      expect(
        tester
            .widget<ClarifyPriorityPicker>(find.byType(ClarifyPriorityPicker))
            .selected,
        isNull,
      );
      expect(
        tester
            .widget<ClarifyEnergyPicker>(find.byType(ClarifyEnergyPicker))
            .selected,
        isNull,
      );
      expect(
        tester
            .widgetList<ClarifyEstimateChip>(find.byType(ClarifyEstimateChip))
            .every((chip) => !chip.selected),
        isTrue,
      );
      // …and nothing was written: no merge, no carve, no verdict.
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      expect(await db.select(db.todos).get(), hasLength(1),
          reason: 'only the pre-existing Outcome is in storage');
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect(titleField(tester).controller.text, 'Stretch');

      // Failing the Habit save is what shows the controls were *held*, not
      // disabled: they work again afterwards, and the typing survived.
      gate.completeError(StateError('habit write failed'));
      await _pumpFrames(tester);

      expect(find.text("Couldn't make it a Habit. It's still in your Inbox."),
          findsOneWidget);
      expect(titleField(tester).controller.text, 'Stretch');

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(1));
    });

    testWidgets('the Outcome list and Done hold while a Habit is being saved',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      final linked = await _readCarved(db, 'c1');

      final gate = Completer<void>();
      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        linked: linked,
        onMakeHabit: ({required String title, String? notes}) async {
          await gate.future;
          return null;
        },
      );

      // The Capture already claims an Outcome, so the form is collapsed and
      // the verdict is the completing one.
      expect(find.byKey(const Key('add_outcome_call')), findsOneWidget);
      expect(find.byKey(const Key('outcome_title')), findsNothing);
      expect(find.text('Done with this Capture'), findsOneWidget);

      await tester.tap(find.text('Make it a Habit'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('Remove from this Capture'),
          warnIfMissed: false);
      await tester.tap(find.byKey(const Key('add_outcome_call')),
          warnIfMissed: false);
      await tester.tap(find.text('Done with this Capture'),
          warnIfMissed: false);
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect(find.byKey(const Key('outcome_title')), findsNothing,
          reason: 'the call to add must not have opened the form');
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);

      gate.completeError(StateError('habit write failed'));
      await _pumpFrames(tester);

      await tester.tap(find.text('Done with this Capture'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    });

    // Blocking the pointer only stops *new* hit tests: a tap whose finger went
    // down before the Habit save started still delivers its release to the
    // button it landed on. So the lock has to be read when the action runs.
    testWidgets(
        'a tap already under the finger does not start while a Habit is being '
        'saved', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Stretch mat', userId: _userId);

      final gate = Completer<void>();
      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        onMakeHabit: ({required String title, String? notes}) async {
          await gate.future;
          return null;
        },
      );

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Stretch');
      await _pumpFrames(tester);

      // Two fingers: one rests on Someday, the other makes the Habit.
      final someday = await tester.startGesture(
        tester.getCenter(find.text('Someday')),
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('Make it a Habit'));
      await _pumpFrames(tester);

      // The first finger lifts inside the save window. Its release still
      // reaches the Someday button.
      await someday.up();
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty,
          reason: 'no destination may start beside the Habit save');
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);

      // Held, not disabled: once the Habit save fails, the same tap works.
      gate.completeError(StateError('habit write failed'));
      await _pumpFrames(tester);

      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(1));
    });

    testWidgets(
        'a tap already under the finger does not edit the Outcomes while a '
        'Habit is being saved', (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      final linked = await _readCarved(db, 'c1');

      final gate = Completer<void>();
      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        linked: linked,
        onMakeHabit: ({required String title, String? notes}) async {
          await gate.future;
          return null;
        },
      );

      // One finger on the row's ✕, one on the call to add another Outcome.
      final retract = await tester.startGesture(
        tester.getCenter(find.byTooltip('Remove from this Capture')),
      );
      final addAnother = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('add_outcome_call'))),
      );
      await _pumpFrames(tester);
      await tester.tap(find.text('Make it a Habit'));
      await _pumpFrames(tester);

      await retract.up();
      await addAnother.up();
      await _pumpFrames(tester);

      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1'],
          reason: 'the link must survive the Habit save');
      expect(find.byKey(const Key('outcome_title')), findsNothing,
          reason: 'the call to add must not have opened the form');

      gate.completeError(StateError('habit write failed'));
      await _pumpFrames(tester);

      // And both work again once the save has failed.
      await tester.tap(find.byKey(const Key('add_outcome_call')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('outcome_title')), findsOneWidget);
    });

    // A save that settles after the mode changed must not release a lock that
    // the *new* bar's save still holds: a synced preference can switch the
    // card from n-m to 1-1 while a destination is being saved.
    testWidgets(
        'a routing save that settles after the mode switched does not reopen '
        "the host's escapes", (tester) async {
      final capture = await _insertCapture(db, 'c1');
      final service = _SequencedClarificationService(db);
      final mode = _SwitchableClarifyMode(ClarifyMode.nToM);
      final busy = <bool>[];

      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        modeNotifier: mode,
        service: service,
        onProcessingChanged: busy.add,
      );

      await tester.enterText(
          find.byKey(const Key('outcome_title')), 'Stretch');
      await _pumpFrames(tester);

      // The n-m Someday save parks on the first gate.
      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      expect(service.gates, hasLength(1));
      expect(busy.last, isTrue);

      // The mode switches under the open card, as a synced preference does.
      mode.switchTo(ClarifyMode.oneToOne);
      await _pumpFrames(tester);
      expect(find.byType(CaptureOutcomesSection), findsNothing);

      // The 1-1 bar starts its own save, parked on the second gate.
      await tester.tap(find.text('Someday'));
      await _pumpFrames(tester);
      expect(service.gates, hasLength(2));
      expect(busy.last, isTrue);

      // The old save settles first. Its own lock goes; the new one must not.
      service.gates[0].complete();
      await _pumpFrames(tester);
      expect(busy.last, isTrue,
          reason: "the 1-1 bar's write is still in flight");

      service.gates[1].complete();
      await _pumpFrames(tester);
      expect(busy.last, isFalse);
    });

    // A link save that settles after the mode changed must not release a lock
    // that the *new* section's save still holds: a synced preference can
    // switch the card from n-m to 1-1 and back while a link is being written,
    // and the section that started that write is gone by then.
    testWidgets(
        'a link save that settles after the mode switched does not reopen '
        "the host's escapes", (tester) async {
      final capture = await _insertCapture(db, 'c1');
      // Two Outcomes this Capture already claims, so a retraction only
      // detaches them and neither write touches the other.
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Plan the trip', userId: _userId);
      await db.todoDao
          .insertOutcome(id: 'o2', title: 'Book the flights', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      await db.captureDao.linkOutcome('c1', 'o2', _userId);
      final linked = await _readCarved(db, 'c1');

      final service = _HeldWritesService(db);
      final mode = _SwitchableClarifyMode(ClarifyMode.nToM);
      final busy = <bool>[];

      await pumpCard(
        tester,
        ClarifyMode.nToM,
        capture,
        linked: linked,
        modeNotifier: mode,
        service: service,
        onProcessingChanged: busy.add,
      );

      // The first retraction parks on its gate.
      final first = Completer<void>();
      service.retractGate = first;
      await tester.tap(find.byTooltip('Remove from this Capture').first);
      await _pumpFrames(tester);
      expect(busy.last, isTrue);

      // The mode switches under the open card, as a synced preference does.
      mode.switchTo(ClarifyMode.oneToOne);
      await _pumpFrames(tester);
      expect(find.byType(CaptureOutcomesSection), findsNothing);

      mode.switchTo(ClarifyMode.nToM);
      await _pumpFrames(tester);
      // The list stream replays nothing, so the new section is handed the
      // links again.
      carved.add(linked);
      await _pumpFrames(tester);
      expect(find.byTooltip('Remove from this Capture'), findsNWidgets(2));

      // The new section starts its own retraction, parked on its own gate.
      final second = Completer<void>();
      service.retractGate = second;
      await tester.tap(find.byTooltip('Remove from this Capture').at(1));
      await _pumpFrames(tester);
      expect(busy.last, isTrue);

      // The old save settles first. Its own lock goes; the new one must not.
      first.complete();
      // The unlink is a real write on a real database: it lands on the real
      // event queue, and a bounded pump of frames does not wait for it. The
      // row is then read before the unlink has been written (docs/TESTING.md).
      await drainRealAsync(tester);
      expect(await db.captureDao.outcomeIdsForCapture('c1'),
          isNot(contains('o1')),
          reason: 'the old save landed');
      expect(busy.last, isTrue,
          reason: "the new section's link save is still in flight");

      second.complete();
      await drainRealAsync(tester);
      expect(busy.last, isFalse);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty,
          reason: 'both saves landed');
    });

    testWidgets('oneToOne keeps PROCESS TO and grows no n-m section',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpCard(tester, ClarifyMode.oneToOne, capture);

      expect(find.text('PROCESS TO'), findsOneWidget);
      expect(find.byType(CaptureOutcomesSection), findsNothing);
    });

    testWidgets('oneToOne narrows to four destinations plus the verdict',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpCard(tester, ClarifyMode.oneToOne, capture);

      // 1-1 is this surface with two parameters flipped: it keeps the
      // destinations and gains the Capture-scoped verdict. "Already done" is
      // the fourth destination — a Capture that is already finished becomes a
      // completed Outcome — and the verdict sits after it.
      expect(find.text('Next Action'), findsOneWidget);
      expect(find.text('Waiting For'), findsOneWidget);
      expect(find.text('Someday'), findsOneWidget);
      expect(find.text('Already done'), findsOneWidget);
      expect(find.text('Trash'), findsNothing);
      expect(find.text('Discard Capture'), findsOneWidget);
    });

    testWidgets('nToM renders the section instead of PROCESS TO',
        (tester) async {
      final capture = await _insertCapture(db, 'c1');
      await pumpCard(tester, ClarifyMode.nToM, capture);

      expect(find.text('PROCESS TO'), findsNothing);
      expect(find.byKey(const Key('capture_text')), findsOneWidget);
      expect(find.byKey(const Key('outcome_title')), findsOneWidget);
      expect(find.text('Discard Capture'), findsOneWidget);
    });
  });

  // The suggested Outcome title from the phone's built-in model (#1433). The
  // suggestion is for the Capture's *first* Outcome, so it belongs to the form
  // only while the Capture has yielded none.
  group('the suggested Outcome (#1433)', () {
    String titleText(WidgetTester tester) => tester
        .widget<TextField>(find.byKey(const Key('outcome_title')))
        .controller!
        .text;

    OutlinedButton nextAction(WidgetTester tester) => tester.widget(
          find.ancestor(
            of: find.text('Next Action'),
            matching: find.byType(OutlinedButton),
          ),
        );

    testWidgets(
        'Use names the Outcome, opens the destinations and refreshes the '
        'matches', (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'call dentist');
      // An Outcome nobody has claimed, whose title is what the model answers:
      // the merge suggestions must follow the suggestion into the field.
      await db.todoDao
          .insertOutcome(id: 'o1', title: _suggestion, userId: _userId);
      await pumpSection(
        tester,
        capture,
        model: FakeOnDeviceModel(answer: _suggestion),
      );

      expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
      expect(nextAction(tester).onPressed, isNull,
          reason: 'nothing is named yet, so nothing may be routed');

      await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
      await settle(tester);

      expect(titleText(tester), _suggestion);
      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      expect(nextAction(tester).onPressed, isNotNull,
          reason: 'the suggestion names the Outcome');
      expect(find.byKey(const Key('outcome_match_o1')), findsOneWidget,
          reason: 'the matches are searched for what the field now holds');
    });

    testWidgets('a Capture that already has an Outcome gets no suggestion',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'call dentist');
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Teeth cleaned', userId: _userId);
      await db.captureDao.linkOutcome('c1', 'o1', _userId);
      final model = FakeOnDeviceModel(answer: _suggestion);

      await pumpSection(tester, capture, model: model);

      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      expect(model.prompts, isEmpty,
          reason: 'the model is not asked for an Outcome that already exists');
    });

    testWidgets('a phone without the model leaves the fields where they were',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'call dentist');
      final model = FakeOnDeviceModel(ready: false);

      await pumpSection(tester, capture, model: model);
      await settle(tester);

      expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
      expect(model.prompts, isEmpty);
      // The row owns its spacing, so a row that draws nothing leaves the
      // space between the two fields exactly as it has always been.
      expect(
        tester.getTopLeft(find.byKey(const Key('outcome_notes'))).dy -
            tester.getBottomLeft(find.byKey(const Key('outcome_title'))).dy,
        12,
        reason: 'a phone without the model sees the form as it was',
      );
    });

    // The accepted correction: the row hands the title to the host and goes
    // only when the host says it set the field. A host lock is not part of
    // the row's own `enabled`, so a tap can land while the host is locked.
    testWidgets(
        'a locked host leaves the field alone and the suggestion on screen',
        (tester) async {
      final capture = await _insertCapture(db, 'c1', title: 'call dentist');
      await pumpSection(
        tester,
        capture,
        model: FakeOnDeviceModel(answer: _suggestion),
        isHostLocked: () => true,
      );

      expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);

      await tester.tap(find.byKey(const Key('outcome_suggestion_use')));
      await settle(tester);

      expect(titleText(tester), '',
          reason: 'a locked host writes nothing');
      expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget,
          reason: 'the suggestion stays until it has been used');
    });
  });
}
