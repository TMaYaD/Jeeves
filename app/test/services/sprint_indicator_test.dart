import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/services/sprint_indicator.dart';

SprintTimerState _left(SprintPhase phase, Duration remaining,
        {String? title = 'Write the report'}) =>
    SprintTimerState(
        phase: phase, remaining: remaining, activeTaskTitle: title);

SprintTimerState _over(SprintPhase phase, Duration overtime,
        {String? title = 'Write the report'}) =>
    SprintTimerState(
        phase: phase,
        remaining: Duration.zero,
        overtime: overtime,
        activeTaskTitle: title);

void main() {
  test('an idle timer has no indicator', () {
    expect(sprintIndicatorFor(const SprintTimerState()), isNull);
  });

  for (final (name, isBreak, running, overtime) in [
    ('Sprint', false, SprintPhase.focus, SprintPhase.focusOvertime),
    ('Break', true, SprintPhase.break_, SprintPhase.breakOvertime),
  ]) {
    test('time left in a $name rounds up to whole minutes', () {
      for (final (remaining, minutes) in [
        (const Duration(minutes: 20), 20),
        (const Duration(minutes: 19, seconds: 59), 20),
        (const Duration(minutes: 1, milliseconds: 500), 2),
        (const Duration(seconds: 1), 1),
        (const Duration(milliseconds: 500), 1),
      ]) {
        final indicator = sprintIndicatorFor(_left(running, remaining))!;

        expect(indicator.isBreak, isBreak);
        expect(indicator.isOvertime, isFalse);
        expect(indicator.minutes, minutes);
        expect(indicator.shortText, '$minutes min');
        expect(indicator.summary,
            '$name: $minutes min left · Write the report');
      }
    });

    test('time over in a $name rounds down to whole minutes', () {
      for (final (over, minutes, summary) in [
        (Duration.zero, 0, '$name: time is up'),
        (const Duration(seconds: 59), 0, '$name: time is up'),
        (const Duration(minutes: 3, seconds: 10), 3, '$name: 3 min over'),
      ]) {
        final indicator = sprintIndicatorFor(_over(overtime, over))!;

        expect(indicator.isBreak, isBreak);
        expect(indicator.isOvertime, isTrue);
        expect(indicator.minutes, minutes);
        expect(indicator.shortText, '+$minutes min');
        expect(indicator.summary, '$summary · Write the report');
      }
    });
  }

  test('two states in the same minute are equal', () {
    final one = sprintIndicatorFor(
        _left(SprintPhase.focus, const Duration(minutes: 11, seconds: 59)));
    final other = sprintIndicatorFor(
        _left(SprintPhase.focus, const Duration(minutes: 11, seconds: 1)));
    final later = sprintIndicatorFor(
        _left(SprintPhase.focus, const Duration(minutes: 11)));

    expect(one, other);
    expect(one.hashCode, other.hashCode);
    expect(one, isNot(later));
  });

  test('with no title the summary names only the time', () {
    final indicator = sprintIndicatorFor(_left(
        SprintPhase.focus, const Duration(minutes: 12),
        title: null))!;

    expect(indicator.summary, 'Sprint: 12 min left');
  });

  test('a long title is cut to 60 characters, whole ones', () {
    final indicator = sprintIndicatorFor(_left(
        SprintPhase.focus, const Duration(minutes: 12),
        title: '${'a' * 59}👩‍👩‍👧 and more'))!;

    expect(indicator.summary,
        'Sprint: 12 min left · ${'a' * 59}👩‍👩‍👧…');
  });
}
