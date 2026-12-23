import 'package:flutter_riverpod/flutter_riverpod.dart';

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
