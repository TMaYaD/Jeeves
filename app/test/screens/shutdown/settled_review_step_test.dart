/// Widget tests for the Evening Shutdown summary step (#694).
///
/// The step's job is to show *everything the user resolved today*, grouped by
/// how it was resolved — so the disposition step that follows only has to ask
/// about genuinely open work. Both providers are overridden with
/// `Stream.value(...)`, the documented shape for a StreamProvider backed by a
/// live Drift watch (docs/TESTING.md § Frontend).
library;

import 'package:flutter/material.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart'
    show activeSessionAddedDuringExecutionTaskIdsProvider;
import 'package:jeeves/screens/shutdown/steps/settled_review_step.dart';
import 'package:jeeves/widgets/priority_label.dart';

import '../../test_helpers.dart';

Todo _todo(String id, String title, {int? priority}) => Todo(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      intent: 'next',
      priority: priority,
      userId: 'local',
    );

/// The step under test. [notOpen] stands in for the rule that decides which
/// of the "more work later" Outcomes are left out of the next plan; it is
/// empty by default, so every one of them carries over.
///
/// [dispositions] and [moreWorkVerdictOutcomeIds] stand in for what the user
/// chose in the ritual: a Disposition they tapped is theirs, and a held "more
/// work later" verdict is still subject to the rule.
Widget _step(
  Map<SessionSettlement, List<Todo>> groups, {
  AsyncValue<Set<String>>? notOpen,
  Map<String, String> dispositions = const {},
  Set<String> moreWorkVerdictOutcomeIds = const {},
}) =>
    ProviderScope(
      overrides: [
        sessionSettlementGroupsProvider.overrideWith(
          (_) => Stream.value(groups),
        ),
        loggedMinutesByOutcomeProvider.overrideWith(
          (_) => Stream.value(const <String, int>{}),
        ),
        activeSessionAddedDuringExecutionTaskIdsProvider.overrideWith(
          (_) => Stream.value(const <String>{}),
        ),
        rolloverTimeNotOpenOutcomeIdsProvider.overrideWith(
          (ref) => notOpen ?? const AsyncData(<String>{}),
        ),
        if (dispositions.isNotEmpty || moreWorkVerdictOutcomeIds.isNotEmpty)
          eveningShutdownProvider.overrideWith(
            () => _RitualState(dispositions, moreWorkVerdictOutcomeIds),
          ),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SettledReviewStep()),
      ),
    );

/// The ritual's state with what the user chose in it.
class _RitualState extends EveningShutdownNotifier {
  _RitualState(this.dispositions, this.moreWorkVerdictOutcomeIds);

  final Map<String, String> dispositions;
  final Set<String> moreWorkVerdictOutcomeIds;

  @override
  EveningShutdownState build() => EveningShutdownState(
        dispositions: dispositions,
        moreWorkVerdictOutcomeIds: moreWorkVerdictOutcomeIds,
      );
}

