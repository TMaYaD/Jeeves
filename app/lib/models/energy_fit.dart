/// Whether an Outcome's energy fits the day.
///
/// The rule the Daily Planning uses to hold back work that asks more than
/// the user has today. It is public so every surface that offers work asks
/// the same question — the two-minute offer asks it before it offers.
///
/// The day's energy is only known during Daily Planning, so a missing day
/// energy fits everything: elsewhere, nothing is held back.
library;

/// Energy-level ordering: 'low' < 'medium' < 'high'. Work tagged at or below
/// the day's energy level fits today; work above it does not.
const _kEnergyOrder = {'low': 1, 'medium': 2, 'high': 3};

/// True when [taskEnergy] is at or below [dayEnergy].
///
/// A null day energy or a null task energy fits (no constraint), and so does
/// an unknown value on either side: an unknown must never hide work.
bool energyFits(String? taskEnergy, String? dayEnergy) {
  if (dayEnergy == null) return true;
  if (taskEnergy == null) return true;
  final day = _kEnergyOrder[dayEnergy];
  if (day == null) return true;
  final task = _kEnergyOrder[taskEnergy];
  if (task == null) return true;
  return task <= day;
}
