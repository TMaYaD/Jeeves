/// The filter sidebar's selections as one value.
///
/// Every filtered list and Search take an [OutcomeFilter] and apply it the
/// same way, so a list cannot apply one of the sidebar's filters and forget
/// another.
class OutcomeFilter {
  const OutcomeFilter({
    this.labelTagIds = const {},
    this.energyLevels = const {},
    this.timeEstimateCeilingMinutes,
  });

  /// No filter at all: every Outcome passes.
  static const none = OutcomeFilter();

  /// The Labels an Outcome has to carry — **all** of them.
  final Set<String> labelTagIds;

  /// The energy levels an Outcome may have — **any** of them. An Outcome with
  /// no energy matches none.
  final Set<String> energyLevels;

  /// The longest time estimate, in minutes, that passes; null when no ceiling
  /// is set. An Outcome with no estimate is under no ceiling, so it drops out
  /// while one is.
  final int? timeEstimateCeilingMinutes;

  /// Whether the filter narrows anything.
  bool get isActive =>
      labelTagIds.isNotEmpty ||
      energyLevels.isNotEmpty ||
      timeEstimateCeilingMinutes != null;
}
