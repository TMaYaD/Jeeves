import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/place_choice.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/process_to_handlers.dart' show ProcessAction;

GuidedClarifyState _go(
  GuidedClarifyState s,
  GuidedQuestion next, [
  GuidedClarifyAnswers Function(GuidedClarifyAnswers)? update,
]) => s.answer(update?.call(s.answers) ?? s.answers, next: next);

void main() {
  test('starts on S1 and cannot go back', () {
    const s = GuidedClarifyState();
    expect(s.current, GuidedQuestion.somethingToDo);
    expect(s.canGoBack, isFalse);
    expect(s.back().current, GuidedQuestion.somethingToDo);
  });

  test('Back pops one question and keeps every answer', () {
    var s = const GuidedClarifyState();
    s = _go(
      s,
      GuidedQuestion.outcome,
      (a) => a.copyWith(outcome: 'Insurance renewed'),
    );
    s = _go(s, GuidedQuestion.who, (a) => a.copyWith(nextAction: 'Call'));
    s = _go(s, GuidedQuestion.rightNow, (a) => a.copyWith(who: GuidedWho.me));
    final back = s.back();
    expect(back.current, GuidedQuestion.who);
    expect(back.answers.outcome, 'Insurance renewed');
    expect(back.answers.nextAction, 'Call');
    expect(back.answers.who, GuidedWho.me);
    expect(back.back().back().current, GuidedQuestion.somethingToDo);
  });

  test('S5 choices lead to S9, S6, S7 and S8', () {
    expect(
      GuidedClarifyState.afterRightNow(GuidedWhen.now),
      GuidedQuestion.estimates,
    );
    expect(
      GuidedClarifyState.afterRightNow(GuidedWhen.later),
      GuidedQuestion.deferUntil,
    );
    expect(
      GuidedClarifyState.afterRightNow(GuidedWhen.certainTime),
      GuidedQuestion.time,
    );
    expect(
      GuidedClarifyState.afterRightNow(GuidedWhen.elsewhere),
      GuidedQuestion.place,
    );
  });

  test('S6 with a date goes to S9; Someday skips it to S14', () {
    final dated = GuidedClarifyState(
      answers: GuidedClarifyAnswers(deferDate: DateTime(2026, 12, 18)),
      visited: const [GuidedQuestion.deferUntil],
    );
    expect(dated.afterDefer, GuidedQuestion.estimates);
    expect(dated.destination, ProcessAction.next);

    const someday = GuidedClarifyState(
      answers: GuidedClarifyAnswers(someday: true),
      visited: [GuidedQuestion.deferUntil],
    );
    expect(someday.afterDefer, GuidedQuestion.anythingToAdd);
    expect(someday.destination, ProcessAction.someday);
  });

  test('S7 goes straight to S9 without the place link', () {
    const s = GuidedClarifyState(
      answers: GuidedClarifyAnswers(time: TimeWindowDraft('w1')),
      visited: [GuidedQuestion.time],
    );
    expect(s.afterTimeOrPlace, GuidedQuestion.estimates);
  });

  test('S7 with "also needs a place" asks the place first, then S9', () {
    var s = const GuidedClarifyState(
      answers: GuidedClarifyAnswers(
        time: TimeWindowDraft('w1'),
        alsoNeedsPlace: true,
      ),
      visited: [GuidedQuestion.time],
    );
    expect(s.afterTimeOrPlace, GuidedQuestion.place);
    s = _go(
      s,
      GuidedQuestion.place,
      (a) => a.copyWith(place: const NamedPlaceDraft('p1', 'Home')),
    );
    expect(s.afterTimeOrPlace, GuidedQuestion.estimates);
  });

  test('S8 with "also needs a time" asks the time first, then S9', () {
    var s = const GuidedClarifyState(
      answers: GuidedClarifyAnswers(
        place: NamedPlaceDraft('p1', 'Home'),
        alsoNeedsTime: true,
      ),
      visited: [GuidedQuestion.place],
    );
    expect(s.afterTimeOrPlace, GuidedQuestion.time);
    s = _go(
      s,
      GuidedQuestion.time,
      (a) => a.copyWith(time: const TimeWindowDraft('w1')),
    );
    expect(s.afterTimeOrPlace, GuidedQuestion.estimates);
  });

  test('Back from S9 after both links returns through each question', () {
    var s = const GuidedClarifyState();
    for (final q in [
      GuidedQuestion.outcome,
      GuidedQuestion.who,
      GuidedQuestion.rightNow,
      GuidedQuestion.time,
      GuidedQuestion.place,
      GuidedQuestion.estimates,
    ]) {
      s = _go(s, q);
    }
    expect(s.back().current, GuidedQuestion.place);
    expect(s.back().back().current, GuidedQuestion.time);
  });

  test(
    'destination: Waiting For for someone else, even after a stale Someday',
    () {
      const other = GuidedClarifyState(
        answers: GuidedClarifyAnswers(who: GuidedWho.someoneElse),
      );
      expect(other.destination, ProcessAction.waitingFor);
      const me = GuidedClarifyState(
        answers: GuidedClarifyAnswers(who: GuidedWho.me),
      );
      expect(me.destination, ProcessAction.next);
      const both = GuidedClarifyState(
        answers: GuidedClarifyAnswers(
          who: GuidedWho.someoneElse,
          someday: true,
        ),
      );
      expect(both.destination, ProcessAction.waitingFor);
    },
  );

  test('copyWith keeps omitted fields and clears explicit nulls', () {
    final a = GuidedClarifyAnswers(
      who: GuidedWho.me,
      deferDate: DateTime(2026, 12, 20),
    );
    expect(a.copyWith(outcome: 'x').who, GuidedWho.me);
    expect(a.copyWith(deferDate: null).deferDate, isNull);
    expect(a.copyWith(who: null).who, isNull);
    expect(a.copyWith().deferDate, DateTime(2026, 12, 20));
  });
}
