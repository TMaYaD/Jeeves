/// Shared Clarify Inbox step body, used by the Daily Planning Ritual (DPR),
/// the Weekly Review (WR) and the Inbox's own flow (#1166).
///
/// All three walk through the inbox one item at a time using a
/// [SnapshotNav<String>] of todo IDs. The step body is identical in all
/// three contexts: show a loading spinner while the snapshot loads, show the
/// shared [_ClarifyLastPage] once all items have been processed or the inbox
/// is empty, and show a [ClarifyCard] for the current item otherwise.
///
/// Caller responsibilities:
///
/// - Provide [nav] — the ceremony's inbox snapshot cursor.
/// - Provide [routings] — the in-session routing history keyed by cursor index
///   (used to restore the "previously selected" affordance on Back).
/// - Provide [onAfterRoute] — called once the user commits a routing decision.
///   The callee records the routing in ceremony state and advances the cursor.
/// - Provide [onAdvance] — moves the cursor one Capture forward and records
///   **no** routing. The step uses it for the n-m verdict and for the
///   **Continue** button it offers when the Capture on screen has been
///   deleted during the sitting.
/// - Provide [onLoad] — called on the first frame when the snapshot is not
///   yet loaded; the callee kicks the load from the relevant notifier.
/// - Provide [tally] — the clarified / skipped count of the snapshot, read
///   from the database. The last page reports it.
/// - Provide [onProcessingChanged] — optional. A host that owns its own exits
///   (the Inbox flow's footer) uses it to shut them while a write is in
///   flight. The two ceremonies do not pass it: their exits are guarded
///   elsewhere.
///
/// The widget has **no** hard-coded Riverpod provider dependency — it takes
/// all ceremony-specific state as constructor arguments so DPR, WR and the
/// Inbox flow can pass their respective slices.
///
/// The last page is intentionally **not** a constructor parameter beyond its
/// tally — all three hosts show the same copy per CONTEXT.md ("almost no
/// customisability" invariant). Any discrepancy between hosts in this
/// step is a bug, not a feature.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/clarify_tally.dart';
import '../../screens/habits/make_habit_from_capture_sheet.dart';
import '../../utils/snapshot_nav.dart';
import '../../widgets/clarify_card.dart';
import '../../models/clarify_layout.dart';
import '../../providers/clarify_layout_provider.dart';
import '../../widgets/clarify_retention.dart';
import '../../widgets/guided_clarify/guided_clarify.dart';
import '../../widgets/process_to_handlers.dart';

/// Copy pools for the Clarify Inbox last page — Jeeves speak (DESIGN.md
/// § Voice): first person, "sir", dry understatement, no exclamation marks.
///
/// Pooled so the app does not repeat itself. The line is drawn once per
/// mount from a seedable [Random], the `intro_step.dart` idiom; the raw draw
/// is kept rather than a pool index, so the line stays stable when the pool
/// it indexes into changes under it.
///
/// Every pool has a **singular** variant, because one Capture is the everyday
/// case and "1 Captures" is not English. The draw indexes the singular and
/// the plural pool at the same position, so one draw reads as the same
/// sentence either way.
///
/// The all-done lines speak of *this sitting's* Captures and no others. The
/// tally counts the snapshot, so the page cannot know what else has arrived
/// in the Inbox since; claiming the Inbox is empty would be a claim it
/// cannot make.
///
/// Jeeves keeps the Captures he was handed — that is the valet's job — so
/// "I have set them aside" is his to claim. The clarifying is the user's,
/// and the lines do not hand it to him.
const _clarifyAllDonePool = <String>[
  'All {n} Captures of this sitting are clarified, sir.',
  'Every one of the {n} Captures is clarified, sir. None of this sitting '
      'waits in the Inbox.',
  '{n} Captures of this sitting are clarified, sir.',
];

