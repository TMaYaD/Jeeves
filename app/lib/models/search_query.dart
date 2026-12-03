/// Parameters for a universal search across all GTD tasks and attributes.
class SearchQuery {
  const SearchQuery({
    this.text = '',
    this.tagIds = const {},
    this.energyLevels = const {},
    this.dueDateBefore,
    this.dueDateAfter,
    this.timeEstimateMaxMinutes,
    this.includeDone = false,
  });

  /// Free-text substring search across title, notes, and tag names.
  final String text;

  /// When non-empty, only Outcomes carrying **all** of these tag IDs, as the
  /// filtered lists do. Captures are excluded: a Capture has no Labels, only
  /// tag hints.
  final Set<String> tagIds;

  /// When non-empty, only tasks whose energy level is one of these values.
  final Set<String> energyLevels;

  final DateTime? dueDateBefore;
  final DateTime? dueDateAfter;

  /// When set, only Outcomes with a time estimate ≤ this value; one with no
  /// estimate is left out.
  final int? timeEstimateMaxMinutes;

  /// When true, done tasks are included in results; otherwise excluded.
  final bool includeDone;

  bool get isEmpty =>
      text.trim().isEmpty &&
      tagIds.isEmpty &&
      energyLevels.isEmpty &&
      dueDateBefore == null &&
      dueDateAfter == null &&
      timeEstimateMaxMinutes == null &&
      !includeDone;

  SearchQuery copyWith({
    String? text,
    Set<String>? tagIds,
    Set<String>? energyLevels,
    DateTime? dueDateBefore,
    bool clearDueDateBefore = false,
    DateTime? dueDateAfter,
    bool clearDueDateAfter = false,
    int? timeEstimateMaxMinutes,
    bool clearTimeEstimate = false,
    bool? includeDone,
  }) =>
      SearchQuery(
        text: text ?? this.text,
        tagIds: tagIds ?? this.tagIds,
        energyLevels: energyLevels ?? this.energyLevels,
        dueDateBefore: clearDueDateBefore
            ? null
            : (dueDateBefore ?? this.dueDateBefore),
        dueDateAfter: clearDueDateAfter
            ? null
            : (dueDateAfter ?? this.dueDateAfter),
        timeEstimateMaxMinutes: clearTimeEstimate
            ? null
            : (timeEstimateMaxMinutes ?? this.timeEstimateMaxMinutes),
        includeDone: includeDone ?? this.includeDone,
      );
}

/// Synced-preferences key for the recent-searches list (an ordered, capped JSON
/// list of strings, most recent first).
const kRecentSearchesPrefKey = 'jeeves_recent_searches';
