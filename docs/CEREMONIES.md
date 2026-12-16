# Ceremonies, Rituals and Nudges

<!-- This document describes the current state of the system. Rewrite sections when they become inaccurate. Do not append change logs. -->

A **Ceremony** is a guided activity the user performs with the app's facilitation.
A **Ritual** is a Ceremony the app treats as integral to the practice, and carries
a **Cadence** and a **Nudge** to suggest it. This document is the map of that
machinery: how a Nudge decides it is visible, how Triggers fire, and how competing
Nudges are ordered.

For what the words mean, [CONTEXT.md § Ceremony Framework](../CONTEXT.md#ceremony-framework).
For where this sits in the system, [ARCHITECTURE.md § Ceremonies](ARCHITECTURE.md#ceremonies).
For the visual treatment of a Banner, [DESIGN.md](DESIGN.md).

## Performances

A Ceremony **performance** runs *not-started* → *in-progress* → *terminated*, and
termination splits two ways. A **completed** performance is one a Trigger may treat
as satisfying the Ritual; an **abandoned** one is treated as if it had not happened,
except that a *started* Daily Planning, Evening Shutdown or Weekly Review fires the
**Unfinished Trigger**.
Performances accumulate over a Ritual's lifetime, and a Trigger may consult that
history as part of its predicate.

An abandoned performance's working state may **seed** the next performance,
restoring the user's place — the step, the per-item cursor, the recorded
selections. Seeding is in-memory only: it degrades to a fresh start after process
death, which is accepted rather than a defect. It changes neither the lifecycle nor
Trigger semantics — hygiene reads only the in-progress state, and completion
history records only completed performances.

The current Ceremonies are `focus_session_planning`, `focus_session_review`,
`periodic_review`, and inbox clarification.

## Weekly Review sessions

The intro offers Everything by default, plus 15, 30 and 60-minute budgets when
strictly shorter than the full estimate. What an item costs is learned per kind
from the user's own last 5 completed sittings of either ceremony that handled at
least 5 items of that kind: the median of their on-screen time per item. Until
there are 5 such sittings the defaults hold, 2 minutes per Capture and 30
seconds per Outcome, and both intros agree on them. Only time the ceremony was
on screen counts, abandoned sittings are ignored, and each sitting is recorded
once, under its own synced preference (see SYNC.md). A Daily Planning sitting counts the items
it walked, so an item walked again counts again; the Weekly Review counts each
item of a walked step once. A budget is filled from one pool
across all steps, in rank order, and stops at the first item that does not
fit: 30 minutes holds 10 Captures and 20 Outcomes at the default costs. Selection preserves the
existing order within each step. The ranker is replaceable through
`periodicReviewRankerProvider`.

Inbox Captures come first in every session, then Bypassed Outcomes. Every
other candidate, from any step, is ranked least-recently-clarified first (never clarified first), then by
creation time, id and step, ascending. Planless, Stale, Actionless and Waiting
For Outcomes get no priority of their own.

Each Outcome is ranked once. A Bypassed Outcome groups into the Decide Bypassed
Outcomes step, which follows Process Inbox and appears only when the session
holds one; it is never also a Waiting For or Next item, and one cut from a short
session appears in no step. The step has no Skip: each Outcome is moved to
Someday/Maybe or Trashed, and the footer offers only Back until all are decided.
Its completion line says how many Bypassed Outcomes wait for a longer session.

The first partial session opens a seven-day review period. Outcomes clarified
since it opened count as covered, including Keep and clarification on other
surfaces; Skip leaves an Outcome pending. Process Inbox always holds the
Inbox's unclarified Captures, whatever an earlier session did. On Process
Inbox, Skip sets aside the current Capture and every one after it. Progress
survives process death; the precise in-session cursor remains transient.

Done on any session, partial or final, sets the last-review time: the review is
due seven days after it, or seven days after the first Capture or Outcome for a
user who has never reviewed. A partial summary shows the remaining count from
current storage and Done ends only that sitting. A session containing all remaining items completes the review
on Done, even with skips, preserving the full-review behaviour. An unfinished
review expires seven days after opening and starts fresh. Nudge cadence and
in-progress suppression continue to apply.

A Sublist is reviewed weekly, every N weeks or never. One that is not due is
left out of the Someday/Maybe step, the intro's estimate, the ranker's pool and
the Summary's counts, and stays browsable from the nav. A Sublist with an
interval falls due N weeks after the last completed review that held it, counted
in local calendar days; a weekly Sublist falls due every review, and the
default Someday/Maybe list is in every review.

The summary counts what the sitting did. An Outcome was **kept** when its last
verdict left it on the List under review, **moved** when that verdict named
another destination (Done and Trash included), and **skipped** when the step
walked past it without a verdict. An Outcome counts once: a later Keep or Skip
does not undo a move. The Inbox row counts Captures **clarified** and
**skipped**. The time the summary reports counts only while the review is on
screen.

## Nudge visibility

A Nudge's visibility is computed on every read, never stored. Only two facts are
persisted against it: `dismissed_at` and `snoozed_until`.

```text
visible =
    (some Trigger is currently firing)
  ∧ (no performance of this Ritual is in progress)    ← in-progress hygiene
  ∧ (snoozed_until is null or now > snoozed_until)
  ∧ (dismissed_at is null or earlier than the most recent Trigger firing edge)
  ∧ (no Vacation is running)
```

**Dismiss is scoped to the current firing, not to a window.** It hides the Nudge
until some Trigger next fires under its own rules. It is deliberately not
period-scoped, so a Trigger that fires immediately after a dismiss re-surfaces the
Nudge — dismissing answers *this* suggestion, not the next one.

**Snooze is time-bound**, and comes in two grades. A **user-explicit** snooze
carries a duration the user chose. A **system-implicit** snooze is a default a
surface applies on its own, for a gesture too low-signal to read as a real answer.
A Trigger may borrow the default duration from its Cadence, but that is an explicit
reference in the Trigger, never a model-wide default.

**Completion is a Ceremony fact, not a Nudge state.** The Nudge does not centralise
it; each Trigger decides whether and how completion enters its own predicate.

**In-progress hygiene is the one centralised non-content rule.** While a
performance of this Ritual is in progress, its Nudge is hidden regardless of every
Trigger's state — surfacing a "plan your day" banner inside the planning wizard is
incoherent. Triggers stay autonomous about content; this rule is content-independent
and applies uniformly, which is why it lives at the Nudge level rather than being
duplicated into each Trigger.

## Deferring in Evening Shutdown

- **Defer** on Resolve Unfinished offers the same two ways to put work aside as
  the re-clarify prompt: a **Time context** on the Outcome's current Action, or
  **Someday/Maybe**. With no current Action there is nothing to time, so only
  Someday/Maybe is offered.
- A Time context leaves the Outcome on Next with the `leave` Disposition: a time
  gates Next and no other List, so one on Someday/Maybe would never come back at
  the hour the user chose. Someday/Maybe gives it `maybe`. Both are held
  until Close Day, so going back and choosing again replaces them and leaves
  nothing behind. A **Time spent** typed on the card is held with the choice the
  same way, and Close Day writes it as one closed stint on the Outcome's Action.
  A Done writes its own minutes at once, so minutes held with an earlier choice
  go with it, not a second stint. For what the values mean,
  [CONTEXT.md § Engagement](../CONTEXT.md#engagement).
- **A duration with nowhere to go is reported, not dropped.** A duration is
  written only with a choice the user made in the review being written: the
  held minutes have no stint to land in when the Outcome was completed on
  another device, carries no Action and no name to mint one from, is not on the
  Review surface of the session being closed, or was not chosen in that review.
  The Close Day step names the Outcomes whose time was not saved. A review that
  could not be written, because the session changed under the ritual, is not
  recorded as done: the Close Day step says so and offers to go back to Review.
  The minutes the user typed stay held and come back with the card; the
  Dispositions do not come back
  ([CONTEXT.md § Disposition](../CONTEXT.md#engagement)).
- **A closed session cannot be written to.** Closed elsewhere, or by a sync while
  the ritual was open, the review has nowhere to go: the close refuses, the
  entries stay held, and the step offers the way out.
- **The day can end when there is nowhere left to write.** A Close Day that
  follows one that could not write the review, with still no session open,
  names the held minutes it cannot place and ends the day, and keeps the
  naming until the next Close Day, which names those Outcomes again and writes
  nothing twice.

## The anything-else question in Evening Shutdown

- **The question.** "Did you work on anything else today?" is asked after Resolve
  Unfinished, before the habit step, and is the first step on a day with
  nothing left to resolve.
- **Logging a stint.** "Yes, log time" opens the Outcome picker, then the time
  sheet. The picker leaves out the Outcomes on the Review surface
  ([CONTEXT.md § Engagement](../CONTEXT.md#engagement)). The entry is **held**
  until Close Day, like Dispositions and Defer times.
- **A title that names no Outcome.** The picker offers to make one: a title no
  open Outcome carries is offered as **New Outcome "‹title›"** below the
  matches, and an Outcome that already exists is always offered first. The
  entry is held like any other. At Close Day the title becomes a real
  Outcome — a Capture carrying it, clarified at once into an Outcome on Next
  whose current Action is the title — and the minutes are written on it the
  way the others are. It never joins the Plan.
- **Answering.** "No" ends the question, and the ritual goes on to the habit step
  or Close Day. The question stays up while entries are held, and an entry can be
  taken back.
- **What Close Day writes.** Each held stint is written as one closed TimeLog
  against the named Outcome's current Action, in the session closed. The Outcome
  takes a `leave` Disposition, and the Plan never grows from it
  ([ADR-0002](adr/0002-plan-as-commitment-not-auto-growing.md)). An Outcome with
  no Action gets one minted from its name; with neither, the close refuses.
- **A day with nothing left to resolve.** When every Outcome on the Review surface
  is done, or the Plan was empty, ending the session from Now opens it alone: no
  Review, no Resolve Unfinished, no Close Day screen. The habit step follows when
  Habits are open.
- **The close on that path** runs on the answer, locking the entries while it
  saves. It has no Close Day screen: it names the minutes it could not write,
  and a refusal offers the way out. If an unfinished Outcome joined the
  Review surface since, the close refuses and the full ritual opens.

## Habits in Evening Shutdown

- **The day being closed** is the local day the open FocusSession started, so
  after midnight it is yesterday. Check-ins made in the ritual count for it.
- **The habit step** comes after Resolve Unfinished and lists the Habits for that
  day with no Check-in yet (a measurable Habit below its target is still open). A
  Habit left alone gets no Check-in. With nothing open the step is not shown and
  the step count says so.
- **Habits only.** The habit step follows the anything-else question on a day
  with nothing left to resolve, and closes the session after it. Back goes to the
  question.

## Triggers

A Trigger is an autonomous predicate with edge detection: it fires its Nudge to
visible when the predicate transitions false → true. A Nudge has one or more, they
are independent of each other and of Cadence period semantics, and each owns its
full domain logic — including any "is this stale enough to nag about again?" rule.

Three shapes exist today.

- The **Cadence Trigger** is the canonical one. It fires once per anchor-to-anchor
  period — *the clock has crossed into a new period and the Ritual has not been
  completed in it* — and refires at the next boundary.
- **Content-state Triggers** are predicates over the user's data, refiring whenever
  the predicate newly evaluates true mid-period. The only one today is the Weekly
  Review's: *the Next list is empty while Waiting For or Someday still holds items*.
- The **Unfinished Trigger** is every Ritual's: *a performance was started and left
  without finishing*. It fires at once, whether or not the Ritual is due, and lives in
  memory on this device. While it fires the Banner and the Now screen's empty state
  use continue wording. The Weekly Review's ends when a session is finished. Daily
  Planning is *started* once the user proceeds past the intro (a latch on the draft),
  and ends when any FocusSession opens or the draft resets. Evening Shutdown is
  started when its first step shows, and ends when that session closes, with or
  without the Ceremony. It stays out of the pure firing-edge functions the
  Notification planner reads, so leaving a Ceremony never re-arms a skipped
  Notification. While Evening Shutdown is the head the Now screen keeps its shutdown
  callout, so its continue wording shows on the other shell screens.

The Weekly Review's Cadence Trigger fires while the review is due and refires every
day, so a swipe holds for the rest of the day and the Nudge returns tomorrow.

A predicate may also carry **world-state preconditions** — facts that gate whether
the Ritual makes sense at all. These stay inside the Trigger rather than becoming
Ritual-level rules, so Triggers remain autonomous. Today's are FocusSession
lifecycle gates:

| Ritual | Predicate |
|---|---|
| Daily Planning | Past today's planning time, before the Evening Shutdown time, no session is open, and no session started today |
| Evening Shutdown | A FocusSession is open and has reached its due time, and ES has not been completed this period |

Evening Shutdown needs an open session because it *is* that session's Review
phase — without one it has nothing to operate on.

The two Triggers never overlap: while any session is open Daily Planning is not
offered, and Evening Shutdown asks the user to close it first
([ADR-0020](adr/0020-sessions-never-auto-close-anchor-day-attribution.md), [ADR-0049](adr/0049-a-session-counts-as-the-days-plan-only-on-the-day-it-started.md)).

- **Daily Planning** counts a session as the day's plan only if it started on that
  calendar day, open or closed. A session started in the Evening belongs to that
  Evening, so Daily Planning is offered again at the next planning time. From the
  Evening Shutdown time until the next planning time it is idle.
- **Evening Shutdown due time.** A session started before the Evening Shutdown time
  is due at it. A session started at or after it is due at its start plus the
  available time chosen in Daily Planning — but never later than the next planning
  time. The available time is read from the preference Daily Planning stores each
  time a session opens. The rule is provisional.
- **Staying visible.** Once due, Evening Shutdown shows through midnight until the
  session is closed. A swipe hides it until the next planning time or the next
  Evening Shutdown time, whichever comes first.
- **Settings refuse equal times.** Daily Planning and Evening Shutdown cannot be set
  to the same time, so no predicate carries a tie rule.

## Cadence

A Cadence has two properties, and the period runs anchor to anchor
([ADR-0008](adr/0008-cadence-as-anchor-with-period.md)).

- **shape** — the calendar pattern: daily, weekly, every-N-days. It also drives
  cadence-flavoured copy: "Today's Plan" at a daily cadence, "This Week's Review"
  at a weekly one.
- **anchor** — the moment within the shape on which period boundaries land: 8 AM
  for a daily cadence, Sunday 09:00 for a weekly one.

Whether a given anchor is hardcoded or read from synced preferences is an
implementation detail *inside* the Cadence; the model treats it as a Cadence
property either way. Daily Planning and Evening Shutdown are daily; Weekly Review
is every seven days. Some anchors are user-configurable today (Daily Planning's
notification time), others are not.

A Cadence belongs only to Rituals, and powers exactly one Trigger — the Cadence
Trigger. Ad-hoc Ceremonies have none: they happen when the user chooses.

## The Nudge queue

Individual Nudge predicates are independent of each other, which leaves one
question unanswered: when two are visible at once, which does a single-occupancy
surface show? The queue answers it, one layer above individual Nudges.

Visible Nudges are ordered by their **Ritual's priority**, hardcoded today:

```text
Weekly Review  >  Evening Shutdown  >  Daily Planning
```

Weekly Review ranks highest because it restores the trusted state the other two
operate on — planning against a stale Next list violates the method. Evening
Shutdown outranks Daily Planning
([ADR-0020](adr/0020-sessions-never-auto-close-anchor-day-attribution.md)).

**Inbox too full** sits ahead of the queue, not in it. It is not a Ritual: it has
no Trigger, no dismiss or snooze, and no Notification, and it clears the moment
the Inbox holds 50 Captures or fewer. It shows as a Banner only; its tap opens
the shared Clarify Inbox step as a one-step flow over a snapshot, oldest first —
not a Ceremony performance. Done, and Back from the first Capture, return to
where it was opened. The Now screen shows no Banner: the surface head (a live
Focus, else Inbox too full, else the queue head) fills the Today's Tasks empty state while no open
session carries tasks, and the title bar's sun action opens Daily Planning while
a live Focus, Inbox too full or the Weekly Review holds that space.

**A live Focus** sits ahead of everything, Inbox too full included. It is not a
Ritual either: while an Outcome is in Focus — in a FocusSession or ad hoc — its
Banner holds the slot on every main view and taps back into Focus Mode, and on
the Now screen it holds the Today's Tasks empty state, or leads the Plan's rows
when none of them can resume it. It cannot be swiped away and clears when the
Focus ends. A live Focus must always be one tap away, because starting another
engagement is refused until it ends.

Surfaces consume the queue rather than reading Nudges directly:

- **Banner** — a single-occupancy in-app slot, renders the queue head.
- **Notification** — takes the queue head, so at most one Ritual notifies at a
  time. The OS could stack several, but doing so would hand the user contradictory
  guidance: *plan your day* alongside *your trusted list is stale, review first*.
- A future **Agenda** surface could consume the whole queue in order, giving a
  forward look at what is on the user's plate.

When the head becomes invisible — completed, dismissed, snoozed, hygiene, or its
Trigger flipping false — the next bubbles up and consuming surfaces re-render. The
queue is recomputed reactively from its members' predicates and priorities; nothing
about it is stored.

## Surfaces are projections

A Ritual has at most one Nudge, and a Nudge has zero or more surfaces. Surfaces
read Nudge state to render and write Nudge state on user action — nothing more.
Adding or removing one does not change what a Nudge is.

Each surface's action → transition mapping is calibrated to its **signal
fidelity**, which is the whole reason the two gestures differ:

| Surface | Gesture | Maps to | Why |
|---|---|---|---|
| Banner | horizontal swipe | dismiss | An explicit in-app gesture; the user meant it |
| Banner | action button | user-explicit snooze | A duration the user chose |
| Notification | swipe away | system-implicit snooze | Low-signal — mass-dismiss fatigue makes it a poor read of intent |
| Notification | skip | dismiss | An explicit button, cadence-flavoured copy ("Skip today"; "Skip this week" for Weekly Review) |

The Notification surface is a projection of the queue to fire instants. An OS
notification fires while the app is not running, so the scheduler asks, for each
Ritual's notification time over the coming week — and, for Evening Shutdown, at
each Daily Planning time and at an open session's due time, where its banner
is raised afresh — whether that Ritual would hold the queue head then — over the same predicates the live queue uses, with current
facts frozen — and arms only those. It re-plans whenever the facts change and
whenever the app opens or resumes. Seven counted days are planned ahead and,
apart from the return day below, no further. Reminders stop once those planned
days have passed with the app unopened; a day that lies wholly inside a Vacation
is skipped rather than counted, so the days after it are planned even when the
app stays closed through it. If a Vacation starts on the seventh counted day,
its exact return day is armed as a boundary. Planning stops 100 days from today,
where alarm ids repeat.

## Vacation

A Vacation is a run of days the user is away, set in Settings. Its silence runs
from the Daily Planning time on its first day to the same time on the day after
its last day, or until the user ends it early. Start and end are worked out when
read, from the days, the current Daily Planning time and the phone's time zone.

While it runs Jeeves says nothing: every Ritual's Nudge on both surfaces, Inbox
too full, and due-date, follow-up, arrival and Habit notifications. A tap on
Snooze records the snooze but arms no alarm inside the silence. An open
FocusSession stays open.

Habits sit out the Vacation days, first to last day, or up to the day it is
ended early. Such a day is neither kept nor missed and is left out of the rates;
a Check-in on it still counts. A Habit's own Pause is untouched. Reminders on
the day back wait for the silence to end.

What is not quiet: a live Focus keeps its Banner and its Sprint and Break alerts,
because the Banner is the only way back to a Focus the user started.

A device goes quiet once it has synced the Vacation; a phone that is not opened
between setting it and its start keeps the alarms it already holds.