const _clarifyAllDoneSinglePool = <String>[
  'The one Capture of this sitting is clarified, sir.',
  'That Capture is clarified, sir. None of this sitting waits in the Inbox.',
  '1 Capture of this sitting is clarified, sir.',
];

/// The Captures of the sitting are gone — every one of them deleted while
/// the sitting ran. There is nothing to count and nothing to congratulate.
const _clarifyNoneLeftPool = <String>[
  'Nothing of this sitting is left to clarify, sir.',
  'Every Capture of this sitting has left the Inbox, sir.',
  'This sitting has no Captures left to clarify, sir.',
];

/// Nothing was clarified — the user set the whole snapshot aside. Saying
/// "0 Captures clarified" would be a count of nothing; these lines say what
/// happened instead.
const _clarifyNoneClarifiedPool = <String>[
  'Nothing was clarified, {s} set aside, sir.',
  'I have set {s} aside, sir. Nothing was clarified.',
  '{s} set aside, sir, and nothing clarified.',
];

const _clarifyWithSkippedPool = <String>[
  '{c} Captures clarified and {s} set aside, sir.',
  'I have set {s} aside, sir. The other {c} are clarified.',
  'The sitting stands at {c} clarified and {s} set aside, sir.',
];

const _clarifyWithSkippedSinglePool = <String>[
  '1 Capture clarified and {s} set aside, sir.',
  'I have set {s} aside, sir. The Capture is clarified.',
  'The sitting stands at 1 clarified and {s} set aside, sir.',
];

const _clarifyRemainingPool = <String>[
  'The {s} Captures set aside stay in the Inbox until the next sitting, sir. '
      'Nothing is lost.',
  'The {s} Captures set aside will be waiting for you at the next sitting, '
      'sir. Nothing is lost.',
  'The {s} Captures set aside keep their place in the Inbox, sir. They wait '
      'for the next sitting.',
];

const _clarifyRemainingSinglePool = <String>[
  'The Capture set aside stays in the Inbox until the next sitting, sir. '
      'Nothing is lost.',
  'The Capture set aside will be waiting for you at the next sitting, sir. '
      'Nothing is lost.',
  'The Capture set aside keeps its place in the Inbox, sir. It waits for the '
      'next sitting.',
];

/// The count could not be read. The page says so instead of spinning for
/// ever on a number that will never arrive.
const _clarifyUnavailableLine = 'I could not read the Inbox counts, sir.';

/// The draw for the last page's copy line — a raw random draw, not a pool
/// index. Pass [seed] for a deterministic draw in tests.
int clarifyLastPageDraw({int? seed}) =>
    (seed == null ? Random() : Random(seed)).nextInt(1 << 31);

/// Every opening line the last page can draw for [tally], in pool order.
///
/// The counts are already substituted. The list is public so a test can walk
/// every wording of a given count — the singular and the plural variant
/// both — without asserting on the exact sentence.
List<String> clarifyLastPageCopyLines(ClarifyTally tally) {
  if (tally.unavailable) return const [_clarifyUnavailableLine];

  if (tally.skippedCount == 0) {
    if (tally.clarifiedCount == 0) return _clarifyNoneLeftPool;
    final pool = tally.clarifiedCount == 1
        ? _clarifyAllDoneSinglePool
        : _clarifyAllDonePool;
    return pool
        .map((line) => line.replaceAll('{n}', '${tally.clarifiedCount}'))
        .toList();
  }

  if (tally.clarifiedCount == 0) {
    return _clarifyNoneClarifiedPool
        .map((line) => line.replaceAll('{s}', '${tally.skippedCount}'))
        .toList();
  }

  final pool = tally.clarifiedCount == 1
      ? _clarifyWithSkippedSinglePool
      : _clarifyWithSkippedPool;
  return pool
      .map((line) => line
          .replaceAll('{c}', '${tally.clarifiedCount}')
          .replaceAll('{s}', '${tally.skippedCount}'))
      .toList();
}

