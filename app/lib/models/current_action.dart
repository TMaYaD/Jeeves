/// current_action — the Outcome's current Action, with the time it carries.
///
/// One read of the current Action, so a surface that shows both the Action's
/// words and its time shows one Action's. A time belongs to the Action and is
/// not inherited by a successor, so a card that paired one Action's text with
/// another's time would describe an Action that never existed.
library;

import 'action_place_and_time_window.dart';
import 'time_context.dart';

/// The current Action of an Outcome.
///
/// [timeWindow] and [timeContext] are the Action's one time: a named window
/// governs when the Action carries one, so the two are never both set.
typedef CurrentAction = ({
  String actionId,
  String actionText,
  ActionTimeWindow? timeWindow,
  TimeContext? timeContext,
});

/// The time every Outcome's current Action carries, keyed by Outcome id: the
/// named window, or the Time context.
///
/// The pair comes from **one read** of the current Actions, so it always
/// describes the same Actions. The current Action of an Outcome can change
/// between two reads — a sync write, or "Replace current action" — and a rule
/// that read the two halves separately would then judge an Outcome by a time
/// its current Action no longer carries.
typedef CurrentActionTimes = ({
  Map<String, ActionTimeWindow> windows,
  Map<String, TimeContext> contexts,
});

/// The time every Outcome's current Action carries — its named window, or
/// its Time context — and the hours of the Place it is at, keyed by Outcome
/// id.
///
/// The three maps come from **one snapshot** of the current Actions. Read
/// apart, they can describe two states of one Action: the current Action of
/// an Outcome can change between two reads — a sync write, or "Replace
/// current action" — and a rule that read the halves separately would then
/// judge an Outcome by a time neither its old nor its new Action allows.
typedef CurrentActionTimesAndPlaceHours = ({
  Map<String, ActionTimeWindow> windows,
  Map<String, TimeContext> contexts,
  Map<String, ActionPlaceHours> placeHours,
});
