# Guided clarify

Clarifying a Capture by answering one question at a time. Tracking issue: [#1186](https://github.com/TMaYaD/Jeeves/issues/1186).

- **This file** is the specification: every rule and every string. Section IDs (F, S, P, G, B, X) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. `source/Main.dc.html` is a small state machine that holds the exact behaviour. Sample names, dates and pre-filled answers in it are prototype data, not defaults.
- A [live canvas](https://claude.ai/artifact/JrRo6NaGYNAVSqeePUidsy) exists for people. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins.

## Who builds what

| Sections | Slice | Issue |
|---|---|---|
| F1–F4, S1–S9, S13–S15, G1, B1–B3 | Clarify a Capture through guided questions, one at a time | [#1186](https://github.com/TMaYaD/Jeeves/issues/1186) |
| S9a, S10, S11, S12 | Do a two-minute Capture on the spot, with a two-minute timer | [#1383](https://github.com/TMaYaD/Jeeves/issues/1383) |
| S6a | Put a Capture out of the way until later today | [#1384](https://github.com/TMaYaD/Jeeves/issues/1384) |
| P1, P2, P3 (first two choices), P4, P6, P7 | Clarify one Capture into several Outcomes, in order or in any order | [#1385](https://github.com/TMaYaD/Jeeves/issues/1385) |
| P3c, P5 | Plan a tangled set of Outcomes first, and clarify the rest later | [#1386](https://github.com/TMaYaD/Jeeves/issues/1386) |
| X1 (not designed yet) | Plan and clarify a Project from its planning Outcome | [#1387](https://github.com/TMaYaD/Jeeves/issues/1387) |

## F4 Rules that apply everywhere

- One question per screen.
- Choice rows carry no internal-term subtitle: never "Defer", "Time context", "Place", "Waiting For" or "Project". Dates appear as subtitles.
- The guided flow's own copy never says "project". The word is allowed elsewhere in the app. One exception since 2026-12-30: P2 may say it (see [Decisions](#decisions)).
- Answers are phrased as answers ("It's not worth keeping"). The filed message uses the verdict's name ("Capture discarded").
- Nothing is written before the flow ends. Leaving mid-flow leaves the Capture in the Inbox, unclarified. Back keeps the earlier answers.
- The Capture's own text is never rewritten (ADR-0023).

## Frame

<img src="screens/Main.png" width="260" alt="First question">

- **F1** Header "Clarify Inbox", "<k> of <n> clarified", progress bar. The screen opened from a single Inbox row keeps its own title and shows no counter.
- **F2** Card under the header. Before "Who does it?": eyebrow "Capture · <relative time>" and the Capture's raw title. From then on: eyebrow "Outcome" and the outcome. In a multi-Outcome pass: "<name> · <i> of <n>" or "Planning · <name>", with an optional note.
- **F3** Footer Back and Skip. Back returns to the previous question actually visited. Skip keeps the host's meaning. Hidden on the timer screens and the filed screen.
- **F4** The rules that apply everywhere, above.

## Single Outcome

### S1 Is there something to do about this?

"Yes, something needs doing" (highlighted) · "Yes, again and again" (Make it a Habit) · eyebrow "NOTHING TO DO" · "It's already done" (Already done) · "It's not worth keeping" (Discard Capture). No Reference, calendar, Someday or add-to-existing here.

### S2 Outcome and next action, one screen

<img src="screens/Outcome.png" width="260" alt="Outcome and next action">

- "What's the expected outcome?", placeholder "Car insurance renewed". Starts empty; Continue is disabled while blank.
- Links "I already have this one" (S3) and "Add notes" (inline notes seeded from the Capture's notes; they land on the Outcome).
- "What's the next physical action?" marked "Optional", placeholder "Call the broker for a quote". A plain note to restart from.
- "Add another outcome" (P1) above "Continue".

### S3 Add to an existing Outcome

<img src="screens/Existing.png" width="260" alt="Add to an existing Outcome">

"Which Outcome is it about?", search placeholder "Part of the Outcome's title", each result with its next action. "You review its notes, with this Capture added, before anything is saved." Picking one opens that review.

### S4 Who does it?

Quotes the next action, else the outcome. "Me" / "Someone else".

<img src="screens/Who.png" width="260" alt="Who does it">

### S5 Can it be done right now? (Me)

"Yes" (to S9) · "Yes, but I'll do it later" (S6) · "It has to wait for a certain time" (S7) · "It has to happen somewhere else" (S8).

<img src="screens/RightNow.png" width="260" alt="Right now">

### S6 Until when?

<img src="screens/Defer.png" width="260" alt="Until when">

Sub "It stays out of the way until then." Rows: "Later today" / "This evening" (**S6a**) · "Tomorrow" · "This weekend" · "Next week" · "Pick a date" · "Someday".

- A date means "not before that date", then S9. It is one-off; S7 is recurring.
- "Someday" skips S9 and goes to S14 with Someday/Maybe as the destination.
- Dates count from the planning day, which rolls at the user's planning time. "This weekend" is the coming Saturday; on Saturday it is Sunday; on Sunday the row is hidden.
- **S6a**: from today at the user's Evening Shutdown time (18:00 if none). Hidden once that time has passed.

### S7 When can it be done?

The user's named time windows, then "From a date, or other hours". Link "It also needs a place". Then S9.

<img src="screens/TimeContext.png" width="260" alt="When can it be done">

### S8 Where does it have to happen?

The user's named Places, then "Somewhere new". Link "It also needs a time". Then S9.

<img src="screens/Place.png" width="260" alt="Where">

With either link, the other question follows the pick; hide the link once both are answered.

### S9 How long, and how much energy

<img src="screens/Estimates.png" width="260" alt="Time and energy">

"How long will this take, and how much energy will it need?", quoting the step. "TIME IT WILL TAKE": 2m, 10m, 30m, 1h, 2h, 4h, 8h. "ENERGY IT NEEDS": Low, Medium, High. Neither is required. Asked on every "Me" branch, never for someone else.

**S9a** 2m replaces 5m wherever an estimate is picked. A stored 5m stays and displays as 5m.

### S10 Two-minute offer

<img src="screens/DoItNow.png" width="260" alt="Two minute offer">

Shown only if the answer to S5 was "Yes", the estimate is 2m, and the energy fits by the existing rule (a missing day energy or Outcome energy fits). Day energy is only known during Daily Planning, so elsewhere energy always fits.

One line, drawn once per sitting:

1. "Do it now, sir. It's better to get it out of the way."
2. "Two minutes, sir. Less time than it takes to file."
3. "Might I suggest now, sir? It will be off your mind."
4. "A small matter, sir. Shall we dispose of it at once?"

Sub "Two minutes on the clock for “<step>”." Buttons "Start the timer" and "Not now" (to S14).

### S11 Timer

<img src="screens/Timer.png" width="260" alt="Timer"> <img src="screens/Overtime.png" width="260" alt="Extra minute">

- The Sprint timer's ring (colours, geometry, direction), 2:00 counting down, **no Sprint dots**, the quoted step above.
- Stop files it for later (to S14). Done is "Already done".
- Then one extra minute in the overtime look, with "Two minutes are up. One more to finish."
- Records nothing: no TimeLog, no Sprint.
- The existing Sprint timer is unchanged.

### S12 Time up

<img src="screens/TimeUp.png" width="260" alt="Time up">

After the extra minute the clock stops on a full ring, on the same screen. One line appears between the ring and the buttons, using the same index as S10's:

1. "Time to move on, sir."
2. "That will do for now, sir."
3. "It has outgrown two minutes, sir."
4. "We had best return to it, sir."

### S13 Someone else

<img src="screens/Person.png" width="260" alt="Who"> <img src="screens/FollowUp.png" width="260" alt="Follow up">

"Who?", field "Search or add a person", chips, more than one allowed. Then "When do you want to follow up?", sub "“<step>” comes back to you then.": "Tomorrow" · "In three days" · "Next week" · "Pick a date" · "Don't remind me". Then S14.

### S14 Anything to add?

<img src="screens/Filing.png" width="260" alt="Anything to add">

Sub "All optional." Rows in this order: Priority, Due date, Folder, Labels, each "Add" until set. Button "File it". Destination: Someday/Maybe if Someday was chosen, Waiting For if someone else, else Next.

### S15 Filed

A check mark and one of: "Filed to Next Action", "Filed to Waiting For", "Filed to Someday", "Filed as Already done", "Made a Habit", "Capture discarded", "Added to the Outcome". Sub "The next Capture follows straight away." About one second, or a tap. From a single Inbox row it returns to the Inbox.

## Several Outcomes

### P1 Add in place

<img src="screens/AddAnother.png" width="260" alt="Add another"> <img src="screens/EditInPlace.png" width="260" alt="Edit in place">

- Earlier Outcomes stay as rows (outcome, then next action or "No next action", and remove). The new form sits in line below; placeholders "New address on the registration" and "Book a slot at the transport office".
- Tapping a row edits it where it is. There is no separate "anything else?" screen.
- An existing Outcome picked through S3 can be one of the rows ("Added to this existing Outcome", not editable).

### P2 Name the whole

<img src="screens/Naming.png" width="260" alt="Name the whole">

With two or more new Outcomes, Continue asks "What would you call the whole thing?", with "OR ADD TO ONE YOU HAVE" chips. Continue needs a name or a chip.

**Changed on 2026-12-30 by [Projects](../projects/README.md), C1 to C3:** its field and list take the place of the chips, here and in the picture. The question stays, and Continue still needs a name or a choice.

### P3 In what order?

<img src="screens/Order.png" width="260" alt="Order">

A numbered list, reordered by a drag handle (and arrow keys), then:

- "One at a time, in this order": each waits on the one above.
- "All at once, in any order".
- **P3c** "It's tangled. Plan it first", sub "Adds a first step to work out the order".

### P4 Each Outcome in turn

<img src="screens/ProjectWho.png" width="260" alt="Each in turn"> <img src="screens/ProjectWaiting.png" width="260" alt="One that waits">

For the first two choices, every new Outcome goes through S4 onward. One that waits shows "Starts after “<outcome>”", skips S5 (so never the timer) and still gets S9. Folder and Labels carry to the next; Priority and Due date don't. Marking one done during the pass unblocks the next. Filed: "<name> filed, <n> outcomes".

### P5 Plan it first

<img src="screens/PlanningStep.png" width="260" alt="Planning step">

- Adds the Outcome "<name> planned out"; every other new Outcome waits on it.
- Only the planning Outcome is clarified, straight to S9 then S14. Card "Planning · <name>", note "Think it through first. The rest can wait." "How long will the planning take, and how much energy will it need?", "Just the planning, not the whole of <name>.", "TIME TO PLAN IT", "ENERGY TO PLAN IT", "Anything to add to the planning?".
- The other Outcomes are saved **not clarified** and waiting, and are offered for clarifying once the planning Outcome is done. They are saved with no Action; a next action already typed is kept in the notes until the next action is a field on the Outcome.
- Filed: "<name> filed. <n> outcomes wait for the plan" ("1 outcome waits for the plan").

### P6 Someday covers all of it

<img src="screens/ProjectDefer.png" width="260" alt="Someday for the whole">

In a multi-Outcome pass the Someday row reads "Someday, all of <name>" and ends the pass: every Outcome created in this sitting goes to Someday/Maybe; filed "All of <name> is in Someday". When adding to an existing one, Outcomes already there keep their own state, the row reads "Someday, all of these" and the message "These are in Someday".

**Changed on 2026-12-30 by [Projects](../projects/README.md), C5 and M:** this answer is shown only when the pass names a new whole, which is then made in Someday/Maybe with every Outcome of the sitting. When adding to an existing one the Someday row is not shown, because an Outcome goes where its Project is. "Someday, all of these" and "These are in Someday" are no longer used.

### P7 Writes

A multi-Outcome sitting writes everything at the end, in one transaction.

## G Settings

<img src="screens/Settings.png" width="260" alt="Settings">

**G1** Section "CLARIFY · LAYOUT": "One question at a time" ("Jeeves asks, you answer.") and "All on one screen" ("Every field and destination together."). Guided is the default, and the preference syncs. Clarify Mode (1-1 / n-m) applies only to "All on one screen"; under it: "Today's 1-1 / n-m setting applies to “All on one screen”. Asking one question at a time, Jeeves always lets you name several outcomes." (The second sentence ships with P1.)

## B Left to the builder

- **B1** Pickers behind "Pick a date", "From a date, or other hours", "Somewhere new", Priority, Due date, Folder and Labels: the existing ones.
- **B2** Wide screens: one centred column at phone width.
- **B3** Chips in S9 may wrap.

## Decisions

**2026-12-15**, when the design was approved:

- Reference, calendar and hard-landscape answers are not part of this flow (S1).
- No Label is required before an Outcome goes to Next. Labels are an optional row on the last screen (S14).
- The next physical action is optional free text. Nothing makes it start with a verb (S2).
- The user never declares "this is a project". Several Outcomes come from "Add another outcome" (P1).
- Clarify Mode (1-1 / n-m) applies only to "All on one screen" (G1).

**2026-12-30**, while the Projects design was turned into stories:

- P2 uses the find-or-name list of [Projects](../projects/README.md), C1 to C3, in place of the chips, which do not hold 50 to 60 Projects. The word "Project" is allowed on this one screen (F4).
- P6: when adding to a Project the user already has, the Someday answer is not shown. The new Outcomes go where that Project is.

## What this changes in the issues

| Issue | What the design means for it |
|---|---|
| [#1186](https://github.com/TMaYaD/Jeeves/issues/1186): the "Design" section of its description | Replaced by this design |
| [#1385](https://github.com/TMaYaD/Jeeves/issues/1385) | Written with the two changes of 2026-12-30 to P2 and P6 |
| [#1305](https://github.com/TMaYaD/Jeeves/issues/1305): a Sublist can be chosen when clarifying to Someday | S14 gets a "Sublist" row after Labels, only when the destination is Someday/Maybe |
| [#1175](https://github.com/TMaYaD/Jeeves/issues/1175), [#1176](https://github.com/TMaYaD/Jeeves/issues/1176): people from the phone's contacts | S13 uses the same Waiting For picker, so they apply there too |
| [#1170](https://github.com/TMaYaD/Jeeves/issues/1170): the running Sprint in the Ceremony shell | Its indicator stays visible beside the two-minute timer (S11) and does not merge with it |
| [#1246](https://github.com/TMaYaD/Jeeves/issues/1246): the number of Priority levels | The Priority row in S14 uses the shared picker, so it offers the new levels |

## Not decided

Nothing.

## Out of scope

**X1** A flow that plans and clarifies the whole, launched from a link in the planning Outcome's notes. Designed separately.
