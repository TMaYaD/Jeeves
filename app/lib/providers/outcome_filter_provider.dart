import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Todo;
import '../models/outcome_filter.dart';
import 'tag_filter_provider.dart';

/// The energy levels the filter sidebar offers, lowest first.
const energyFilterLevels = ['low', 'medium', 'high'];

/// Holds the set of energy levels currently active as a sticky filter.
///
/// Tapping an energy chip in the filter sidebar calls
/// [EnergyFilterNotifier.toggle]; dismissing the strip's energy chip calls
/// [EnergyFilterNotifier.clear]. Every filtered list provider watches this and
/// narrows the rows it reads from the store.
final energyFilterProvider =
    NotifierProvider<EnergyFilterNotifier, Set<String>>(
  EnergyFilterNotifier.new,
);

class EnergyFilterNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void toggle(String level) {
    final current = state;
    if (current.contains(level)) {
      state = current.where((l) => l != level).toSet();
    } else {
      state = {...current, level};
    }
  }

  void clear() => state = const {};
}

/// The longest time estimate, in minutes, the filter lets through; null when
/// no ceiling is set.
///
/// Tapping a Time estimate chip in the filter sidebar calls
/// [TimeEstimateCeilingNotifier.toggle]; dismissing the strip's chip calls
/// [TimeEstimateCeilingNotifier.clear].
final timeEstimateCeilingMinutesProvider =
    NotifierProvider<TimeEstimateCeilingNotifier, int?>(
  TimeEstimateCeilingNotifier.new,
);

class TimeEstimateCeilingNotifier extends Notifier<int?> {
  @override
  int? build() => null;

  /// Sets the ceiling to [minutes], or clears it when it is already that.
  void toggle(int minutes) => state = state == minutes ? null : minutes;

  void clear() => state = null;
}

/// The filter sidebar's selections as one value: the Labels, the energy levels
/// and the time-estimate ceiling together.
///
/// Every filtered list and Search watch this one provider and hand the value
/// to their query, which applies it with [TodoDao.outcomeFilterSql]. A list
/// that watched the three selections separately could apply one and forget
/// another.
final outcomeFilterProvider = Provider<OutcomeFilter>(
  (ref) => OutcomeFilter(
    labelTagIds: ref.watch(tagFilterProvider),
    energyLevels: ref.watch(energyFilterProvider),
    timeEstimateCeilingMinutes: ref.watch(timeEstimateCeilingMinutesProvider),
  ),
);

/// Whether any filter of the filter sidebar is set: a Label, an energy level,
/// a time-estimate ceiling, or any mix.
final outcomeFilterActiveProvider =
    Provider<bool>((ref) => ref.watch(outcomeFilterProvider).isActive);

/// Clears every filter of the filter sidebar: the Labels, the energy levels
/// and the time-estimate ceiling together.
void clearOutcomeFilters(WidgetRef ref) {
  ref.read(tagFilterProvider.notifier).clear();
  ref.read(energyFilterProvider.notifier).clear();
  ref.read(timeEstimateCeilingMinutesProvider.notifier).clear();
}

/// Watches the energy and time-estimate filters, and returns the function that
/// narrows a list by both. Labels are not here: the queries apply them.
///
/// An Outcome passes when no level is selected or its energy is a selected
/// one, and when no ceiling is set or its time estimate is at or under it.
/// Both values are the **effective** ones the queries already project: the
/// current Action's, or the Outcome's own when it has no Action. An Outcome
/// with no energy matches no level, and one with no estimate is under no
/// ceiling, so each drops out while its filter is set.
///
/// Call it in the provider body, never inside a stream callback.
List<Todo> Function(List<Todo>) watchOutcomeFilter(Ref ref) {
  final energyLevels = ref.watch(energyFilterProvider);
  final ceilingMinutes = ref.watch(timeEstimateCeilingMinutesProvider);
  if (energyLevels.isEmpty && ceilingMinutes == null) return (all) => all;
  return (outcomes) => outcomes.where((t) {
        if (energyLevels.isNotEmpty &&
            (t.energyLevel == null || !energyLevels.contains(t.energyLevel))) {
          return false;
        }
        final estimate = t.timeEstimate;
        return ceilingMinutes == null ||
            (estimate != null && estimate <= ceilingMinutes);
      }).toList();
}
