/// The visible field set of every clarify host (issue #1289).
///
/// Each clarify host shows the canonical fields, less what that host
/// deliberately leaves out. The omissions are decisions, not oversights —
/// docs/DESIGN.md § Deliberate variations records each one — so this file
/// pins them: a host that quietly grows or loses a field is caught here.
/// The order of the fields is pinned too, so a host that moves one is caught
/// here as well.
///
/// The hosts, and what each one leaves out:
///
/// - the Inbox clarify screen — no folder and no labels, because its hints
///   are consumed once as draft input for the Outcome the Capture becomes;
/// - the ceremony clarify step — every canonical field;
/// - the re-clarify route — every canonical field, less the Place and the
///   time when the Outcome has no current Action to carry them;
/// - the n-m New Outcome form — the form's own fields only: no folder, no
///   labels, no Place, no time and no routing bar of its own, because the
///   form creates an Outcome that does not exist yet and the section's bar
///   is where that Outcome is routed;
/// - the re-clarify prompt — the verdicts and nothing else.
///
/// **Its own file, deliberately.** Every host binds to live drift watches, and
/// a watch left open when the tree goes leaves a timer pending that the
/// *next* test pays for. A file of its own keeps that trap away from the
/// other clarify tests, and every test here takes the tree off screen when
/// it is done (docs/TESTING.md).
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/database/daos/place_dao.dart' show NamedPlaceWithUse;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_permission_flow.dart';
import 'package:jeeves/providers/places_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/inbox/inbox_clarify_screen.dart';
import 'package:jeeves/utils/snapshot_nav.dart';
import 'package:jeeves/widgets/ceremony/clarify_step.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:jeeves/widgets/reclarify_prompt_sheet.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// The labelled rows a clarify host can show, in the order the card lays them
/// out.
///
/// The title and the notes are text fields and carry no label of their own,
/// so they are asserted by their keys instead.
const _labelledFields = <String>[
  'FOLDER',
  'LABELS',
  'PRIORITY',
  'ENERGY LEVEL',
  'TIME ESTIMATE',
  'DUE DATE',
  'PLACE',
  'TIME',
  'PROCESS TO',
];

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<Capture> _insertCapture(
  GtdDatabase db, {
  required String id,
  String title = 'Buy hinges',
}) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
        id: Value(id),
        title: Value(title),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  return (await db.captureDao.getCapture(id))!;
}

Future<Todo> _insertOutcome(
  GtdDatabase db, {
  required String id,
  String title = 'Buy hinges',
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  return (await db.todoDao.getTodo(id))!;
}

/// An Outcome with a current Action of its own.
///
/// A Place and a time live on an Action, so an Outcome with one is the shape
/// that can carry them.
Future<Todo> _insertOutcomeWithAction(
  GtdDatabase db, {
  required String id,
  String title = 'Buy hinges',
  String actionText = 'work on it',
}) async {
  final todo = await _insertOutcome(db, id: id, title: title);
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: actionText,
    userId: _userId,
  );
  return todo;
}

/// A viewport tall enough for the whole card to fit.
///
/// The card is a ListView and builds its children lazily, so on a phone-sized
/// screen the fields below the fold are not there to be found. A tall
/// viewport says which fields are on the card without moving anything.
void _useTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(500, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Pumps a bounded number of frames instead of [WidgetTester.pumpAndSettle].
///
/// The clarify path writes through the real Drift database, and each write
/// keeps drift's StreamQueryStore emitting, so `pumpAndSettle` never reaches
/// a quiet frame (docs/TESTING.md).
Future<void> _pumpFrames(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Takes the tree off screen when the test is done.
///
/// A watch that is still open when the tree goes leaves a timer pending —
/// which the *next* test would pay for. Unmounting here and pumping twice
/// closes the watch and lets the timer run, so this test leaves nothing
/// behind.
Future<void> _closeTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 10));
  await tester.pump(const Duration(milliseconds: 10));
}

