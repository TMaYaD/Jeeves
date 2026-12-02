import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Todo;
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

/// Whether any filter of the filter sidebar is set: a Label, an energy level,
/// or both.
final outcomeFilterActiveProvider = Provider<bool>((ref) =>
    ref.watch(tagFilterProvider).isNotEmpty ||
    ref.watch(energyFilterProvider).isNotEmpty);

/// Clears every filter of the filter sidebar: the Labels and the energy
/// levels together.
void clearOutcomeFilters(WidgetRef ref) {
  ref.read(tagFilterProvider.notifier).clear();
  ref.read(energyFilterProvider.notifier).clear();
}

/// The [outcomes] whose energy is one of [energyLevels]; all of them when no
/// level is selected.
///
/// The energy read here is the **effective** one the queries already project:
/// the current Action's energy, or the Outcome's own when it has no Action. An
/// Outcome with no energy at all matches no level, so it drops out of the list
/// while a level is selected.
List<Todo> outcomesAtEnergy(List<Todo> outcomes, Set<String> energyLevels) {
  if (energyLevels.isEmpty) return outcomes;
  return outcomes
      .where((t) =>
          t.energyLevel != null && energyLevels.contains(t.energyLevel))
      .toList();
}
