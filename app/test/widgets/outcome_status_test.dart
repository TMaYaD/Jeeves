/// The one function that names an Outcome's status (#1514).
///
/// Search and Task detail's status pill both answer the same question — which
/// list is this Outcome on? — so the two cannot drift into disagreeing.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/widgets/outcome_status.dart';
import 'package:jeeves/widgets/routing_destination_style.dart';

Todo _todo({String intent = 'next', bool done = false}) => Todo(
      id: 'o1',
      title: 'Renew passport',
      notes: null,
      // The column stores the instant as text; any non-null value reads Done.
      doneAt: done ? '2024-02-01T00:00:00.000Z' : null,
      priority: 2,
      dueDate: null,
      createdAt: DateTime(2024, 1, 1),
      updatedAt: null,
      intent: intent,
      timeEstimate: null,
      energyLevel: null,
      captureSource: 'manual',
      locationId: null,
      userId: 'local',
    );

const _person = Tag(id: 'p1', name: 'Alice', type: 'person', userId: 'local');
const _context = Tag(id: 'c1', name: 'errands', type: 'context', userId: 'local');

void main() {
  group('outcomeStatusOf / outcomeStatusStyle', () {
    final cases = <({
      String description,
      Todo todo,
      List<Tag> tags,
      RoutingKind kind,
      String label,
    })>[
      (
        description: 'a Next Outcome with no person tag',
        todo: _todo(),
        tags: const [],
        kind: RoutingKind.nextAction,
        label: 'Next',
      ),
      (
        description: 'a Next Outcome waiting on a person',
        todo: _todo(),
        tags: const [_person],
        kind: RoutingKind.waitingFor,
        label: 'Waiting For',
      ),
      (
        description: 'a Someday Outcome with no person tag',
        todo: _todo(intent: 'maybe'),
        tags: const [],
        kind: RoutingKind.maybe,
        label: 'Someday',
      ),
      (
        // The bug this function fixes: a person tag used to read "Waiting"
        // even when the Outcome sits on Someday.
        description: 'a Someday Outcome waiting on a person',
        todo: _todo(intent: 'maybe'),
        tags: const [_person],
        kind: RoutingKind.maybe,
        label: 'Someday',
      ),
      (
        description: 'a completed Outcome waiting on a person',
        todo: _todo(done: true),
        tags: const [_person],
        kind: RoutingKind.done,
        label: 'Done',
      ),
      (
        description: 'a completed Someday Outcome',
        todo: _todo(intent: 'maybe', done: true),
        tags: const [],
        kind: RoutingKind.done,
        label: 'Done',
      ),
      (
        description: 'a trashed Outcome waiting on a person',
        todo: _todo(intent: 'trash'),
        tags: const [_person],
        kind: RoutingKind.trash,
        label: 'Trash',
      ),
      (
        // Trash wins over Completion: a completed-then-trashed Outcome
        // surfaces in Trash only.
        description: 'a completed-then-trashed Outcome',
        todo: _todo(intent: 'trash', done: true),
        tags: const [],
        kind: RoutingKind.trash,
        label: 'Trash',
      ),
      (
        description: 'a Next Outcome whose only tag is a context tag',
        todo: _todo(),
        tags: const [_context],
        kind: RoutingKind.nextAction,
        label: 'Next',
      ),
    ];

    for (final testCase in cases) {
      test('${testCase.description} reads ${testCase.label}', () {
        expect(outcomeStatusOf(testCase.todo, testCase.tags), testCase.kind);
        expect(
          outcomeStatusStyle(testCase.todo, testCase.tags).label,
          testCase.label,
        );
      });
    }

    test('Next keeps the Next Action destination icon and colour', () {
      // "Next Action" is the name of the choice; "Next" is the name of the
      // list. The glyph and the colour stay the destination's own.
      final destination = RoutingKind.nextAction.destinationStyle;
      final style = outcomeStatusStyle(_todo(), const []);

      expect(style.label, 'Next');
      expect(style.icon, destination.icon);
      expect(style.color, destination.color);
    });

    test('every other status reads the destination table as it stands', () {
      for (final kind in RoutingKind.values) {
        if (kind == RoutingKind.nextAction) continue;
        final todo = switch (kind) {
          RoutingKind.maybe => _todo(intent: 'maybe'),
          RoutingKind.done => _todo(done: true),
          RoutingKind.trash => _todo(intent: 'trash'),
          _ => _todo(),
        };
        final tags =
            kind == RoutingKind.waitingFor ? const [_person] : const <Tag>[];

        final style = outcomeStatusStyle(todo, tags);
        final destination = kind.destinationStyle;

        expect(style.label, destination.label);
        expect(style.icon, destination.icon);
        expect(style.color, destination.color);
      }
    });
  });
}
