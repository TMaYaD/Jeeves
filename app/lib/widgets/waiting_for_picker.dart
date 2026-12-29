/// The one place that opens the Person picker for a route to Waiting For.
///
/// Every surface that routes an Outcome to Waiting For — the routing bar, the
/// status menu on Task detail and bulk select — opens the sheet through here,
/// so all of them ask the same two questions: who does the Outcome wait on (at
/// least one Person is required) and, optionally, from which date to follow
/// up.
///
/// The helper only collects. It never writes: each caller commits the route
/// with the result through the write path it already uses, so the Person set,
/// the follow-up date and the route land in one transaction.
library;

import 'package:flutter/material.dart' hide Action;

import '../database/daos/todo_dao.dart'
    show StaleFollowUpActionException, StaleFollowUpDateException;
import '../database/gtd_database.dart' show Action, Tag, TimeWindow;
import '../models/time_context.dart';
import 'person_tag_picker.dart';

/// Asks who the Outcome(s) will wait on, for a route to Waiting For.
///
/// [currentPeople] are the People already on the Outcome; they are listed and
/// pre-ticked, so a Person is dropped only when the user unticks them.
///
/// [currentFollowUpDate] is the follow-up date the Outcome's current Action
/// already carries; the row starts from it, so an unchanged date is reported
/// as no change at all. [followUpDatesDiffer] says instead that several
/// Outcomes carry different dates; left alone, the row changes none of them.
///
/// [currentTimeWindows] are the named time windows the Outcome(s) carry, by
/// Outcome id, and [outcomeCount] how many Outcomes are being routed. A
/// follow-up date replaces a window, so the sheet says so, and a date it hands
/// back names the windows it told the user about.
///
/// Returns null when the user cancels.
Future<PersonPickerResult?> showWaitingForPicker(
  BuildContext context, {
  List<Tag> currentPeople = const [],
  DateTime? currentFollowUpDate,
  Map<String, TimeWindow> currentTimeWindows = const {},
  int outcomeCount = 1,
  bool followUpDatesDiffer = false,
}) {
  return showPersonPicker(
    context,
    assignedPersonTagIds: {for (final tag in currentPeople) tag.id},
    assignedPersonTags: currentPeople,
    requireSelection: true,
    offerFollowUp: true,
    initialFollowUpDate: currentFollowUpDate,
    followUpNotice: _timeWindowNotice(currentTimeWindows, outcomeCount),
    replacesTimeWindowIds: {
      for (final entry in currentTimeWindows.entries) entry.key: entry.value.id,
    },
    followUpDatesDiffer: followUpDatesDiffer,
  );
}

String? _timeWindowNotice(Map<String, TimeWindow> windows, int outcomeCount) {
  if (windows.isEmpty) return null;
  const replaces = 'Setting a follow-up date replaces the time window';
  return outcomeCount == 1
      ? '$replaces \u201c${windows.values.single.name}\u201d.'
      : '$replaces on ${windows.length} of the selected Outcomes.';
}

/// The Follow up from date an Outcome's current Action carries, or null.
///
/// The date lives on the Action's TimeContext, so an Actionless Outcome — or
/// one whose Action carries no time context — has none.
DateTime? followUpDateOf(Action? currentAction) =>
    TimeContext.tryParse(currentAction?.timeContext)?.fromDate;

/// What the user reads when a follow-up removal is refused because the date the
/// sheet showed is no longer there to remove.
const kOutcomeChangedMessage =
    'This Outcome changed while you were choosing, so nothing was saved. '
    'Please choose again.';

/// Whether [error] is that refusal.
bool isStaleFollowUp(Object error) =>
    error is StaleFollowUpActionException ||
    error is StaleFollowUpDateException;