void main() {
  setUpAll(configureSqliteForTests);

  testWidgets('renders one heading per non-empty group, in render order',
      (tester) async {
    await tester.pumpWidget(_step({
      SessionSettlement.done: [_todo('d', 'Shipped it', priority: 1)],
      SessionSettlement.next: [_todo('n', 'Half-drafted it')],
      SessionSettlement.waitingFor: [_todo('w', 'Asked Trixy')],
      SessionSettlement.someday: [_todo('s', 'Parked it')],
    }));
    await tester.pump();

    for (final title in [
      'Shipped it',
      'Half-drafted it',
      'Asked Trixy',
      'Parked it',
    ]) {
      expect(find.text(title), findsOneWidget);
    }

    expect(find.byType(OutcomeRow), findsNWidgets(4));
    expect(find.byType(PriorityLabel), findsOneWidget);
    // Every group is headed, and the headings run in the declared order.
    final headings = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .where((s) => s.contains('(1)'))
        .toList();
    expect(headings, hasLength(4));
    expect(
      headings.indexWhere((h) => h.startsWith('COMPLETED')) <
          headings.indexWhere((h) => h.startsWith('MORE WORK')),
      isTrue,
    );
    expect(
      headings.indexWhere((h) => h.startsWith('MORE WORK')) <
          headings.indexWhere((h) => h.startsWith('WAITING')),
      isTrue,
    );
    expect(
      headings.indexWhere((h) => h.startsWith('WAITING')) <
          headings.indexWhere((h) => h.startsWith('DEFERRED')),
      isTrue,
    );
  });

  testWidgets('omits empty groups (#694 AC6)', (tester) async {
    await tester.pumpWidget(_step({
      SessionSettlement.next: [_todo('n', 'Half-drafted it')],
    }));
    await tester.pump();

    expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
    expect(find.textContaining('COMPLETED TODAY'), findsNothing);
    expect(find.textContaining('WAITING ON SOMEONE'), findsNothing);
    expect(find.textContaining('DEFERRED TO SOMEDAY'), findsNothing);
  });

  testWidgets(
      'the re-planned group tells the user it carries over — that is what '
      'makes its Disposition implicit rather than silent', (tester) async {
    await tester.pumpWidget(_step({
      SessionSettlement.done: [_todo('d', 'Shipped it')],
      SessionSettlement.next: [_todo('n', 'Half-drafted it')],
    }));
    await tester.pump();

    expect(find.textContaining('carry over'), findsOneWidget);
  });

  testWidgets('the other groups make no carry-over claim', (tester) async {
    await tester.pumpWidget(_step({
      SessionSettlement.done: [_todo('d', 'Shipped it')],
      SessionSettlement.waitingFor: [_todo('w', 'Asked Trixy')],
      SessionSettlement.someday: [_todo('s', 'Parked it')],
    }));
    await tester.pump();

    expect(find.textContaining('carry over'), findsNothing);
  });

  testWidgets('the empty state shows when nothing settled', (tester) async {
    await tester.pumpWidget(_step(const {}));
    await tester.pump();

    expect(find.textContaining('Nothing resolved yet today'), findsOneWidget);
  });

  testWidgets(
      'the Settled count spans every group; Done counts Completion only',
      (tester) async {
    await tester.pumpWidget(_step({
      SessionSettlement.done: [_todo('d', 'Shipped it')],
      SessionSettlement.next: [
        _todo('n1', 'Half-drafted it'),
        _todo('n2', 'Started the other'),
      ],
    }));
    await tester.pump();

    expect(find.text('SETTLED'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('DONE'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });
  testWidgets('the "more work later" group splits by what happens to the '
      'work, each part with its own note (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [
            _todo('n1', 'Half-drafted it'),
            _todo('n2', 'Waiting for Thursday'),
          ],
        },
        notOpen: const AsyncData(<String>{'n2'}),
      ),
    );
    await tester.pump();

    expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('carry over to your next session'),
        findsOneWidget);
    expect(find.textContaining('left out of your next plan'), findsOneWidget);
    // Each Outcome is under the heading it belongs to.
    expect(find.text('Half-drafted it'), findsOneWidget);
    expect(find.text('Waiting for Thursday'), findsOneWidget);
  });

  testWidgets('only the second half present makes no carry-over claim (#1234)',
      (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n2', 'Waiting for Thursday')],
        },
        notOpen: const AsyncData(<String>{'n2'}),
      ),
    );
    await tester.pump();

    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('MORE WORK LATER'), findsNothing);
    expect(find.textContaining('carry over'), findsNothing);
  });

  testWidgets('the step waits for the rule rather than guessing (#1234)',
      (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n1', 'Half-drafted it')],
        },
        notOpen: const AsyncLoading(),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('carry over'), findsNothing);
    expect(find.text('Half-drafted it'), findsNothing);
  });

  testWidgets('a day with no "more work later" group does not wait for the '
      'rule (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.done: [_todo('d', 'Shipped it')],
        },
        notOpen: const AsyncLoading(),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Shipped it'), findsOneWidget);
  });

  testWidgets('a Disposition the user tapped carries over even when the time '
      'rule says otherwise (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [
            _todo('n1', 'Half-drafted it'),
            _todo('n2', 'Waiting for Thursday'),
          ],
        },
        notOpen: const AsyncData(<String>{'n2'}),
        dispositions: const {'n2': 'rollover'},
      ),
    );
    await tester.pump();

    // The user tapped Roll Over, and Close Day keeps it: the summary has to
    // describe it as carrying over, not as left out of the next plan.
    expect(find.textContaining('MORE WORK LATER'), findsOneWidget);
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);
    expect(find.textContaining('carry over to your next session'),
        findsOneWidget);
  });

  testWidgets('a held "more work later" verdict is still subject to the time '
      'rule (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n2', 'Waiting for Thursday')],
        },
        notOpen: const AsyncData(<String>{'n2'}),
        dispositions: const {'n2': 'rollover'},
        moreWorkVerdictOutcomeIds: const {'n2'},
      ),
    );
    await tester.pump();

    // A verdict given during the day holds a rollover; the rule decides it.
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('MORE WORK LATER'), findsNothing);
  });

  testWidgets('an Outcome the user sent to Someday/Maybe is not described by '
      'its time (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n1', 'Parked it myself')],
        },
        notOpen: const AsyncData(<String>{'n1'}),
        dispositions: const {'n1': 'maybe'},
      ),
    );
    await tester.pump();

    // The user chose Someday/Maybe: Close Day moves the Outcome there, so the
    // summary cannot say it stays on Next.
    expect(find.textContaining('NOT CARRIED OVER'), findsOneWidget);
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);
    expect(find.textContaining('stay on Next'), findsNothing);
    expect(find.text('Parked it myself'), findsOneWidget);
  });

  testWidgets('an Outcome the user left on Next is not described by its time '
      'either (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n1', 'Left it on Next')],
        },
        notOpen: const AsyncData(<String>{}),
        dispositions: const {'n1': 'leave'},
      ),
    );
    await tester.pump();

    // The user left it on Next themselves; no time held it back.
    expect(find.textContaining('NOT CARRIED OVER'), findsOneWidget);
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsNothing);
    expect(find.textContaining('These carry over to your next session'),
        findsNothing);
  });

  testWidgets('an Outcome whose time holds it back stays in the time half, '
      'whoever chose its Disposition (#1234)', (tester) async {
    await tester.pumpWidget(
      _step(
        {
          SessionSettlement.next: [_todo('n1', 'Waiting for Thursday')],
        },
        notOpen: const AsyncData(<String>{'n1'}),
        dispositions: const {'n1': 'leave'},
      ),
    );
    await tester.pump();

    // Its time does not open that day, so it stays on Next and is left out of
    // the next plan until it does — which is what the half says.
    expect(find.textContaining('MORE WORK WHEN ITS TIME OPENS'), findsOneWidget);
    expect(find.textContaining('NOT CARRIED OVER'), findsNothing);
  });
}
