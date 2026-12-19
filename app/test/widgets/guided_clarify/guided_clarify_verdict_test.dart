/// Every guided route ends in the write the clarify card makes: each test
/// files one Capture through the guided verdict and a twin Capture through the
/// card's own assembly and service call, then compares the stored rows.
library;

import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/place_area.dart';
import 'package:jeeves/models/place_choice.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_verdict.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';

const _userId = 'test-user';

void main() {
  late GtdDatabase db;
  late ClarificationService service;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    service = DaoClarificationService(db);
  });
  tearDown(() => db.close());

  Future<Capture> insertCapture(String id) async {
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: const Value('buy insurance'),
        notes: const Value('from the broker'),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    return (await db.captureDao.getCapture(id))!;
  }

  /// Rows written for one Capture/Outcome pair, with ids and timestamps made
  /// comparable between the twins.
  Future<String> snapshot(String captureId, String outcomeId) async {
    String norm(String s) =>
        s.replaceAll(captureId, 'CAPTURE').replaceAll(outcomeId, 'OUTCOME');
    Object? scrub(Object? v) => switch (v) {
      Map() => {
        for (final e in v.entries)
          if (e.key != 'id' || v['todoId'] == null && v['outcomeId'] == null)
            e.key:
                (e.key as String).endsWith('At') ||
                    // A pin mints a fresh Place row, so only its presence
                    // is comparable; a named Place keeps its own id.
                    (e.key == 'placeId' && e.value != 'place1')
                ? e.value != null
                : scrub(e.value),
      },
      List() => [for (final x in v) scrub(x)],
      String() => norm(v),
      _ => v,
    };
    final out = <String, Object?>{
      'todos': [
        for (final r in await db.select(db.todos).get())
          if (r.id == outcomeId) r.toJson(),
      ],
      'actions': [
        for (final r in await db.select(db.actions).get())
          if (r.outcomeId == outcomeId) r.toJson(),
      ],
      'todoTags': [
        for (final r in await db.select(db.todoTags).get())
          if (r.todoId == outcomeId) r.toJson(),
      ],
      'captureOutcomes': [
        for (final r in await db.select(db.captureOutcomes).get())
          if (r.captureId == captureId) r.toJson(),
      ],
      'capture': (await db.captureDao.getCapture(captureId))!.toJson(),
    };
    return jsonEncode(scrub(out));
  }

  /// Files via the guided verdict on 'cA' and via the card's call on 'cB'.
  Future<void> expectSameAsCard(
    GuidedClarifyState state, {
    required RoutingKind to,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    SublistChoice? sublist,
  }) async {
    final captureA = await insertCapture('cA');
    final captureB = await insertCapture('cB');
    final verdict = fileOutcomeVerdict(state, captureA, const []);
    final landed = await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'cA',
      verdict: verdict,
    );
    expect(landed, isTrue);
    expect(verdict.to, to);

    // The card's own call, from the same field state.
    final a = state.answers;
    final isMe = a.who == GuidedWho.me;
    final draft = ClarifyDraft.assemble(
      title: a.outcome,
      notes: a.notes ?? captureB.notes ?? '',
      dueDate: a.dueDate,
      priority: a.priority,
      hintTags: const [],
      draftTagIds: a.folderAndLabelIds,
      // Expected values come from the answers, never from the verdict under
      // test: a verdict that drops one would otherwise drop it from both.
      // Only the Me branch asks these; answers left by Someone else's
      // abandoned branch are not part of the card's call.
      energyLevel: isMe ? a.energyLevel : null,
      timeEstimateMinutes: isMe ? a.estimateMinutes : null,
      place: isMe ? a.place : null,
      time: !isMe
          ? null
          : a.time ??
                (a.deferDate == null
                    ? null
                    : OneTimeDraft(
                        TimeContext.create(fromDate: a.deferDate!)!,
                      )),
    );
    await service.clarifyCaptureToOutcome(
      'cB',
      to: to,
      userId: _userId,
      title: draft.title,
      notes: draft.notes,
      dueDate: draft.dueDate,
      priority: draft.priority,
      action: draft.withActionPhrase(a.nextAction.trim()),
      personTagIds: personTagIds,
      followUp: followUp,
      tagIds: draft.tagIds,
      sublist: sublist,
    );

    final outcomeA = (await db.captureDao.outcomeIdsForCapture('cA')).single;
    final outcomeB = (await db.captureDao.outcomeIdsForCapture('cB')).single;
    expect(await snapshot('cA', outcomeA), await snapshot('cB', outcomeB));
    // ADR-0023: the Capture's own text is untouched.
    final stored = (await db.captureDao.getCapture('cA'))!;
    expect(stored.title, 'buy insurance');
    expect(stored.notes, 'from the broker');
    expect(stored.clarifiedAt, isNotNull);
  }

  GuidedClarifyState me(GuidedClarifyAnswers answers) => GuidedClarifyState(
    answers: answers,
    visited: const [GuidedQuestion.anythingToAdd],
  );

  const base = GuidedClarifyAnswers(
    outcome: 'Car insurance renewed',
    nextAction: 'Call the broker',
    who: GuidedWho.me,
  );

  test('It\'s not worth keeping discards and creates nothing', () async {
    await insertCapture('cA');
    final landed = await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'cA',
      verdict: const DiscardCapture(),
    );
    expect(landed, isTrue);
    final capture = (await db.captureDao.getCapture('cA'))!;
    expect(capture.clarifiedAt, isNotNull);
    expect(await db.select(db.todos).get(), isEmpty);
  });

  test('a vanished Capture reports not landed', () async {
    final landed = await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'gone',
      verdict: const DiscardCapture(),
    );
    expect(landed, isFalse);
  });

  test('It\'s already done files the Capture\'s own words to Done', () async {
    final captureA = await insertCapture('cA');
    final captureB = await insertCapture('cB');
    final verdict = alreadyDoneVerdict(captureA, const []);
    await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'cA',
      verdict: verdict,
    );
    final cardDraft = ClarifyDraft.assemble(
      title: captureB.title,
      notes: captureB.notes ?? '',
      dueDate: null,
      priority: null,
      hintTags: const [],
      draftTagIds: null,
      energyLevel: null,
      timeEstimateMinutes: null,
      place: null,
      time: null,
    );
    await service.clarifyCaptureToOutcome(
      'cB',
      to: RoutingKind.done,
      userId: _userId,
      title: cardDraft.title,
      notes: cardDraft.notes,
      action: cardDraft.action,
      tagIds: cardDraft.tagIds,
    );
    final a = (await db.captureDao.outcomeIdsForCapture('cA')).single;
    final b = (await db.captureDao.outcomeIdsForCapture('cB')).single;
    expect(await snapshot('cA', a), await snapshot('cB', b));
    final outcome = (await db.todoDao.getTodo(a))!;
    expect(outcome.title, 'buy insurance');
  });

  test('Me → Yes → Next', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.now,
          estimateMinutes: 30,
          energyLevel: 'low',
        ),
      ),
      to: RoutingKind.nextAction,
    );
  });

  test('Me → Yes with no next action mirrors the outcome', () async {
    await expectSameAsCard(
      me(base.copyWith(nextAction: '', when: GuidedWhen.now)),
      to: RoutingKind.nextAction,
    );
  });

  test('Me → later → a date gates the Action from that date', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.later,
          deferDate: DateTime(2026, 12, 21),
        ),
      ),
      to: RoutingKind.nextAction,
    );
    final action = await db.actionDao.getCurrentAction(
      (await db.captureDao.outcomeIdsForCapture('cA')).single,
    );
    expect(action, isNotNull);
    // The selected defer date itself reaches the Action's time context.
    expect(action!.timeContext, contains('2026-12-21'));
  });

  test('Me → later → Someday files to Someday/Maybe', () async {
    await expectSameAsCard(
      me(base.copyWith(when: GuidedWhen.later, someday: true)),
      to: RoutingKind.maybe,
    );
  });

  test('Me → later → Someday into a Sublist links it', () async {
    await db.tagDao.upsertTag(
      const TagsCompanion(
        id: Value('sub1'),
        name: Value('Books'),
        type: Value('sublist'),
        userId: Value(_userId),
      ),
    );
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.later,
          someday: true,
          sublist: const SublistChoice.sublist('sub1'),
        ),
      ),
      to: RoutingKind.maybe,
      sublist: const SublistChoice.sublist('sub1'),
    );
    final outcome = (await db.captureDao.outcomeIdsForCapture('cA')).single;
    expect((await db.tagDao.sublistOfOutcomes({outcome}))[outcome], 'sub1');
  });

  test('Me → certain time with a named window', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.certainTime,
          time: const TimeWindowDraft('win1'),
        ),
      ),
      to: RoutingKind.nextAction,
    );
  });

  test('Me → certain time with a one-time time', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.certainTime,
          time: OneTimeDraft(
            TimeContext.create(fromDate: DateTime(2026, 12, 24))!,
          ),
        ),
      ),
      to: RoutingKind.nextAction,
    );
  });

  test('Me → somewhere else with a named Place', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.elsewhere,
          place: const NamedPlaceDraft('place1', 'Office'),
        ),
      ),
      to: RoutingKind.nextAction,
    );
  });

  test('Me → somewhere else with a pin', () async {
    await expectSameAsCard(
      me(
        base.copyWith(
          when: GuidedWhen.elsewhere,
          place: PinDraft(
            area: PlaceArea.create(
              latitudeDegrees: 52.5,
              longitudeDegrees: 13.4,
              radiusMeters: 150,
            )!,
            name: 'Broker',
          ),
        ),
      ),
      to: RoutingKind.nextAction,
    );
  });

  test('an abandoned branch\'s answers are ignored', () async {
    final capture = await insertCapture('cA');
    final state = me(
      base.copyWith(
        when: GuidedWhen.now,
        time: const TimeWindowDraft('stale'),
        place: const NamedPlaceDraft('stale', 'Stale'),
        deferDate: DateTime(2026, 12, 30),
      ),
    );
    final verdict = fileOutcomeVerdict(state, capture, const []);
    expect(verdict.draft.action?.time, isNull);
    expect(verdict.draft.action?.place, isNull);
  });

  test('Someone else with a follow-up', () async {
    final state = GuidedClarifyState(
      answers: GuidedClarifyAnswers(
        outcome: 'Car insurance renewed',
        nextAction: 'Ask for a quote',
        who: GuidedWho.someoneElse,
        personTagIds: const ['p1'],
        followUpAnswered: true,
        followUpDate: DateTime(2026, 12, 20),
        estimateMinutes: 30,
      ),
      visited: const [GuidedQuestion.anythingToAdd],
    );
    await db.tagDao.upsertTag(
      const TagsCompanion(
        id: Value('p1'),
        name: Value('Sam'),
        type: Value('person'),
        userId: Value(_userId),
      ),
    );
    await expectSameAsCard(
      state,
      to: RoutingKind.waitingFor,
      personTagIds: {'p1'},
      followUp: FollowUpChange.set(DateTime(2026, 12, 20)),
    );
    final capture = (await db.captureDao.getCapture('cA'))!;
    final verdict = fileOutcomeVerdict(state, capture, const []);
    // Someone else never carries S9's estimate.
    expect(verdict.draft.action?.timeEstimateMinutes, isNull);
  });

  test('Someone else with "Don\'t remind me"', () async {
    final capture = await insertCapture('cA');
    final state = GuidedClarifyState(
      answers: const GuidedClarifyAnswers(
        outcome: 'Quote received',
        who: GuidedWho.someoneElse,
        personTagIds: ['p1'],
        followUpAnswered: true,
      ),
      visited: const [GuidedQuestion.anythingToAdd],
    );
    final verdict = fileOutcomeVerdict(state, capture, const []);
    expect(verdict.followUp?.isRemoval, isTrue);
    expect(verdict.to, RoutingKind.waitingFor);
  });

  test('the two-minute Done files the named Outcome, with its effort',
      () async {
    final capture = await insertCapture('cA');
    final state = GuidedClarifyState(
      answers: const GuidedClarifyAnswers(
        outcome: 'Car insurance renewed',
        nextAction: 'Call the broker',
        who: GuidedWho.me,
        when: GuidedWhen.now,
        estimateMinutes: 2,
        energyLevel: 'low',
      ),
      visited: const [GuidedQuestion.twoMinuteTimer],
    );
    final verdict = twoMinuteDoneVerdict(state, capture, const []);
    expect(verdict.to, RoutingKind.done);

    final landed = await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'cA',
      verdict: verdict,
    );
    expect(landed, isTrue);

    final outcomeId = (await db.captureDao.outcomeIdsForCapture('cA')).single;
    final outcome = (await db.todoDao.getTodo(outcomeId))!;
    expect(outcome.title, 'Car insurance renewed');
    expect(outcome.doneAt, isNotNull);
    expect(outcome.timeEstimate, 2);
    expect(outcome.energyLevel, 'low');
    expect(outcome.priority, isNull, reason: 'S14 was never visited');
    expect(outcome.dueDate, isNull, reason: 'S14 was never visited');

    // ADR-0023: the Capture's own text is untouched.
    final stored = (await db.captureDao.getCapture('cA'))!;
    expect(stored.title, 'buy insurance');
    expect(stored.notes, 'from the broker');
    expect(stored.clarifiedAt, isNotNull);
  });

  test('the two-minute Done keeps what S14 was asked for', () async {
    final capture = await insertCapture('cA');
    // The user went to S14 first, set a priority and a due date, then went
    // back to the offer and finished the timer.
    final state = GuidedClarifyState(
      answers: const GuidedClarifyAnswers(
        outcome: 'Car insurance renewed',
        nextAction: 'Call the broker',
        who: GuidedWho.me,
        when: GuidedWhen.now,
        estimateMinutes: 2,
        energyLevel: 'low',
        priority: OutcomePriority.high,
      ).copyWith(dueDate: DateTime.utc(2026, 12, 21)),
      visited: const [
        GuidedQuestion.somethingToDo,
        GuidedQuestion.outcome,
        GuidedQuestion.who,
        GuidedQuestion.rightNow,
        GuidedQuestion.estimates,
        GuidedQuestion.twoMinuteOffer,
        GuidedQuestion.anythingToAdd,
        GuidedQuestion.twoMinuteTimer,
      ],
    );
    final verdict = twoMinuteDoneVerdict(state, capture, const []);
    final landed = await commitGuidedVerdict(
      service,
      userId: _userId,
      captureId: 'cA',
      verdict: verdict,
    );
    expect(landed, isTrue);

    final outcomeId = (await db.captureDao.outcomeIdsForCapture('cA')).single;
    final outcome = (await db.todoDao.getTodo(outcomeId))!;
    expect(outcome.priority, OutcomePriority.high.storedRank);
    expect(outcome.dueDate, DateTime.utc(2026, 12, 21));
  });
}
