# Guided clarify

Clarifying a Capture by answering one question at a time, and correcting its text. Tracking issues: [#1186](https://github.com/TMaYaD/Jeeves/issues/1186), and [#1829](https://github.com/TMaYaD/Jeeves/issues/1829) for D and E.

- **This file** is the specification: every rule and every string. Section IDs (F, D, E, S, P, G, B, X) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. `source/Main.dc.html` is a small state machine that holds the exact behaviour of the questions. Sample names, dates and pre-filled answers in it are prototype data, not defaults.
- A [live canvas](https://claude.ai/artifact/JrRo6NaGYNAVSqeePUidsy) exists for people; it shows the questions as first approved, without D and E. The [canvas with D and E](https://claude.ai/code/artifact/fab49e20-05cb-4e92-baec-92492f62c343) is private. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins.

## Who builds what

| Sections | Slice | Issue |
|---|---|---|
| F1–F4, S1–S9, S13–S15, G1, B1–B3 | Clarify a Capture through guided questions, one at a time | [#1186](https://github.com/TMaYaD/Jeeves/issues/1186) |
| S9a, S10, S11, S12 | Do a two-minute Capture on the spot, with a two-minute timer | [#1383](https://github.com/TMaYaD/Jeeves/issues/1383) |
| S6a | Put a Capture out of the way until later today | [#1384](https://github.com/TMaYaD/Jeeves/issues/1384) |
| P1, P2, P3 (first two choices), P4, P6, P7 | Clarify one Capture into several Outcomes, in order or in any order | [#1385](https://github.com/TMaYaD/Jeeves/issues/1385) |
| P3c, P5 | Plan a tangled set of Outcomes first, and clarify the rest later | [#1386](https://github.com/TMaYaD/Jeeves/issues/1386) |
| E1–E7, E8 (without the E key), F2, F4, G1 | Correct the text of a Capture while clarifying it | [#1829](https://github.com/TMaYaD/Jeeves/issues/1829) |
| D1–D5, D6 and D7 (on a phone), E5, F1 and F3 (a single Capture) | Open a Capture on its own page and correct it there | [#1863](https://github.com/TMaYaD/Jeeves/issues/1863) |
| D1, D4–D8 (in a wide window) | Clarify a Capture beside the Inbox | [#1842](https://github.com/TMaYaD/Jeeves/issues/1842) |
| D1 (Search, in a wide window) | Keep the search results beside what I open | [#1836](https://github.com/TMaYaD/Jeeves/issues/1836) |
| E2 (in a wide ritual) | See every Capture while I process my Inbox in a ritual | [#1852](https://github.com/TMaYaD/Jeeves/issues/1852) |
| E8 (the keys) | Do a ritual from the keyboard | [#1855](https://github.com/TMaYaD/Jeeves/issues/1855) |
| X1 (not designed yet) | Plan and clarify a Project from its planning Outcome | [#1387](https://github.com/TMaYaD/Jeeves/issues/1387) |

## F4 Rules that apply everywhere

- One question per screen.
- Choice rows carry no internal-term subtitle: never "Defer", "Time context", "Place", "Waiting For" or "Project". Dates appear as subtitles.
- The guided flow's own copy never says "project". The word is allowed elsewhere in the app. One exception since 2026-12-30: P2 may say it (see [Decisions](#decisions)).
- Answers are phrased as answers ("It's not worth keeping"). The filed message uses the verdict's name ("Capture discarded").
- Nothing is written before the flow ends. Leaving mid-flow leaves the Capture in the Inbox, unclarified. Back keeps the earlier answers.
- Clarifying never rewrites the Capture's own text (ADR-0023). What is typed for an Outcome stays with the Outcome. Only the user, on the Capture's page (D2) or with "Edit text" (E), corrects a Capture. Correcting it does not clarify it.

## Frame

<img src="screens/Main.png" width="260" alt="First question">

- **F1** Header "Clarify Inbox", "<k> of <n> clarified", progress bar. The questions for a single Capture, started from its page (D), have the title "Clarify" with a Back arrow, and no counter.
- **F2** Card under the header. Before "Who does it?": eyebrow "Capture · <relative time>", "Edit text" (E), the Capture's title and its notes (E2). A Capture merged from several shows every text, each with its date ([Merge two into one](../merge-two/README.md), T2, T3). From then on: eyebrow "Outcome" and the outcome. In a multi-Outcome pass: "<name> · <i> of <n>" or "Planning · <name>", with an optional note.
- **F3** Footer Back and Skip. Back returns to the previous question actually visited. From the first question of a single Capture, Back returns to its page (D6). Skip keeps the host's meaning, and is not there for a single Capture. Hidden on the timer screens and the filed screen.
- **F4** The rules that apply everywhere, above.

## D The Capture's page

<img src="screens/Capture-Page.png" width="200" alt="A tap in the Inbox opens the Capture itself, not the questions"> <img src="screens/Capture-Title.png" width="200" alt="Tap the title or the notes to change them there, as on an Outcome"> <img src="screens/Capture-Saved.png" width="200" alt="Leaving the field saves it. Clarify starts the questions"> <img src="screens/Capture-Clarify.png" width="200" alt="After Clarify. Back returns to the Capture">

<img src="screens/Inbox-Wide.png" width="560" alt="Beside the Inbox a Capture opens the same way. Clarify is where an Outcome has Start"> <img src="screens/Inbox-Wide-Title.png" width="560" alt="E, or a click, puts the cursor in the title"> <img src="screens/Inbox-Wide-Clarify.png" width="560" alt="After Clarify. Back, or Esc, returns to the Capture">

More screens: [No notes](screens/Page-Empty.png) · [Typing notes](screens/Page-Notes.png) · [A long Capture that another app sent](screens/Page-Long.png) · [Changing a long title shows all of it](screens/Page-Long-Title.png) · [Could not save](screens/Page-Error.png) · [Clarified on another device](screens/Page-Clarified.png) · [320 dp with text at 130%](screens/Small-Page.png) · [the same, with the keyboard open](screens/Small-Page-Title.png) · [Wide: a long Capture](screens/Inbox-Wide-Long.png) · [Wide: clarified on another device while it was open](screens/Inbox-Wide-Gone.png) · [Wide, with "All on one screen"](screens/Inbox-Wide-Form.png) · [840 with the sidebar folded: the page](screens/Inbox-Mid-Page.png) · [and the questions](screens/Inbox-Mid-Clarify.png) · [Wide: the ⋮ menu](screens/Inbox-Wide-Menu.png) · [`?` on a Capture](screens/Keys-Capture.png).

- **D1 Opening.** Choosing one Capture, in the Inbox or in Search, opens its page and not the questions. "Clarify all", the Inbox's "Clarify" and the rituals still go straight to the questions. From top to bottom: Back; "Captured <date>" above the title; the Capture button; where it came from, if another app sent it ("From <app>" and its link, as today); "NOTES" and the notes; and "Clarify".
- **D2 Editing in place.** The title and the notes are changed where they stand, like an Outcome's: a tap puts the cursor there, and a blue line under the field marks it. Nothing moves. With no notes, "Add notes" stands in their place.
- **D3 Saving.** Leaving the field, leaving the page or pressing "Clarify" saves. There is no message. A title left blank, or with only spaces, goes back to the last one. Saving follows E5.
- **D4 "Clarify"** starts the questions or, with "All on one screen", the fields. On a phone it is at the bottom, and above the keyboard while typing. In a wide window it is in the title bar, where an Outcome has Start.
- **D5 Long text.** The title stops after three lines, with "Show all" under it ("Show less" closes it); with the cursor in it, all of it shows. Notes are never cut. The page scrolls, and "Clarify" stays.
- **D6 The questions, or the fields, of a single Capture** have the same card and "Edit text" as everywhere (E). Back from the first one, or Esc in a wide window, returns to the page. In a wide window Back is an arrow in place of ×, "Edit text" is in the title bar beside ⋮ (an icon with a name at 840), and the notes are under the title bar, above the question or the fields.
- **D7 When something goes wrong:**

| What happened | What the page shows |
|---|---|
| It could not be saved | "Could not save." / "Try again", under the title bar. The text stays as typed |
| Clarified on another device | "It was clarified on another device." It can be read, not changed. On a phone "Back to Inbox" takes the place of "Clarify"; in a wide window "Clarify" goes, the Capture leaves the list, and it stays open until another is chosen |
| Removed on another device | The same, with "It was removed on another device." |
| Either of these, with text typed and not saved | The text stays as typed and can be copied, with the words of E7 |

- **D8 The ⋮ menu,** in a wide window, has "Clarify", "Merge with…" and "Discard Capture". "Merge with…" is in [Merge two into one](../merge-two/README.md), M1. "Discard Capture" does what "It's not worth keeping" does (S1), and says "Capture discarded". It does not ask first, as the answer does not. During the questions the menu has only "Merge with…" and "Discard Capture", and once the Capture is clarified or removed elsewhere there is no ⋮. On a phone the menu has only "Merge with…": "Clarify" and then "It's not worth keeping" discards it. "Clarify all" and the rituals have the same menu while the card shows the Capture, which most pictures here do not show.

## E Edit text

<img src="screens/Card-Typo.png" width="200" alt="The card has Edit text, and shows the notes"> <img src="screens/Editor.png" width="200" alt="Edit Capture: a sheet above the keyboard, in the title"> <img src="screens/Card-Saved.png" width="200" alt="Saved: the same question, with the corrected text">

<img src="screens/Ritual-Wide-Editor.png" width="560" alt="In a ritual: the same card and the same editor"> <img src="screens/Ritual-Wide-Saved.png" width="560" alt="Saved: the list on the left has the corrected text too">

<img src="screens/Form-Before.png" width="200" alt="All on one screen: the Capture gets its own card above the Outcome's fields"> <img src="screens/Form-Follows.png" width="200" alt="Saved: a title you had not touched follows the Capture"> <img src="screens/Form-Kept.png" width="200" alt="Saved: a title you had typed stays as you typed it"> <img src="screens/Several-Outcomes.png" width="200" alt="Several Outcomes from one Capture: the same card">

More screens: [Long text in the card](screens/Card-Long.png) · [after "Show all"](screens/Card-Long-Open.png) · [While an answer is being saved](screens/Card-Busy.png) · [In the notes](screens/Sheet-Notes.png) · [No title](screens/Sheet-Blank.png) · [Could not save](screens/Sheet-Error.png) · [Clarified or removed on another device](screens/Sheet-Gone.png) · [Long text in the sheet](screens/Sheet-Long.png) · [320 dp with text at 130%: the card](screens/Small-Card.png) · [and the sheet](screens/Small-Sheet.png) · [Tab reaches "Edit text"](screens/Ritual-Wide-Focus.png) · [840 in a ritual](screens/Ritual-Mid-Card.png) · [`?` on a question](screens/Keys-Question.png).

- **E1 The button** "Edit text", with a pencil, is in the Capture's card on every clarify screen that shows the Capture: both layouts, several Outcomes, and the rituals. Screen readers hear "Edit text of the Capture". It is not there once the card shows the Outcome (Back returns to the Capture), nor when an existing Outcome is clarified again. While an answer is being saved it is unavailable, like everything else on the screen.
- **E2 The card** shows at most three lines of title and two of notes. When either is cut, "Show all" opens the card, which then scrolls with the question, and "Show less" closes it. At 320 dp with text at 130% "Edit text" goes under the line with the age. In a wide ritual the card stays white, and its line "Captured <date>" is above the title.
- **E3 "All on one screen"** shows the same card above the Outcome's fields. With several Outcomes it takes the place of the "CAPTURE" box.
- **E4 The editor** is headed "Edit Capture" and has "Title", "Notes (optional)", "Cancel" and "Save". It opens with the cursor at the end of the title. On a phone it is a sheet from the bottom, above the keyboard. In a wide window it opens beside the Capture (L9 of [Wide windows](../wide-windows/README.md)). Long text scrolls in its field, and the buttons stay. In the notes Enter starts a new line.
- **E5 Saving** writes only the fields that were changed, and the latest save wins. The Capture stays in the Inbox, in its place, with its time, Labels, Folder, Area and source. The user is back at the same question. There is no message: the corrected text shows in the card, and in the list beside it. The old text is not kept.
- **E6 What the Outcome's fields do.** A field that still has the Capture's old text takes the new text. A field the user changed stays as it is. This includes the notes that "Add notes" (S2) takes from the Capture.
- **E7 When it cannot be saved:**

| What happened | What the editor shows |
|---|---|
| The title is blank or only spaces | "A Capture needs a title." under the field, and "Save" is unavailable |
| Saving failed | "Could not save. Try again." The editor stays open with the text |
| Clarified on another device | "This Capture was clarified on another device, so this cannot be saved. You can still copy your text." The text stays, and "Close" takes the place of both buttons |
| Removed on another device | The same, with "removed" for "clarified" |

- **E8 Leaving and keys.** "Cancel", Back and Esc discard without asking. Once something is typed, a tap outside does nothing. On the questions E opens the editor; on the Capture's page it puts the cursor in the title. ⌘Enter (Ctrl on Windows and Linux) is "Save" in the editor and "Clarify" on the page. `?` lists both.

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

A check mark and one of: "Filed to Next Action", "Filed to Waiting For", "Filed to Someday", "Filed as Already done", "Made a Habit", "Capture discarded", "Added to the Outcome". Sub "The next Capture follows straight away." About one second, or a tap. For a single Capture it returns to the Inbox.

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

**G1** Section "CLARIFY · LAYOUT": "One question at a time" ("Jeeves asks, you answer.") and "All on one screen" ("Every field and destination together."), which shows the Capture above its fields (E3). Guided is the default, and the preference syncs. Clarify Mode (1-1 / n-m) applies only to "All on one screen"; under it: "Today's 1-1 / n-m setting applies to “All on one screen”. Asking one question at a time, Jeeves always lets you name several outcomes." (The second sentence ships with P1.)

## B Left to the builder

- **B1** Pickers behind "Pick a date", "From a date, or other hours", "Somewhere new", Priority, Due date, Folder and Labels: the existing ones.
- **B2** Wide screens: [Wide windows and the keyboard](../wide-windows/README.md), I and R.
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

**2027-01-02**, by the board, for [#1829](https://github.com/TMaYaD/Jeeves/issues/1829):

- One Capture, opened outside a ritual and "Clarify all", opens its own page. It is edited in place like an Outcome, and a button starts clarifying (D1, D2, D4).
- The editor is a sheet on a phone and opens beside the Capture in a wide window (E4). It is headed "Edit Capture"; its button says "Edit text".
- The card shows at most two lines of notes, and three of title with "Show all" (E2).
- The ⋮ menu of a Capture has "Clarify" and "Discard Capture" (D8).
- If the Capture is clarified or removed on another device during the edit, the editor stays open, says so and keeps the text (E7). The brief suggested closing it.

**2027-01-02**, by the designer, for the same issue. Merging this design confirms them. Those most worth a look:

- The page saves on leaving a field (D3), while the editor has "Save" and "Cancel" (E4). The brief rejected saving on leaving for the clarify screen, where an Outcome's title could replace the Capture's. The page has no Outcome fields, so it works like an Outcome's.
- Search opens the page too (D1).
- No "Edit text" once the card shows the Outcome (E1).
- "Cancel", Back and Esc discard without asking (E8).
- Two devices: only changed fields are written, and the latest save wins (E5).
- "Phone" and "wide window" mean the size of the window, never the platform.

**2027-01-02**, from [Merge two into one](../merge-two/README.md):

- The card shows every text of a Capture merged from several (F2).
- The ⋮ menu of a Capture has "Merge with…", and is there on a phone too (D8). This adds to the decision above.

## What this changes in the issues

| Issue | What the design means for it |
|---|---|
| [#1186](https://github.com/TMaYaD/Jeeves/issues/1186): the "Design" section of its description | Replaced by this design |
| [#1385](https://github.com/TMaYaD/Jeeves/issues/1385) | Written with the two changes of 2026-12-30 to P2 and P6 |
| [#1305](https://github.com/TMaYaD/Jeeves/issues/1305): a Sublist can be chosen when clarifying to Someday | S14 gets a "Sublist" row after Labels, only when the destination is Someday/Maybe |
| [#1175](https://github.com/TMaYaD/Jeeves/issues/1175), [#1176](https://github.com/TMaYaD/Jeeves/issues/1176): people from the phone's contacts | S13 uses the same Waiting For picker, so they apply there too |
| [#1170](https://github.com/TMaYaD/Jeeves/issues/1170): the running Sprint in the Ceremony shell | Its indicator stays visible beside the two-minute timer (S11) and does not merge with it |
| [#1246](https://github.com/TMaYaD/Jeeves/issues/1246): the number of Priority levels | The Priority row in S14 uses the shared picker, so it offers the new levels |

For [#1829](https://github.com/TMaYaD/Jeeves/issues/1829):

| Issue | What the design means for it |
|---|---|
| [#1829](https://github.com/TMaYaD/Jeeves/issues/1829): "Edit text" on the screen that an Inbox row opens | An Inbox row opens the Capture's page, edited in place (D). Its scope grows by that page, in Search too |
| [#1829](https://github.com/TMaYaD/Jeeves/issues/1829): "Cancelling or going back without saving changes nothing" | True of the editor (E8). On the page, going back saves (D3) |
| [#1842](https://github.com/TMaYaD/Jeeves/issues/1842): choosing a Capture opens its questions beside the list | It opens its page, and "Clarify" opens the questions (D1, D4). A long title stops after three lines there |
| [#1852](https://github.com/TMaYaD/Jeeves/issues/1852): the questions beside the list in a ritual | The card has "Edit text", the notes, and its "Captured" line above the title (E2) |
| [#1855](https://github.com/TMaYaD/Jeeves/issues/1855): the keys of the questions | E is new (E8) |
| [#1827](https://github.com/TMaYaD/Jeeves/issues/1827): the same correction in the vault folder | No change. Neither waits for the other |

[Wide windows and the keyboard](../wide-windows/README.md) is changed in the same pull request: I1, I2, R2, K2, and four pictures.

On `main`:

- `docs/REQUIREMENTS.md`: the user can correct a Capture, and clarifying still cannot. An Inbox row and a Search result open the Capture's page. "Edits to a removed item are dropped" gets an exception: text typed for a Capture that was clarified or removed elsewhere stays on the screen to be copied. Nothing is written, as today.
- `docs/DESIGN.md`: the Capture's page, the card and the editor, and Search ("Capture → clarify").
- `CONTEXT.md`, Capture: the user can correct a Capture; clarification never rewrites it.
- ADR-0023 still holds: it is about clarifying. Whether it needs a note is the board's choice.

## Not decided

Nothing.

## Out of scope

**X1** A flow that plans and clarifies the whole, launched from a link in the planning Outcome's notes. Designed separately.