/// The canonical fields on screen, in the order the tree holds them.
///
/// The labels come from the tree, so a host that reorders its fields reads
/// differently here. Only the canonical labels are collected: a host may
/// carry labels of its own, such as the n-m form's NEW OUTCOME.
List<String> _fieldsOn(WidgetTester tester) {
  return tester
      .widgetList<ClarifyFieldLabel>(find.byType(ClarifyFieldLabel))
      .map((label) => label.label)
      .where(_labelledFields.contains)
      .toList();
}

/// Asserts which of the canonical fields are on screen, and in what order.
///
/// [visible] is the canonical list less what this host leaves out, in the
/// order the card lays the fields out. [omitted] is as much a part of the
/// claim as [visible]: a field that is deliberately left out must not turn up
/// by accident.
void _expectFields(
  WidgetTester tester, {
  required List<String> visible,
  required List<String> omitted,
}) {
  expect(_fieldsOn(tester), orderedEquals(visible),
      reason: 'this host shows these fields in this order');
  for (final label in visible) {
    expect(find.text(label), findsOneWidget,
        reason: '$label belongs on this host');
  }
  for (final label in omitted) {
    expect(find.text(label), findsNothing,
        reason: '$label is deliberately left out of this host');
  }
}

/// The providers every clarify host reads, answered without a live watch.
///
/// Static streams, so no host subscribes to a drift watch and leaves a
/// pending timer behind on dispose (docs/TESTING.md).
List<Override> _hostOverrides(
  GtdDatabase db, {
  Capture? capture,
  Todo? todo,
}) {
  return [
    ...pinAllOnOneScreen,
    databaseProvider.overrideWithValue(db),
    if (capture != null)
      captureProvider(capture.id).overrideWith((_) => Stream.value(capture)),
    if (capture != null)
      captureTagHintsProvider(capture.id)
          .overrideWith((_) => Stream.value(const <Tag>[])),
    if (capture != null)
      carvedOutcomesProvider(capture.id)
          .overrideWith((_) => Stream.value(const <CarvedOutcome>[])),
    if (todo != null)
      taskDetailTodoProvider(todo.id).overrideWith((_) => Stream.value(todo)),
    if (todo != null)
      taskTagsProvider(todo.id)
          .overrideWith((_) => Stream.value(const <Tag>[])),
    if (todo != null)
      // The Outcome's current Action — the one that decides whether the card
      // has a Place and a time to show — and the Place and time catalogues.
      ...clarifyHostOverrides(db, todo.id),
    personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
    contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
    contextTagsWithCountProvider
        .overrideWith((_) => Stream.value(const <TagWithCount>[])),
    projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
    namedPlacesWithUseCountProvider
        .overrideWith((_) => Stream.value(const <NamedPlaceWithUse>[])),
  ];
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    // The location was asked for on this device already, so a Place does not
    // raise a dialog the card has no business raising.
    SharedPreferences.setMockInitialValues({locationPermissionAskedKey: true});
    db = _openInMemory();
  });
  tearDown(() async => db.close());

  testWidgets('the Inbox clarify screen shows the canonical fields without '
      'the folder and the labels', (tester) async {
    _useTallViewport(tester);
    final capture = await _insertCapture(db, id: 'c1');

    // The screen is the host: it is what decides the card's tag section.
    await tester.pumpWidget(
      ProviderScope(
        overrides: _hostOverrides(db, capture: capture),
        child: MaterialApp(
          home: InboxClarifyScreen(captureId: capture.id),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byKey(const Key('clarify_title')), findsOneWidget);
    expect(find.byKey(const Key('clarify_notes')), findsOneWidget);
    _expectFields(
      tester,
      visible: const [
        'PRIORITY',
        'ENERGY LEVEL',
        'TIME ESTIMATE',
        'DUE DATE',
        'PLACE',
        'TIME',
        'PROCESS TO',
      ],
      omitted: const ['FOLDER', 'LABELS'],
    );

    await _closeTree(tester);
  });

  testWidgets('the ceremony clarify step shows every canonical field',
      (tester) async {
    _useTallViewport(tester);
    final capture = await _insertCapture(db, id: 'c1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: _hostOverrides(db, capture: capture),
        child: MaterialApp(
          home: Scaffold(
            body: ClarifyStep(
              nav: SnapshotNav<String>(items: [capture.id], index: 0),
              routings: const {},
              onAfterRoute: (_) async {},
              onAdvance: () async {},
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byKey(const Key('clarify_title')), findsOneWidget);
    expect(find.byKey(const Key('clarify_notes')), findsOneWidget);
    _expectFields(tester, visible: _labelledFields, omitted: const []);

    await _closeTree(tester);
  });

  testWidgets('the re-clarify route shows every canonical field while the '
      'Outcome has a current Action', (tester) async {
    _useTallViewport(tester);
    final todo = await _insertOutcomeWithAction(db, id: 'o1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: _hostOverrides(db, todo: todo),
        child: MaterialApp(
          home: ReclarifyRoute(todoId: todo.id),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byKey(const Key('clarify_title')), findsOneWidget);
    expect(find.byKey(const Key('clarify_notes')), findsOneWidget);
    _expectFields(tester, visible: _labelledFields, omitted: const []);

    await _closeTree(tester);
  });

  testWidgets('the re-clarify route leaves the Place and the time out while '
      'the Outcome has no current Action', (tester) async {
    _useTallViewport(tester);
    final todo = await _insertOutcome(db, id: 'o1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: _hostOverrides(db, todo: todo),
        child: MaterialApp(
          home: ReclarifyRoute(todoId: todo.id),
        ),
      ),
    );
    await _pumpFrames(tester);

    _expectFields(
      tester,
      visible: const [
        'FOLDER',
        'LABELS',
        'PRIORITY',
        'ENERGY LEVEL',
        'TIME ESTIMATE',
        'DUE DATE',
        'PROCESS TO',
      ],
      omitted: const ['PLACE', 'TIME'],
    );

    await _closeTree(tester);
  });

  testWidgets('the n-m New Outcome form leaves the card\'s own fields out',
      (tester) async {
    _useTallViewport(tester);
    final capture = await _insertCapture(db, id: 'c1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          ..._hostOverrides(db, capture: capture),
          clarifyModeProvider.overrideWith(() => _FixedClarifyMode(
                ClarifyMode.nToM,
              )),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ClarifyCard.forCapture(
              captureId: capture.id,
              tagSection: ClarifyTagSection.editablePickers,
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byKey(const Key('outcome_title')), findsOneWidget);
    expect(find.byKey(const Key('outcome_notes')), findsOneWidget);
    _expectFields(
      tester,
      visible: const [
        'PRIORITY',
        'ENERGY LEVEL',
        'TIME ESTIMATE',
        'DUE DATE',
      ],
      omitted: const ['FOLDER', 'LABELS', 'PLACE', 'TIME', 'PROCESS TO'],
    );

    await _closeTree(tester);
  });

  testWidgets('the re-clarify prompt shows the verdicts and no fields',
      (tester) async {
    final todo = await _insertOutcome(db, id: 'o1');

    await tester.pumpWidget(
      ProviderScope(
        overrides: _hostOverrides(db, todo: todo),
        child: MaterialApp(
          home: Scaffold(body: ReclarifyPromptSheet(todo: todo)),
        ),
      ),
    );
    await _pumpFrames(tester);

    // The four ruled verdicts, and nothing else.
    expect(find.text('Outcome achieved'), findsOneWidget);
    expect(find.text('More to do…'), findsOneWidget);
    expect(find.text('Waiting on someone…'), findsOneWidget);
    expect(find.text('Defer'), findsOneWidget);

    // No field of the canonical set, and no title or notes either.
    for (final label in _labelledFields) {
      expect(find.text(label), findsNothing,
          reason: '$label is not on the prompt');
    }
    expect(_fieldsOn(tester), isEmpty,
        reason: 'the prompt carries no field');
    expect(find.byKey(const Key('clarify_title')), findsNothing);
    expect(find.byKey(const Key('clarify_notes')), findsNothing);

    await _closeTree(tester);
  });
}

/// A clarify mode the test fixes, standing in for the synced preference.
class _FixedClarifyMode extends ClarifyModeNotifier {
  _FixedClarifyMode(this._mode);

  final ClarifyMode _mode;

  @override
  ClarifyMode build() => _mode;
}
