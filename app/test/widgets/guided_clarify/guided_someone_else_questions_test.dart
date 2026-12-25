import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/guided_clarify/guided_question_back.dart';
import 'package:jeeves/widgets/guided_clarify/guided_someone_else_questions.dart';

import '../../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// A store whose read of Person rows by id can be held open, so a check can
/// be caught still in flight when the user leaves the question it belongs to.
class _GatedTagDao extends TagDao {
  _GatedTagDao(super.db);

  Completer<void>? _held;
  Completer<void>? _arrived;
  bool _started = false;

  /// Whether a held read has reached the store.
  bool get readStarted => _started;

  /// Holds every following read of the Person rows until [release].
  void hold() {
    _held = Completer<void>();
    _arrived = Completer<void>();
  }

  /// Completes once a held read has reached the store.
  Future<void> get readArrived => _arrived!.future;

  void release() {
    final held = _held;
    _held = null;
    if (held != null && !held.isCompleted) held.complete();
  }

  @override
  Future<List<Tag>> getTagsByIds(Set<String> ids) async {
    final held = _held;
    if (held != null) {
      _started = true;
      final arrived = _arrived;
      if (arrived != null && !arrived.isCompleted) arrived.complete();
      await held.future;
    }
    return super.getTagsByIds(ids);
  }
}

class _GatedDatabase extends GtdDatabase {
  _GatedDatabase(super.executor);

  _GatedTagDao? _tags;

