REVIEW REQUEST https://github.com/TMaYaD/Jeeves/pull/1315

**Head.** `614672ea19b913b63a5a2af05bea4db3316a71d7` on `fix/1140-arrival-habit-any-day`, pushed. One commit on top of the reviewed head `6e37f5e1e`:

`fix(habits): answer for no day before the day the facts were taken`

**The review points, one by one.**

1. *The rule gives a wrong answer for a day before the day the facts were taken* — fixed. `isHabitForDay` now answers "not for that day" when the day asked about is earlier than the day the facts were taken on (`app/lib/models/habit_for_day.dart`): the facts say nothing about an earlier day, and the Check-ins, Vacation days and pauses that covered it were taken off them. The arrival path asks for the phone's local calendar day, which can be a day earlier than the snapshot's day after travelling west across midnight or a clock set back, so this closes that case. The Habit notification never asks for an earlier day, so its answers are unchanged. New unit test in `app/test/models/habit_for_day_test.dart`: "a Habit is for no day before the day the facts were taken".

2. *The round trip of a measurable per-week Habit, a pause span and a future Vacation day* — added. `app/test/services/arrival_snapshot_test.dart` now has "carries a measurable Habit, a pause span and a Vacation day through a round trip": it writes a 3-per-week Habit with preferred days, a unit and a target, a pause span, a Check-in day and a Vacation day into the encoded snapshot, reads it back, and holds every part (`timesPerPeriod`, `preferredDays`, `unitLabel`, `dailyTargetAmount`, `periodCountToday`, `inactiveSpans`, `checkInDayKeys`, `vacationDayKeys`) and that the rule gives the same answer on the sixty days that follow.

3. *A Habit whose commitment has a bad `chosenOn` is skipped while its sibling stays* — added. The existing "skips a Habit whose rule cannot be read, and keeps its sibling" test now also carries a Habit whose commitment has `chosenOn: "the 2nd of November"`; that Habit is skipped and only the good one stays.

**Suggestions.**

- *`_readNullableDouble` accepts only a `double`* — taken. It now reads any number, so a whole-number target written as `30` by another writer is still a target. This was in the code this change adds, so it is fixed here rather than filed separately.
- *The import-pattern test matches only single-quoted URIs and the first URI of a directive, and walks the graph twice* — declined, with the reason: no such import exists on the arrival path today, and the guard's purpose is to fail if the arrival path ever reaches `lib/database/` or `package:drift`. Widening the pattern and merging the two walks is a change to the test itself, not to the rule; it is left for a change that has a reason to touch it. Say the word and I will do it as its own commit.

**Checks run** (on the builder, from this head):

- `flutter analyze` — clean.
- `flutter test test/models/habit_for_day_test.dart test/services/arrival_snapshot_test.dart test/models/habit_progress_vacation_test.dart` — 46 tests, all passed.
- `flutter test test/services/arrival_background_imports_test.dart test/integration/arrival_snapshot_test.dart test/integration/arrival_notification_journey_test.dart test/services/habit_notifications_test.dart` — 77 tests, all passed.

The full suite and the analyzer also run in CI on this head; that is still the test of record.

**Plan.** Unchanged: the accepted plan, revision `dc529f34-e437-480f-a5a5-ead92bc97674`. The old-snapshot window the CTO accepted still stands: a snapshot written before this change holds Habit entries with no rule, so until Jeeves is next opened on that device an arrival names only the Outcomes.

**Open feedback.** None that I know of; the two blocking points above are fixed and the two suggestions are answered.