/// The last page's opening line for [tally], taken from the pool at [draw].
String clarifyLastPageLine(ClarifyTally tally, int draw) {
  final lines = clarifyLastPageCopyLines(tally);
  return lines[draw % lines.length];
}

/// Every reassurance line the last page can draw for [tally], in pool order.
/// Empty when there is nothing to reassure about.
List<String> clarifyLastPageRemainingCopyLines(ClarifyTally tally) {
  if (tally.unavailable || tally.skippedCount == 0) return const [];
  final pool = tally.skippedCount == 1
      ? _clarifyRemainingSinglePool
      : _clarifyRemainingPool;
  return pool
      .map((line) => line.replaceAll('{s}', '${tally.skippedCount}'))
      .toList();
}

/// The last page's reassurance line: the Captures set aside keep their place
/// until the next sitting. Null when nothing was set aside — there is then
/// nothing left to reassure the user about.
String? clarifyLastPageRemainingLine(ClarifyTally tally, int draw) {
  final lines = clarifyLastPageRemainingCopyLines(tally);
  if (lines.isEmpty) return null;
  return lines[draw % lines.length];
}

/// Shared "Clarify Inbox" step body widget.
///
/// Used by both [FocusSessionPlanningScreen] (DPR, step 0) and
/// [PeriodicReviewScreen] (WR, step 0) so the per-item UI, load-spinner, and
/// last page are literally the same code across both ceremonies.
class ClarifyStep extends StatefulWidget {
  const ClarifyStep({
    super.key,
    required this.nav,
    required this.routings,
    required this.onAfterRoute,
    required this.onAdvance,
    this.onLoad,
    this.retention,
    this.tally,
    this.seed,
    this.onProcessingChanged,
    this.dayEnergy,
  });

  /// The inbox snapshot cursor for this ceremony.
  final SnapshotNav<String> nav;

  /// In-session routing history: cursor-index → [RoutingKind] last applied at
  /// that position. Used by [ClarifyCard] to restore the "previously selected"
  /// affordance when the user navigates Back to an already-processed item.
  final Map<int, RoutingKind> routings;

  /// Called after the user commits a routing decision. The caller records the
  /// routing in ceremony state and advances the cursor.
  final Future<void> Function(ProcessAction action) onAfterRoute;

  /// Moves the cursor one Capture forward and records **no** routing.
  ///
  /// Two things use it. The n-m verdict: the user picked no destination, so
  /// there is nothing for the "previously selected" affordance to restore on
  /// Back — the Capture's carved Outcomes are in the database and the card
  /// re-renders them. And the **Continue** button on the "This item is no
  /// longer here" page, which the step offers when the Capture on screen was
  /// deleted during the sitting: the walk would otherwise strand the user on
  /// a Capture that is no longer there.
  final Future<void> Function() onAdvance;

  /// Called once on the first frame when [nav] is not yet loaded, so the
  /// caller can kick the snapshot load.
  final VoidCallback? onLoad;

  /// Where an in-progress clarify draft is held across navigation.
  ///
  /// Retreating the item cursor changes the card's [ValueKey], and crossing a
  /// step boundary unmounts the whole page once the fields are not holding
  /// focus, so the card's own State cannot carry it. Nothing persists a
  /// Capture's text either (ADR-0023), which is what makes the store the only
  /// thing standing between Back and lost typing.
  final ClarifyRetention? retention;

  /// The clarified / skipped count of the snapshot, read from the database by
  /// the caller. Null while the database has not answered yet — the last page
  /// waits for it rather than reporting a count it does not have.
  final ClarifyTally? tally;

  /// Deterministic seed for the last page's copy draw, used by tests. Null in
  /// production.
  final int? seed;

  /// Notified when a write on the current Capture starts and when it settles.
  ///
  /// The card reports; it never guards. A host that owns its own exits (the
  /// Inbox flow's footer) uses this to shut them while the write is in
  /// flight, so the write's outcome cannot land on a screen the user has
  /// already left. The two ceremonies pass nothing: their exits are guarded
  /// elsewhere.
  final ValueChanged<bool>? onProcessingChanged;