  @override
  TagDao get tagDao => _tags ??= _GatedTagDao(this);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ClarifyRetention retention;
  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    retention = ClarifyRetention();
  });
  tearDown(() => db.close());

  Future<ProviderContainer> mountAtWho(
    WidgetTester tester, {
    GuidedQuestion at = GuidedQuestion.people,
    GuidedClarifyAnswers answers = const GuidedClarifyAnswers(
      outcome: 'Quote received',
      nextAction: 'Ask for a quote',
      who: GuidedWho.someoneElse,
    ),
    DateTime? now,
    DateTime Function()? clock,
    GtdDatabase? store,
  }) async {
    final ts = DateTime.now();
    await (store ?? db).captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('quote from Sam'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
    retention.stashGuided(
      'c1',
      GuidedClarifyState(
        answers: answers,
        visited: [
          GuidedQuestion.somethingToDo,
          GuidedQuestion.outcome,
          GuidedQuestion.who,
          if (at == GuidedQuestion.followUp) GuidedQuestion.people,
          at,
        ],
      ),
    );
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(store ?? db),
        clockProvider.overrideWithValue(
          clock ?? () => now ?? DateTime(2026, 12, 17, 12),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: GuidedClarify(captureId: 'c1', retention: retention),
          ),
        ),
      ),
    );
    await _settle(tester);
    return container;
  }

  Future<GuidedClarifyState> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // Let the timers that dropping drift's streams schedule run out.
    await tester.pump(const Duration(seconds: 1));
    return retention.readGuided('c1')!;
  }

  FilledButton continueButton(WidgetTester tester) =>
      tester.widget(find.byKey(const Key('guided_continue')));

  testWidgets('Who? needs somebody before Continue', (tester) async {
    await db.tagDao.createPersonTag('Sam', 'local');
    await mountAtWho(tester);
    expect(find.text('Who?'), findsOneWidget);
    expect(find.text('Search or add a person'), findsOneWidget);
    expect(continueButton(tester).onPressed, isNull);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    expect(continueButton(tester).onPressed, isNotNull);
  });

  testWidgets('several people can be chosen and Back keeps them', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    final alex = await db.tagDao.createPersonTag('Alex', 'local');
    final container = await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tester.tap(find.text('Alex'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(find.text('When do you want to follow up?'), findsOneWidget);
    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await _settle(tester);
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.people);
    expect(state.answers.personTagIds, [sam, alex]);
  });

  testWidgets('a person the Capture was tagged with is preselected once', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await db.captureDao.assignTagHint('c1', sam, 'local');
    await mountAtWho(tester);
    expect(continueButton(tester).onPressed, isNotNull);
    final state = await leave(tester);
    expect(state.answers.personTagIds, isEmpty); // not yet continued
  });

  testWidgets('a removed Person is not preselected (#1184)', (tester) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await db.captureDao.assignTagHint('c1', sam, 'local');
    await db.captureDao.removeTagHint('c1', sam);
    await mountAtWho(tester);
    expect(continueButton(tester).onPressed, isNull);
  });

  testWidgets('a chosen Person whose row is gone is dropped while Who? is open', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    final bob = await db.tagDao.createPersonTag('Bob', 'local');
    await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();

    // Sam's Person row goes while the question is open, as sync would do it.
    await tester.runAsync(() => db.tagDao.deleteTag(sam));
    await _settle(tester);

    await tester.tap(find.text('Bob'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(find.text('When do you want to follow up?'), findsOneWidget);
    final state = await leave(tester);
    expect(state.answers.personTagIds, [bob]);
  });

  testWidgets(
      'a check still in flight when Continue is tapped leaves the answered '
      'question alone', (tester) async {
    final gated = _GatedDatabase(NativeDatabase.memory());
    addTearDown(() => gated.close());
    final gate = gated.tagDao as _GatedTagDao;
    final sam = await gated.tagDao.createPersonTag('Sam', 'local');
    final bob = await gated.tagDao.createPersonTag('Bob', 'local');
    await mountAtWho(tester, store: gated);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tester.tap(find.text('Bob'));
    await tester.pump();
    await _settle(tester);

    // Sam's row goes while the question is open, as sync would do it, and the
    // check that follows is held open at the store.
    gate.hold();
    await tester.runAsync(() => gated.tagDao.deleteTag(sam));
    await _settle(tester);
    await tester.runAsync(() => gate.readArrived);

    // The user answers before the check lands.
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.runAsync(() async {
      gate.release();
      await pumpEventQueue();
    });
    await tester.pump();
    expect(find.text('When do you want to follow up?'), findsOneWidget);

    // The answer the user gave stands. The read that landed afterwards belongs
    // to the question they have left, and it must not rewrite it: filing
    // refuses a Person who is gone, while a draft emptied here would route the
    // Outcome to Waiting For on nobody.
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.followUp);
    expect(state.answers.personTagIds, [sam, bob]);
  });

  testWidgets(
      'a check that starts after Continue leaves the answered question alone',
      (tester) async {
    final gated = _GatedDatabase(NativeDatabase.memory());
    addTearDown(() => gated.close());
    final gate = gated.tagDao as _GatedTagDao;
    final sam = await gated.tagDao.createPersonTag('Sam', 'local');
    await mountAtWho(tester, store: gated);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await _settle(tester);

    // The user answers. The frame that replaces the question with the next
    // one is not built yet, so the question is still mounted.
    gate.hold();
    await tester.tap(find.byKey(const Key('guided_continue')));

    // Sam's row goes in that frame, as sync would do it. The notification
    // reaches the question that is still showing, and the check it starts is
    // held open at the store, then lands — all before the next frame.
    await tester.runAsync(() => gated.tagDao.deleteTag(sam));
    for (var i = 0; i < 40 && !gate.readStarted; i++) {
      await tester.idle();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    await tester.runAsync(() async {
      gate.release();
      await pumpEventQueue();
    });
    for (var i = 0; i < 5; i++) {
      await tester.idle();
    }
    await tester.pump();
    expect(find.text('When do you want to follow up?'), findsOneWidget);

    // The answer the user gave stands. A check that began after Continue
    // belongs to a question the user has answered as surely as one that was
    // in flight when they tapped it: dropping a Person from it would empty
    // the choice the draft carries into filing, and route the Outcome to
    // Waiting For on nobody. Filing refuses a Person who is gone, and Back
    // offers this question again with the choice still on show.
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.followUp);
    expect(state.answers.personTagIds, [sam]);
  });

  testWidgets('Back to Who? drops a chosen Person whose row is gone', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    final container = await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(find.text('When do you want to follow up?'), findsOneWidget);

    await tester.runAsync(() => db.tagDao.deleteTag(sam));
    await _settle(tester);

    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await _settle(tester);
    expect(find.text('Who?'), findsOneWidget);
    expect(continueButton(tester).onPressed, isNull);
    final state = await leave(tester);
    expect(state.answers.personTagIds, isEmpty);
  });

  testWidgets('a removed Person keeps their row, so they stay chosen', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();

    // Removed, not deleted: the row stays, so the choice still stands (#1184).
    await tester.runAsync(() => db.tagDao.removePerson(sam));
    await _settle(tester);

    expect(continueButton(tester).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.answers.personTagIds, [sam]);
  });

  testWidgets('a removed Person whose row then goes is dropped', (
    tester,
  ) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tester.runAsync(() => db.tagDao.removePerson(sam));
    await _settle(tester);
    expect(continueButton(tester).onPressed, isNotNull);

    // The picker stopped listing Sam when they were removed, so the list
    // looks the same before and after the row goes — and the choice still has
    // to lose them.
    await tester.runAsync(() => db.tagDao.deleteTag(sam));
    await _settle(tester);

    expect(continueButton(tester).onPressed, isNull);
  });

  testWidgets('a Person added from the question stays chosen', (tester) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await mountAtWho(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();

    await tester.tap(find.text('Add person'));
    await tester.pump();
    await tester.enterText(
      find.widgetWithText(TextField, 'Person name'),
      'Bob',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await _settle(tester);

    expect(continueButton(tester).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    final state = await leave(tester);
    final bob = (await db.select(db.tags).get())
        .firstWhere((tag) => tag.name == 'Bob')
        .id;
    expect(state.answers.personTagIds, [sam, bob]);
  });

  testWidgets(
      'a Person dropped while the first pick is one frame old does not '
      're-tick a Person the user just unticked', (tester) async {
    final gated = _GatedDatabase(NativeDatabase.memory());
    addTearDown(() => gated.close());
    final gate = gated.tagDao as _GatedTagDao;
    final sam = await gated.tagDao.createPersonTag('Sam', 'local');
    final alex = await gated.tagDao.createPersonTag('Alex', 'local');
    final ts = DateTime.now();
    await gated.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('quote from Sam'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
    await gated.captureDao.assignTagHint('c1', sam, 'local');
    await gated.captureDao.assignTagHint('c1', alex, 'local');

    // The flow keeps every draft and shows it on the next frame, so the
    // question's own copy of the answers is one frame ahead of its parent's.
    final drafts = <GuidedClarifyAnswers>[];
    var answers = const GuidedClarifyAnswers(who: GuidedWho.someoneElse);
    Widget question() => ProviderScope(
          overrides: [databaseProvider.overrideWithValue(gated)],
          child: MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => GuidedPeopleQuestion(
                  captureId: 'c1',
                  answers: answers,
                  onContinue: (_) {},
                  onDraftChanged: (next) {
                    drafts.add(next);
                    answers = next;
                    setState(() {});
                  },
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(question());
    await _settle(tester);
    expect(continueButton(tester).onPressed, isNotNull); // the hints are ticked

    // The user unticks the suggested Sam: the first pick this question has
    // seen, so the parent's answers still say nobody has picked. The check
    // the pick starts is held open at the store.
    gate.hold();
    await tester.tap(find.text('Sam'));
    expect(drafts.length, 1, reason: 'the untick is a pick');
    await tester.runAsync(() => gate.readArrived);

    // Alex's row goes, as sync would do it, and the check lands on the next
    // frame, before the parent has shown that pick.
    await tester.runAsync(() async {
      await gated.tagDao.deleteTag(alex);
      gate.release();
    });
    await tester.pump();
    expect(drafts.length, greaterThanOrEqualTo(2),
        reason: 'the check should have landed by now');

    // Back to the question, with the draft that was kept.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(question());
    await _settle(tester);
    expect(continueButton(tester).onPressed, isNull,
        reason: 'Sam was unticked, so nobody is chosen');

    await tester.pumpWidget(const SizedBox());
    // Let the timers that dropping drift's streams schedule run out.
    await tester.pump(const Duration(seconds: 1));
  });

  for (final row in [
    ('Tomorrow', DateTime(2026, 12, 18)),
    ('In three days', DateTime(2026, 12, 20)),
    ('Next week', DateTime(2026, 12, 21)),
  ]) {
    testWidgets('follow-up "${row.$1}" stores ${row.$2}', (tester) async {
      await mountAtWho(
        tester,
        at: GuidedQuestion.followUp,
        answers: const GuidedClarifyAnswers(
          outcome: 'Quote received',
          nextAction: 'Ask for a quote',
          who: GuidedWho.someoneElse,
          personTagIds: ['p1'],
        ),
      );
      expect(
        find.text('“Ask for a quote” comes back to you then.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(Key('guided_follow_up_${row.$1}')));
      await tester.pump();
      final state = await leave(tester);
      expect(state.current, GuidedQuestion.anythingToAdd);
      expect(state.answers.followUpDate, row.$2);
      expect(state.answers.followUpAnswered, isTrue);
    });
  }

  testWidgets('S13 "Pick a date" offers today, not yesterday', (tester) async {
    // Two in the morning, before the day's planning time: the planning day is
    // still yesterday, but the picker must offer today.
    await mountAtWho(
      tester,
      at: GuidedQuestion.followUp,
      answers: const GuidedClarifyAnswers(
        outcome: 'Quote received',
        nextAction: 'Ask for a quote',
        who: GuidedWho.someoneElse,
        personTagIds: ['p1'],
      ),
      now: DateTime(2026, 12, 17, 2),
    );
    await tester.tap(find.byKey(const Key('guided_follow_up_pick')));
    await tester.pumpAndSettle();
    final dialog =
        tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(dialog.firstDate, DateTime(2026, 12, 17));
    expect(dialog.lastDate, DateTime(2027, 12, 17));
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .toList();
    expect(find.text('Select date'), findsOneWidget,
        reason: 'dialog texts: $texts');
  });

  testWidgets('S13 "Pick a date" counts from the day the picker opens', (
    tester,
  ) async {
    // The screen is built late on 17 December and the picker is opened after
    // midnight: the bounds start on 18 December, not on the day the screen was
    // built.
    var now = DateTime(2026, 12, 17, 23);
    await mountAtWho(
      tester,
      at: GuidedQuestion.followUp,
      answers: const GuidedClarifyAnswers(
        outcome: 'Quote received',
        nextAction: 'Ask for a quote',
        who: GuidedWho.someoneElse,
        personTagIds: ['p1'],
      ),
      clock: () => now,
    );
    now = DateTime(2026, 12, 18, 0, 30);
    await tester.tap(find.byKey(const Key('guided_follow_up_pick')));
    await tester.pumpAndSettle();
    final dialog =
        tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(dialog.firstDate, DateTime(2026, 12, 18));
    expect(dialog.lastDate, DateTime(2027, 12, 18));
  });

  testWidgets("Don't remind me answers with no date", (tester) async {
    await mountAtWho(
      tester,
      at: GuidedQuestion.followUp,
      answers: const GuidedClarifyAnswers(
        outcome: 'Quote received',
        who: GuidedWho.someoneElse,
        personTagIds: ['p1'],
      ),
    );
    await tester.tap(find.byKey(const Key('guided_follow_up_none')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.answers.followUpDate, isNull);
    expect(state.answers.followUpAnswered, isTrue);
  });
}
