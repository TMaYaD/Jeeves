/// What the desktop indicator says about the running Sprint (issue #1487).
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/widgets.dart' show StringCharacters;

import '../providers/sprint_timer_provider.dart';

/// The most of the Outcome's title a summary carries.
const _titleMaxCharacters = 60;

@immutable
class SprintIndicator {
  const SprintIndicator({
    required this.isBreak,
    required this.isOvertime,
    required this.minutes,
    required this.shortText,
    required this.summary,
  });

  final bool isBreak;
  final bool isOvertime;

  /// Time left, rounded up, or time over, rounded down.
  final int minutes;

  /// For where there is little room: `12 min`, or `+3 min` when over.
  final String shortText;

  /// The phase, the time and the Outcome, for a tooltip or a menu line.
  final String summary;

  @override
  bool operator ==(Object other) =>
      other is SprintIndicator &&
      other.isBreak == isBreak &&
      other.isOvertime == isOvertime &&
      other.minutes == minutes &&
      other.shortText == shortText &&
      other.summary == summary;

  @override
  int get hashCode =>
      Object.hash(isBreak, isOvertime, minutes, shortText, summary);
}

/// The indicator for [state], or null when there is nothing to show.
///
/// Whole minutes, so it changes once a minute.
SprintIndicator? sprintIndicatorFor(SprintTimerState state) {
  if (!state.isActive) return null;
  final minutes = state.isOvertime
      ? state.overtime.inSeconds ~/ Duration.secondsPerMinute
      : (state.remaining.inMicroseconds / Duration.microsecondsPerMinute)
          .ceil();
  final phase = state.isBreak ? 'Break' : 'Sprint';
  final time = !state.isOvertime
      ? '$minutes min left'
      : minutes == 0
          ? 'time is up'
          : '$minutes min over';
  final title = state.activeTaskTitle;
  return SprintIndicator(
    isBreak: state.isBreak,
    isOvertime: state.isOvertime,
    minutes: minutes,
    shortText: state.isOvertime ? '+$minutes min' : '$minutes min',
    summary: title == null
        ? '$phase: $time'
        : '$phase: $time · ${_cut(title)}',
  );
}

String _cut(String title) => title.characters.length > _titleMaxCharacters
    ? '${title.characters.take(_titleMaxCharacters)}…'
    : title;