  /// How much energy the day has in it: low, medium or high.
  ///
  /// The two-minute offer is made only when the day's energy fits the step's.
  /// Null when the host does not know — the Weekly Review and the Inbox's own
  /// flow have no day energy to offer — and then everything fits.
  final String? dayEnergy;

  @override
  State<ClarifyStep> createState() => _ClarifyStepState();
}

class _ClarifyStepState extends State<ClarifyStep> {
  bool _loadKicked = false;

  /// True while a write is under way, and the layout then in use. A synced
  /// layout change must not replace the view that owns the write.
  bool _processing = false;
  ClarifyLayout? _layoutInUse;

  void _onProcessingChanged(bool busy) {
    _processing = busy;
    widget.onProcessingChanged?.call(busy);
    // Lets a layout change that arrived mid-write take effect now.
    if (!busy && mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeKickLoad();
  }

  @override
  void didUpdateWidget(ClarifyStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Reset only on loaded → unloaded transitions. A parent that rebuilds
    // while nav is still unloaded must not re-arm the kick — otherwise
    // unrelated state changes can schedule a second post-frame callback
    // before the in-flight load completes.
    if (oldWidget.nav.isLoaded && !widget.nav.isLoaded) {
      _loadKicked = false;
    }
    _maybeKickLoad();
  }

  void _maybeKickLoad() {
    if (!widget.nav.isLoaded && !_loadKicked && widget.onLoad != null) {
      _loadKicked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Re-check isLoaded inside the callback: the load may have
        // completed between scheduling and the next frame.
        if (mounted && !widget.nav.isLoaded) widget.onLoad!();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final nav = widget.nav;

    if (!nav.isLoaded) {
      return const Center(child: CircularProgressIndicator());
    }

    if (nav.isEmpty || nav.isComplete) {
      return _ClarifyLastPage(
        snapshotLength: nav.length,
        tally: widget.tally,
        seed: widget.seed,
      );
    }

    final index = nav.index;
    // The ceremony inbox snapshots hold Capture ids since the split (ADR-0006):
    // the step clarifies Captures into Outcomes, it never edits an Outcome.
    final captureId = nav.current!;
    Future<String?> makeHabit({required String title, String? notes}) =>
        showMakeHabitFromCaptureSheet(
          context,
          captureId: captureId,
          title: title,
          notes: notes,
        );
    final missingCta = TextButton(
      key: const Key('clarify_missing_continue'),
      onPressed: () => unawaited(widget.onAdvance()),
      child: const Text('Continue'),
    );
    return Consumer(
      builder: (context, ref, _) {
        final watchedLayout = ref.watch(clarifyLayoutProvider);
        if (!_processing || _layoutInUse == null) _layoutInUse = watchedLayout;
        if (_layoutInUse == ClarifyLayout.guided) {
          return GuidedClarify(
            key: ValueKey(captureId),
            captureId: captureId,
            onAfterRoute: widget.onAfterRoute,
            onCaptureCompleted: widget.onAdvance,
            onMakeHabit: makeHabit,
            onHabitMade: (_) => widget.onAdvance(),
            missingCta: missingCta,
            retention: widget.retention,
            onProcessingChanged: _onProcessingChanged,
            dayEnergy: widget.dayEnergy,
          );
        }
        return ClarifyCard.forCapture(
              key: ValueKey(captureId),
              captureId: captureId,
              // The ceremony surfaces let the user categorise as they clarify: the
              // pickers write tag hints, which seed the Outcome the item becomes.
              tagSection: ClarifyTagSection.editablePickers,
              // The RoutingKindToProcessAction extension lives in
              // process_to_handlers.dart and is imported transitively via
              // clarify_card.dart → process_to_handlers.dart.
              lastAction: widget.routings[index]?.toProcessAction(),
              onAfterRoute: widget.onAfterRoute,
              onCaptureCompleted: widget.onAdvance,
              // Every wizard that clarifies Captures offers **Make it a Habit**: the
              // button opens the sheet over the wizard, so the wizard stays where it
              // is. The Capture is clarified by the write, so the host's exit is the
              // step's own "one Capture forward, record no routing" advance.
              onMakeHabit: ({required title, notes}) =>
                  showMakeHabitFromCaptureSheet(
                    context,
                    captureId: captureId,
                    title: title,
                    notes: notes,
                  ),
              onHabitMade: (_) => widget.onAdvance(),
              // The Capture on screen can be deleted while the user has it open. The
              // step offers the way out itself, so all three hosts show the same one:
              // Continue moves on to the next Capture, and the walk carries on.
              missingCta: TextButton(
                key: const Key('clarify_missing_continue'),
                onPressed: () => unawaited(widget.onAdvance()),
                child: const Text('Continue'),
              ),
              retention: widget.retention,
              onProcessingChanged: _onProcessingChanged,
            );
      },
    );
  }
}

/// The Clarify Inbox step's last page — shown by both DPR and WR once the
/// snapshot is exhausted (or empty).
///
/// The copy is the same in both ceremonies: what the sitting amounted to,
/// and — only when Captures were set aside — the reassurance that they keep
/// their place until the next sitting. The counts come from the database, so
/// the page reports the Captures that will actually come back rather than
/// what the ceremony believes it did.
class _ClarifyLastPage extends StatefulWidget {
  const _ClarifyLastPage({
    required this.snapshotLength,
    required this.tally,
    this.seed,
  });

  /// How many Captures the snapshot held.
  final int snapshotLength;

  /// The clarified / skipped count of the snapshot, or null while the
  /// database has not answered yet.
  final ClarifyTally? tally;

  /// Deterministic seed for the copy draw, used by tests. Null in production.
  final int? seed;

  @override
  State<_ClarifyLastPage> createState() => _ClarifyLastPageState();
}

class _ClarifyLastPageState extends State<_ClarifyLastPage> {
  /// The raw draw for this mount's copy line. Taken once, so the line does
  /// not change under the user as the page rebuilds.
  late final int _draw = clarifyLastPageDraw(seed: widget.seed);

  @override
  Widget build(BuildContext context) {
    final tally = widget.tally;

    // An empty inbox has nothing to count: the line stands on its own.
    if (widget.snapshotLength == 0) {
      return const _LastPageBody(headline: 'Inbox is clear');
    }

    // The database has not answered yet — the page waits for the counts
    // rather than reporting a number it does not have.
    if (tally == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return _LastPageBody(
      headline: clarifyLastPageLine(tally, _draw),
      remaining: clarifyLastPageRemainingLine(tally, _draw + 1),
    );
  }
}

/// The last page's layout: an icon over its headline, and — when the user set
/// Captures aside — a reassurance line under it.
///
/// The body scrolls, because the wizard's page view does not: on a short
/// page, or at a large text scale, the reassurance line needs more height
/// than the page area gives it and would otherwise be clipped. The copy keeps
/// to the middle of the page when there is room for it.
class _LastPageBody extends StatelessWidget {
  const _LastPageBody({required this.headline, this.remaining});

  final String headline;

  /// The reassurance line, when the page has one.
  final String? remaining;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        // At least the height of the page, so the copy sits in the middle of
        // it rather than against the top of the scroll area.
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.inbox_outlined, size: 56, color: Colors.grey[300]),
                const SizedBox(height: 16),
                Text(
                  headline,
                  key: const Key('clarify_last_page_headline'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey[600],
                  ),
                ),
                if (remaining != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    remaining!,
                    key: const Key('clarify_last_page_remaining'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: Colors.grey[500],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
