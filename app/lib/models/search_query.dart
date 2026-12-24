import 'outcome_filter.dart';

/// Parameters for a universal search across all GTD tasks and attributes.
class SearchQuery {
  const SearchQuery({
    this.text = '',
    this.outcomeFilter = OutcomeFilter.none,
    this.dueDateBefore,
    this.dueDateAfter,
    this.includeDone = false,
  });

  /// Free-text substring search across title, notes, and tag names.
  final String text;

  /// The filter sidebar's Labels, energy levels and time-estimate ceiling, as
  /// the single value every filtered list takes. Labels are AND — an Outcome
  /// has to carry every selected one — and Captures are excluded: a Capture
  /// has no Labels, only tag hints.
  final OutcomeFilter outcomeFilter;

  final DateTime? dueDateBefore;
  final DateTime? dueDateAfter;

  /// When true, done tasks are included in results; otherwise excluded.
  final bool includeDone;

  bool get isEmpty =>
      text.trim().isEmpty &&
      !outcomeFilter.isActive &&
      dueDateBefore == null &&
      dueDateAfter == null &&
      !includeDone;

  SearchQuery copyWith({
    String? text,
    OutcomeFilter? outcomeFilter,
    DateTime? dueDateBefore,
    bool clearDueDateBefore = false,
    DateTime? dueDateAfter,
    bool clearDueDateAfter = false,
    bool? includeDone,
  }) =>
      SearchQuery(
        text: text ?? this.text,
        outcomeFilter: outcomeFilter ?? this.outcomeFilter,
        dueDateBefore: clearDueDateBefore
            ? null
            : (dueDateBefore ?? this.dueDateBefore),
        dueDateAfter: clearDueDateAfter
            ? null
            : (dueDateAfter ?? this.dueDateAfter),
        includeDone: includeDone ?? this.includeDone,
      );
}

/// Synced-preferences key for the recent-searches list (an ordered, capped JSON
/// list of strings, most recent first).
const kRecentSearchesPrefKey = 'jeeves_recent_searches';
