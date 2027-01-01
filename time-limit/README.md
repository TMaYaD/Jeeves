# At the time limit

What happens when a Timeboxed Outcome reaches its limit: stopping the approach and trying another, carrying on, raising the estimate, what the rest of the day does, and how Estimates count it. Epic: [#44](https://github.com/TMaYaD/Jeeves/issues/44).

- **This file** is the specification. Section IDs (R, A, C, E, D, S) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. Names, times and figures in it are sample data.
- A [live canvas](https://claude.ai/code/artifact/36fb8aa8-a293-4b72-a6cc-fd949aac0ca3) exists for people. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins. This design builds on [Projects](../projects/README.md) and changes three of its sections (O3, O5, F).

## Who builds what

The product owner fills in the issues.

| Sections | Slice | Issue |
|---|---|---|
| E1–E4 | Raise an estimate with room for a whole Sprint | [#1808](https://github.com/TMaYaD/Jeeves/issues/1808) |
| E4, D2–D4 | Make room on the day for all of a raised estimate | [#1813](https://github.com/TMaYaD/Jeeves/issues/1813) |
| Not decided (10h) | Raise an estimate above 10 hours | [#1812](https://github.com/TMaYaD/Jeeves/issues/1812) |
| D1–D6 | Move later suggested times when any Outcome runs over | [#1809](https://github.com/TMaYaD/Jeeves/issues/1809) |
| A4, and O3 in Projects | Keep what comes next waiting when I add a step | [#1810](https://github.com/TMaYaD/Jeeves/issues/1810) |
| R1, A1–A7 | Stop an approach at its limit and try another | [#1811](https://github.com/TMaYaD/Jeeves/issues/1811) |
| R2 | Count a Timeboxed limit over the whole Outcome | [#1815](https://github.com/TMaYaD/Jeeves/issues/1815) |

C and S describe what is built and does not change.

## R Rules that apply everywhere

- **R1** **One approach is one Outcome.** Another approach is a new Outcome with its own estimate and its own limit. It is never a new next action on the same Outcome.
- **R2** **The limit counts all the time logged on the Outcome,** breaks included. Finishing or changing the next action does not start it again.
- **R3** **A Timeboxed Outcome differs in two things only:** how going over the limit is shown, and the first set of options when it is resolved ("Approach stopped" in place of "What is next?"). Everything else is the same as for any Outcome, in design and in code.
- **R4** **A stopped approach is done.** It was a test; it found something out, and the result decides the next step. It is not trashed, and Done has no extra mark for it.
- **R5** Jeeves notes and never blocks. Every path lets the user carry on. Nothing shows at the end of every Sprint.
- **R6** Red is only for a passed limit, and always has words with it. "Approach stopped" and "What is next?" are told apart by their heading, the crossed-out timer and the limit line, not by colour.
- **R7** Lines marked as Jeeves's are drawn from a pool. He speaks in the first person singular.
- **R8** At 320 dp with text at 130%, words wrap and are never cut, including the name typed in "Add next step". A sheet taller than the screen scrolls. Touch targets are at least 48 dp. Every sheet is announced by its heading, and the notices and messages are announced when they appear.
- **R9** A change that could not be saved uses the plain error of Projects, G12: "That change was not saved. Nothing was altered." / "Try again". The sheet has closed and nothing has changed ([screen](screens/Stop-Error.png)).

<img src="screens/Small-Gate.png" width="200" alt="Next sprint at 320 dp"> <img src="screens/Small-Stop.png" width="200" alt="Approach stopped at 320 dp"> <img src="screens/Small-Step.png" width="200" alt="Add next step at 320 dp"> <img src="screens/Small-Raise.png" width="200" alt="Raise the estimate at 320 dp"> <img src="screens/Small-Now.png" width="200" alt="Now at 320 dp">

## C Before this design: "Next sprint"

Built, and unchanged. It is shown here because every path starts from it.

<img src="screens/Gate-First.png" width="200" alt="The first Sprint past the limit"> <img src="screens/Gate-Later.png" width="200" alt="A later Sprint: the remark is firmer"> <img src="screens/Gate-Sure.png" width="200" alt="Another sprint, regardless, asks once more">

More screens: [An Outcome in two parts: the first Sprint of part 2 is already past the limit](screens/Gate-Split.png) · [The limit was passed by time logged by hand](screens/Gate-Hand.png).

- **C1** The sheet shows each time the user starts a Sprint past the limit: "Right ho" · "Another sprint, regardless" · "Raise the estimate…". Its words, the note at its foot included, stay as built.
- **C2** It does not matter how the limit was passed. Time logged by hand at Evening Shutdown shows nothing there; the next Sprint the user starts shows the sheet. The same holds for a later part of an Outcome that is split.
- **C3** "Another sprint, regardless" asks "Once more, sir, to be certain." / "Yes, another sprint" / "Never mind", starts the Sprint and leaves the estimate alone. Then D applies.

## A Approach stopped

<img src="screens/Main.png" width="200" alt="Approach stopped: what did it show?"> <img src="screens/Stop-Project.png" width="200" alt="Another approach, in no Project: the same question as after any Outcome"> <img src="screens/Stop-Step.png" width="200" alt="Add next step, with a tick for what comes next"> <img src="screens/Now-Today.png" width="200" alt="Back on Now: the stopped approach is done"> <img src="screens/Stop-Next.png" width="200" alt="Waiting: back on Now, with what comes next">

More screens: [After the firmer remark](screens/Stop-Later.png) · [In no Project, with no next action](screens/Stop-Plain.png) · [Several come next: a tick for each](screens/Stop-StepMany.png) · [Closed without an answer](screens/Stop-Closed.png) · [Nothing else planned, and it is done](screens/Now-AllDone.png) · [Nothing else planned, and it waits](screens/Now-Nothing.png).

- **A1 "Right ho"** does not start the Sprint. It opens "Approach stopped", in the frame of "What is next?" (Projects, F1). At the top: a crossed-out timer, the Outcome's name and "Limit 1h · logged 1h 22m". The next action is not shown, so an Outcome without one looks the same.
- **A2 Four answers:**
  - "Outcome achieved" / "It is done". One tap; the Outcome is Done.
  - "Another approach…" / "This one is done. Try a different one". See A3.
  - "Waiting on someone…" / "Say who". The Waiting For flow as it is.
  - "Defer…" / "Until a time, or to Someday/Maybe". In a Project: "Until a time, or all of Move house to Someday/Maybe", and it follows Projects, F4.
- **A3 "Another approach…"** is "Outcome achieved" and "Add next step" in one. It opens the ordinary "Add next step" sheet, and with no Project the ordinary Project sheet first (Projects, C1 and O3). "Add" makes the new Outcome and marks the stopped one done. "Cancel", or closing either sheet, changes nothing. The new Outcome goes to Next like any next step; its estimate and Timeboxed are set where every Outcome's are.
- **A4 What comes next.** When something unfinished starts after this Outcome, "Add next step" has a line with a tick for each: "Book the van starts after this". All are ticked at first. Ticked: it starts after the new Outcome too. Not ticked: its order stays as it is, so it can start once this Outcome is done. This is part of the sheet everywhere (Projects, O3).
- **A5 "Add next step"** stands apart under the answers, as on "What is next?" (Projects, F3). It does not finish this Outcome, and the question stays open.
- **A6 Closed without an answer:** nothing changes. No Sprint starts, and the next one shows "Next sprint" again. The sheet says so: "Close this without an answer and nothing changes."
- **A7 After an answer** the user is on Now, with the messages as built: "Stopped there. Next up: Draft the reference for Bingo". With nothing else planned: "All done for today!" when the Outcome is done, which includes "Another approach…", otherwise "Stopped there. Nothing else planned." The same holds when the Sprint was started from the Outcome's screen, or with no day open.

Jeeves's lines, A1: "That approach has had its time, sir." · "It has had the time you gave it, sir." · "Enough of that line, sir." Under each: "What did it show?"

## E Raise the estimate

<img src="screens/Raise-Opens.png" width="200" alt="It opens where a whole Sprint fits"> <img src="screens/Raise-Small.png" width="200" alt="Too small: it cannot be saved, and it says why">

- **E1** The sheet shows "Limit now" (1h) and "Logged so far" (1h 22m, breaks included).
- **E2 It opens on the first step that leaves room for a whole Sprint:** 2h here, since 1h 30m would leave 8m. Under it: "Leaves 38m for this approach". Any smaller step above the time logged can still be chosen.
- **E3 Not above the time logged:** "Save and start" is unavailable, and a plain line says "Must be more than the 1h 22m already logged."
- **E4 "Save and start"** saves the estimate, which is the limit from now on, and starts the Sprint. The limit strip goes, and the later suggested times move at once to fit the new estimate (D2–D4). "Cancel" returns to "Next sprint". The last line: "It is the limit from now on. I shall re-flow the rest of the day."

## D The rest of the day

<img src="screens/Now-Carried.png" width="200" alt="Carried on: two suggested times moved"> <img src="screens/Now-Any.png" width="200" alt="An Outcome that is not Timeboxed runs over: the same"> <img src="screens/Now-NoFit.png" width="200" alt="One no longer fits: the foot says so, and it stays in Plan">

More screens: [Nothing later had to move: no notice](screens/Now-Same.png).

- **D1 For every Outcome, Timeboxed or not:** when a Sprint starts and the Outcome's planned time is already used up, breaks included, the later suggested times make room, as on a calendar change. A Sprint that starts within the planned time and runs past it moves nothing. Saving a raised estimate moves them at once (E4).
- **D2** Times the user set never move. Nor do past tiles, or the one being worked on.
- **D3** Focus Mode stays quiet. Back on Now: "You carried on, sir, so I have moved two suggested times." (or "one suggested time.") / "Very good" / "Undo". When nothing moved there is no notice.
- **D4** An Outcome that no longer fits stays on Today's Plan. Its row in Plan says "30m has no free time today." with "Set the time", and the foot under the schedule counts it: "1 not on the schedule" / "Show in Plan".
- **Now has two tabs,** Plan and Schedule, in these pictures. [Wide windows and the keyboard](../wide-windows/README.md), N, says how they work.
- **D5** The notice is about the day. An estimate that is not Timeboxed is still exceeded without comment, and its Sprints are never red.
- **D6** A stopped approach's Sprints stay drawn as they ran, red past the limit. Its tile is an ordinary Done tile.

## S Estimates and the Estimate note

<img src="screens/Est-Two.png" width="200" alt="Estimates: each approach has its own row">

- **S1 Nothing changes.** Each approach is an Outcome, so each has its own row against its own estimate, and the period's figure and the Estimate note count it like any other. Neither speaks of limits.
- **S2 The rule,** as built: an Outcome counts when it is Done, has an estimate and has time logged. The figure is all their logged time, breaks included, against all their estimates.
- **S3 Worked example.** Three approaches to one goal, two of them stopped: 1h stopped at 1h 22m ("37% longer"), 1h stopped at 1h 10m ("17% longer"), 1h finished in 40m ("33% less time"). Together 3h 12m against 3h: "7% longer". The note stays quiet, as it speaks only above 20%.

The note itself looks as it does today, in a week with limits passed and in one without.

## Decisions

**2027-01-01**, while designing:

- One approach is one Outcome, and another approach needs its own estimate and limit (R1). This replaces the brief's "“Right ho” closes this approach, not the Outcome".
- So the limit counts the whole Outcome, not its current next action (R2). Built today: it starts again with each next action.
- A stopped approach is done, not trashed, and that is no exception to what Done means (R4).
- A Timeboxed Outcome differs only in how going over is shown and in the first options (R3). So there is no "More to do…", "For today" or "For later" on "Approach stopped", and the new Outcome goes through the ordinary flow (A3).
- Another approach needs a Project, and the app asks for its name as it does for any next step (A3).
- "Add next step" keeps what comes next waiting, with a tick in the sheet and not a question of its own (A4).
- "Add next step" opened from an Outcome does not say "Starts after" that Outcome. It is implied (Projects, O3).
- "Add next step" stays on "Approach stopped" (A5). The brief suggested leaving it out.
- Later suggested times move for every Outcome that runs over (D1). Built today: only for a Timeboxed one. The day is as late either way.
- They move only when the planned time is already used up as a Sprint starts (D1). Otherwise an Outcome planned at 10 minutes would move the day with its first Sprint of 20.
- Estimates keep their rule (S1). The brief asked for a new one because one Outcome could hold several approaches; now it cannot.
- "Raise the estimate" opens where a whole Sprint fits, not on the first step above the time logged, which could leave only minutes (E2). Its button says "Save and start", because that is what it does (E4).
- "We gave it the time we agreed, sir." goes: Jeeves speaks for himself only (A1). The question under his line becomes "What did it show?"
- After an answer the user is on Now, as built (A7). The brief says Focus Mode moves on.

**2027-01-01**, from [Wide windows and the keyboard](../wide-windows/README.md):

- Now on a phone has the tabs Plan and Schedule, and the "Not wholly placed" tray goes (D4). Nothing about when times move has changed (D1–D3).

The brief's open questions: 1 and 5 (For today, For later, and where the new tile goes) no longer arise. 2 is A5. 3 (an approach with no name) no longer arises, since the Outcome has one. 4 is S.

## What this changes in the issues

| Issue says | The design says |
|---|---|
| [#1784](https://github.com/TMaYaD/Jeeves/issues/1784): a next action can end as "Stopped at the limit", and the limit counts the current next action | The limit counts the Outcome (R2). No next action ends that way from now on; those already recorded keep their words (Projects, O5) |
| [#1339](https://github.com/TMaYaD/Jeeves/issues/1339): "Add next step" as Projects had it | No "Starts after" line when opened from an Outcome, and a tick for what comes next (A4; Projects, O3) |
| [#1338](https://github.com/TMaYaD/Jeeves/issues/1338): "What is next?" | Unchanged. "Approach stopped" shares its frame and all but one answer (A2) |
| [#49](https://github.com/TMaYaD/Jeeves/issues/49), built: "More to do" puts a new next action on the same Outcome | "Another approach…" (A3) |
| [#1117](https://github.com/TMaYaD/Jeeves/issues/1117), built: only a Timeboxed Outcome moves the day | Every Outcome does (D1). This goes beyond the brief |
| [#1118](https://github.com/TMaYaD/Jeeves/issues/1118), built: the sheet opens on the first step above the time logged | It opens where a whole Sprint fits (E2) |

On `main`:

- `CONTEXT.md`, **Timeboxed**: "The limit counts the time logged on the current next action" becomes the time logged on the Outcome. **Next action**: it no longer ends as "Stopped at the limit".
- `docs/REQUIREMENTS.md`, Timeboxed: the limit is measured on the Outcome, "Right ho" leads to "Approach stopped" as here, and later suggested times move for every Outcome.

## Not decided

- **An Outcome with no estimate that runs long.** Suggested: its planned time is the default the day already gives it, and D1 applies from there.
- **The estimate is at the top of its steps (10h) and the time logged is above that.** Suggested: "Save and start" stays unavailable with the line of E3, and "More" is unavailable too. Carrying on regardless and stopping both still work.
- **No step leaves room for a whole Sprint, but one is above the time logged.** Suggested: the sheet opens on the highest step.
- **Outcomes already past a limit when this ships.** Time logged on earlier next actions begins to count, so some will be past their limit at once. Suggested: accept it; the next Sprint shows "Next sprint", which never blocks.

## Out of scope

- "Next sprint" and the limit strip in Focus Mode, which are built.
- Any prompt at the end of every Sprint, and any warning for an estimate that is not Timeboxed.
- The rest of Statistics and Estimates, and the empty Estimates page.
- The Evening Shutdown screens, wide layouts and a dark theme.
