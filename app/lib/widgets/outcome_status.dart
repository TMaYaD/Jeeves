/// The one function that names an Outcome's status.
///
/// Search results and Task detail's status pill both answer the same question —
/// which list is this Outcome on? — so they read one answer instead of each
/// re-deriving it and drifting apart.
library;

import '../database/gtd_database.dart';
import '../models/routing_kind.dart';
import 'routing_destination_style.dart';

/// The status an Outcome carries: the list it is on.
RoutingKind outcomeStatusOf(Todo todo, Iterable<Tag> tags) {
  // Trash is checked before Completion: a completed-then-trashed Outcome
  // surfaces in Trash only — the discard stance wins over the historical
  // Completion fact (CONTEXT.md § Done / Trash).
  if (todo.intent == 'trash') return RoutingKind.trash;
  if (todo.doneAt != null) return RoutingKind.done;
  if (todo.intent == 'maybe') return RoutingKind.maybe;
  if (tags.any((tag) => tag.type == 'person')) return RoutingKind.waitingFor;
  return RoutingKind.nextAction;
}

/// How that status looks: the destination's icon and colour, under the name of
/// the list the Outcome is on.
RoutingDestinationStyle outcomeStatusStyle(Todo todo, Iterable<Tag> tags) {
  final kind = outcomeStatusOf(todo, tags);
  final style = kind.destinationStyle;
  // "Next Action" is the name of the choice; "Next" is the name of the list.
  if (kind != RoutingKind.nextAction) return style;
  return RoutingDestinationStyle(
    label: 'Next',
    icon: style.icon,
    color: style.color,
  );
}
