/// The program `infra/ci/macos-sprint-indicator-check.sh` and
/// `infra/ci/windows-sprint-indicator-check.ps1` work at (issue #1487). It
/// opens an empty window and no store, and through the real surface shows a
/// Sprint with 12 minutes left, then one minute less every 5 seconds, down
/// to 1.
///
/// It appends to `sprint_indicator.txt` in Application Support:
/// `shown <minutes>` after each, `open` and `stop` as they arrive, and
/// `drawing failed` if an icon could not be drawn.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/services/sprint_indicator.dart';
import 'package:jeeves/services/sprint_indicator_icon.dart';
import 'package:jeeves/services/sprint_indicator_surface.dart';
import 'package:path_provider/path_provider.dart';

const _firstMinutes = 12;
const _step = Duration(seconds: 5);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final directory = await getApplicationSupportDirectory();
  final file = File(
      '${directory.path}${Platform.pathSeparator}sprint_indicator.txt');
  void write(String line) =>
      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);

  runApp(const SizedBox.expand());

  final surface = RunnerSprintIndicatorSurface();
  Timer? ticker;
  var stopped = false;
  surface.listen(
    onOpen: () {
      write('open');
      unawaited(surface.bringAppForward());
    },
    onStop: () {
      write('stop');
      stopped = true;
      ticker?.cancel();
      unawaited(surface.hide());
    },
  );

  var minutes = _firstMinutes;
  Future<void> show() async {
    final indicator = sprintIndicatorFor(SprintTimerState(
      phase: SprintPhase.focus,
      remaining: Duration(minutes: minutes),
      activeTaskTitle: 'Check & file',
    ))!;
    var icons = <SprintIndicatorIcon>[];
    try {
      icons = [
        for (final size in surface.iconSizesPixels)
          await drawSprintIndicatorIcon(indicator, size),
      ];
    } catch (error) {
      write('drawing failed');
    }
    if (stopped) return;
    await surface.show(indicator, icons);
    write('shown ${indicator.minutes}');
  }

  await show();
  ticker = Timer.periodic(_step, (timer) {
    if (minutes == 1) {
      timer.cancel();
      return;
    }
    minutes--;
    unawaited(show());
  });
}
