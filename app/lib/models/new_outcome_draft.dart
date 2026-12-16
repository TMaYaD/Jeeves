/// The draft a new Outcome is created from — what the user typed on the
/// create state of the Outcome detail page (issue #1358).
///
/// A value, not a row: the create screen holds it in memory and hands it to
/// the one write that creates the Outcome. Nothing is written until the user
/// confirms, so backing out leaves no trace.
library;

import 'outcome_priority.dart';

/// The fields a new Outcome is created with.
///
/// The fields whose editors need a stored Outcome — Folder, Labels, Time,
/// Place and Waiting For — are deliberately absent: they are set from Now
/// once the Outcome exists, and the create state never invents them.
class NewOutcomeDraft {
  const NewOutcomeDraft({
    required this.title,
    this.notes,
    this.priority,
    this.energyLevel,
    this.timeEstimateMinutes,
    this.dueDate,
  });

  /// The Outcome's title. Never blank: a draft with no title has nothing to
  /// create, and the write rejects one.
  final String title;

  /// The Outcome's notes, or null when the user wrote none.
  final String? notes;

  /// The Priority level, or null when the user chose none.
  final OutcomePriority? priority;

  /// The Energy level (`low`, `medium`, `high`), or null when the user chose
  /// none.
  final String? energyLevel;

  /// The time estimate in minutes, or null when the user set none.
  final int? timeEstimateMinutes;

  /// The due date, or null when the user picked none.
  final DateTime? dueDate;

  /// A copy of this draft with [title] replaced.
  NewOutcomeDraft copyWith({
    String? title,
    String? notes,
    OutcomePriority? priority,
    String? energyLevel,
    int? timeEstimateMinutes,
    DateTime? dueDate,
  }) {
    return NewOutcomeDraft(
      title: title ?? this.title,
      notes: notes ?? this.notes,
      priority: priority ?? this.priority,
      energyLevel: energyLevel ?? this.energyLevel,
      timeEstimateMinutes: timeEstimateMinutes ?? this.timeEstimateMinutes,
      dueDate: dueDate ?? this.dueDate,
    );
  }
}
