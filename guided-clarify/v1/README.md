# Guided clarify, v1

Clarifying a Capture by answering one question at a time. Tracking issue: [#1186](https://github.com/TMaYaD/Jeeves/issues/1186).

- **This file** is the specification: every rule and every string. Element IDs (F, S, P, G, X) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. `source/Main.dc.html` is a small state machine that holds the exact behaviour. Sample names, dates and pre-filled answers in it are prototype data, not defaults.
- A [live canvas](https://claude.ai/artifact/JrRo6NaGYNAVSqeePUidsy) exists for people. This folder is the frozen copy to build from.

Where this file and the canvas source differ, this file wins.

## Who builds what

| Slice | Elements |
|-------|----------|
| Guided flow, one Outcome per Capture (#1186) | F1–F4, S1–S9, S13–S15, G1 |
| Two-minute rule (#1383) | S9a, S10, S11, S12 |
| Later today (#1384) | S6a |
| Several Outcomes from one Capture (#1385) | P1, P2, P3 (first two choices), P4, P6 |
| Plan it first (#1386) | P3c, P5 |
| Plan-and-clarify flow (#1387, not designed yet) | X1 |

## Rules that apply everywhere

- One question per screen.
- Choice rows carry no internal-term subtitle: never "Defer", "Time context", "Place", "Waiting For" or "Project". Dates appear as subtitles.
- The guided flow's own copy never says "project". The word is allowed elsewhere in the app.
- Answers are phrased as answers ("It's not worth keeping"). The filed message uses the verdict's name ("Capture discarded").
- Nothing is written before the flow ends. Leaving mid-flow leaves the Capture in the Inbox, unclarified. Back keeps the earlier answers.
- The Capture's own text is never rewritten (ADR-0023).

## Frame

<img src="screens/Main.png" width="260" alt="First question">

- **F1** Header "Clarify Inbox", "<k> of <n> clarified", progress bar. The screen opened from a single Inbox row keeps its own title and shows no counter.
- **F2** Card under the header. Before "Who does it?": eyebrow "Capture · <relative time>" and the Capture's raw title. From then on: eyebrow "Outcome" and the outcome. In a multi-Outcome pass: "<name> · <i> of <n>" or "Planning · <name>", with an optional note.
- **F3** Footer Back and Skip. Back returns to the previous question actually visited. Skip keeps the host's meaning. Hidden on the timer screens and the filed screen.
- **F4** The "everywhere" rules above.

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

## Writes

A multi-Outcome sitting writes everything at the end, in one transaction.

## Settings

<img src="screens/Settings.png" width="260" alt="Settings">

**G1** Section "CLARIFY · LAYOUT": "One question at a time" ("Jeeves asks, you answer.") and "All on one screen" ("Every field and destination together."). Guided is the default, and the preference syncs. Clarify Mode (1-1 / n-m) applies only to "All on one screen"; under it: "Today's 1-1 / n-m setting applies to “All on one screen”. Asking one question at a time, Jeeves always lets you name several outcomes." (The second sentence ships with P1.)

## Out of scope

**X1** A flow that plans and clarifies the whole, launched from a link in the planning Outcome's notes. Designed separately.

## Left to the builder

- Pickers behind "Pick a date", "From a date, or other hours", "Somewhere new", Priority, Due date, Folder and Labels: the existing ones.
- Wide screens: one centred column at phone width.
- Chips in S9 may wrap.
