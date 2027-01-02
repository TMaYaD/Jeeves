# Merge two into one

Two Outcomes, two Captures or two Habits become one: find the other one, settle what differs on one page, and confirm. Design issue: [#1860](https://github.com/TMaYaD/Jeeves/issues/1860).

- **This file** is the specification. Section IDs (M, F, P, C, R, S, O, T, H, X, L) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. `source/Merge-Try.dc.html` works, and holds the exact behaviour of P2 to P5. Names, dates and counts are sample data.
- The [canvas](https://claude.ai/code/artifact/233c4c58-b747-4218-92da-e5769afddfcb) is private. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins. What a merge does to the data is in [#1860](https://github.com/TMaYaD/Jeeves/issues/1860). This design builds on [Wide windows and the keyboard](../wide-windows/README.md), [Guided clarify](../guided-clarify/README.md) and [Projects](../projects/README.md), and changes something in each (see [What this changes](#what-this-changes-in-the-issues)).

"Phone" and "wide window" mean the size of the window, never the platform.

## Who builds what

| Sections | Slice | Issue |
|---|---|---|
| M1, M2, F, P, C, R1, O, X, L | Merge two Outcomes into one | [#1864](https://github.com/TMaYaD/Jeeves/issues/1864) |
| M3, S | Merge several selected Outcomes, two at a time | [#1865](https://github.com/TMaYaD/Jeeves/issues/1865) |
| M1, T, and F, P, C, R1, X and L for Captures | Merge two Captures in the Inbox | [#1866](https://github.com/TMaYaD/Jeeves/issues/1866) |
| M1, H, and F, P, C, R1, X and L for Habits | Merge two Habits into one | [#1867](https://github.com/TMaYaD/Jeeves/issues/1867) |

## M Where a merge starts

<img src="screens/Main.png" width="200" alt="“Merge with…” in the menu of an Outcome"> <img src="screens/Capture-Menu.png" width="200" alt="“Merge with…” in the menu of a Capture"> <img src="screens/Habit-Menu.png" width="200" alt="“Merge with…” in the menu of a Habit"> <img src="screens/Series-Select.png" width="200" alt="Three selected in Next: Merge is the last word in the bar">

More screens: [In Clarify all: the same menu, on the Capture in front of you](screens/Capture-All-Menu.png) · [One selected: there is no Merge, as it takes two](screens/Series-One.png).

- **M1 "Merge with…"** is in the ⋮ menu of an Outcome, of a Habit (after Pause and Archive), and of a Capture: on its own page (D8 of [Guided clarify](../guided-clarify/README.md)) and while its questions are asked, in "Clarify all", Daily Planning and the Weekly Review too. In a wide window a Capture's menu is "Clarify", "Merge with…" and "Discard Capture"; on a phone it has only "Merge with…". It is not there once the card shows the Outcome. It opens F.
- **M2 A row's menu** has it too, after "Labels…" and with no key (L9 of [Wide windows](../wide-windows/README.md)).
- **M3 The selection bar** of an Outcome list has "Merge" last, and only when two or more are selected. On a phone the bar has two lines: the count with × and "Select all", and below them Folder, Project, Labels, Status, Merge. Choosing it skips F: two open P, three or more start a series (S).

## F Finding the other one

<img src="screens/Find-All.png" width="200" alt="Before you type: every other Outcome, newest first"> <img src="screens/Find-Typed.png" width="200" alt="Typing finds it. Done Outcomes come last, under their own heading"> <img src="screens/Find-Same.png" width="200" alt="Two with the same title: the list, the Folder and the date tell them apart"> <img src="screens/Habit-Find.png" width="200" alt="Every other Habit, newest first. Archived ones come last">

More screens: [Nothing found](screens/Find-None.png) · [The only Outcome in Jeeves](screens/Find-Only.png) · [Only Captures in the Inbox are offered](screens/Capture-Find.png) · [The only Capture in the Inbox](screens/Capture-Only.png).

- **F1 The sheet** is headed "Merge “Call the plumber” with…", and under it "The two become one. Next you choose which one stays." The cursor is in the field: "Find an Outcome", "Find a Capture" or "Find a Habit".
- **F2 Before anything is typed** it lists all others of that kind, newest first. It never claims that two are alike. The one it started from is not in the list, nor is an Outcome in Trash, nor a Capture that is no longer in the Inbox.
- **F3 Typing** looks in titles and notes and marks the letters found. Found only in the notes, the words around it show under the title.
- **F4 Order.** Open Outcomes, then "Done". Habits, paused ones included, then "Archived". The headings "Open" and "Done" show once something is typed; before that the done ones follow the open ones under "Done".
- **F5 Each row** has a second line to tell two with the same title apart:

| Kind | Second line |
|---|---|
| Outcome | Its list ("Next", "Someday/Maybe", "Waiting for Biffy"), or its Project, or "Done 14 Oct"; its Folder; the date it was made |
| Capture | The date and time |
| Habit | Its repeat rule and target, its Area, "Paused", the date it was made |

- **F6 Choosing a row** opens P. Nothing is merged yet.
- **F7 Nothing to choose:**

| When | Words |
|---|---|
| No Outcome found | "No Outcome has “plunger” in its title or notes." / "One in Trash can be merged after you restore it." |
| No Capture found | "No Capture in the Inbox has “plunger” in it." |
| No Habit found | "No Habit has “plunger” in its title or notes." |
| The only one | "This is your only Outcome.", "This is the only Capture in the Inbox." or "This is your only Habit." / "There is nothing to merge it with yet." |

## P The page of differences

<img src="screens/Merge-One.png" width="200" alt="The usual merge: only the time estimate differs"> <img src="screens/Merge-Few.png" width="200" alt="Some things differ. What only one of them has is one line each, under “Also kept”"> <img src="screens/Merge-Nothing.png" width="200" alt="Nothing differs: the page still asks which one stays"> <img src="screens/Merge-All.png" width="200" alt="Everything differs: the same page, longer">

More screens: [Try it: choose the other one, and the rest follows](screens/Merge-Try.png) · [Two with the same title](screens/Merge-Same.png) · [Two long titles: in full, never cut](screens/Merge-Long.png) · [Two long notes with the keyboard open: the field grows to the space there is, then scrolls](screens/Merge-Keyboard.png).

One page for all three kinds: "Merge two Outcomes", "Merge two Captures" or "Merge two Habits". From top to bottom:

- **P1 "Which one stays?"** Both, numbered 1 and 2, with the line that tells them apart. One says "Stays", the other "Goes". The one the user started from is 1 and stays at first; from a selection it is the first in the list. Choosing the other one changes it. The numbers stay where they are.
- **P2 "Title"** is a field with the title of the one that stays. It follows that choice until the user types in it.
- **P3 Only what differs** is shown, each under its name with both values to choose from. Every value has the number of the one it comes from. Short values stand side by side, long ones one below the other. Nothing but the title and the notes can be typed here.
- **P4 Selected first** is the value of the one that stays. Exceptions: the larger time estimate, "Open" (O1) and "Active" (H2). When the other one is chosen to stay, the values follow, except those exceptions and whatever the user chose by hand.
- **P5 "Also kept".** A value only one of the two has is one line with a tick, such as "Due 9 Jan" or "Low energy". Without its tick the result does not get it.
- **P6 "Notes".** When both have notes, one field holds both, those of the one that stays first, with an empty line between them, and under it "Both, one below the other. Change them as you like." Notes that only one has are a line under "Also kept": "Notes: " and their first words. Once the user has typed in the field, changing which one stays no longer changes its order.
- **P7 "What else changes"** names everything the merge alters that is not a choice (O3–O7, H3–H5). It is there only when there is something to say, and it changes with the choices above it.
- **P8 "Kept from both"** names what is never a choice:

| Kind | Words |
|---|---|
| Outcome | "Logged time, History, Labels and what each was captured from." With "People" after "Labels" when either waits for one |
| Capture | "Both texts, with their pictures, Labels and where they came from. The date is the earlier one." |
| Habit | "Check-ins, pauses, logged time and Labels." |

- **P9 Nothing differs.** The page is not skipped. It has P1 and the title, then "Nothing else differs."
- **P10 "Merge…"** stays at the bottom while the page scrolls, and opens C. While typing on a phone the keyboard covers it.
- **P11 Leaving** with ×, Back or Esc merges nothing and asks nothing. Screen readers hear × as "Close, nothing is merged".
- **P12 Said, not only shown.** The chosen one has a filled ring, a heavier text and a border, and the cards say "Stays" and "Goes", so nothing depends on colour or on left and right. Each group is a set of radio buttons with its name. A screen reader hears where a value comes from: "1h, from Ring the plumber about the leak". Targets are at least 48 high.

## C The confirmation

<img src="screens/Confirm.png" width="200" alt="It always asks: the one that goes, by name, and “This cannot be undone.”"> <img src="screens/Confirm-Same.png" width="200" alt="The same title: the confirmation adds the list and the date"> <img src="screens/Capture-Confirm.png" width="200" alt="It says what goes, and that its text stays"> <img src="screens/Habit-Confirm.png" width="200" alt="The same confirmation">

More screens: [It names them in full as well](screens/Confirm-Long.png).

- **C1 It always asks,** also when nothing differs and for each merge of a series. It is a box over the page, with "Cancel" and "Merge". "Cancel" returns to the page with every choice as it was.
- **C2 The words.** The heading has the title the result will have, and the one that goes is named by its own.

| When | Words |
|---|---|
| Outcomes, Habits | "Merge into “Call the plumber”?" / "“Ring the plumber about the leak” goes, and so do the values you did not choose. This cannot be undone." |
| Nothing else differs | The same without "and so do the values you did not choose": "“Ring the plumber about the leak” goes. This cannot be undone." |
| Two Outcomes with the same title | "The other “Call the plumber”, in Someday/Maybe since 2 Nov, goes, and so do the values you did not choose. This cannot be undone." A done one: "done on 14 Oct" |
| Two Habits with the same title | The same, with "made on 30 Dec" |
| Captures | "Merge into “Is the cellar damp or is it me”?" / "“The cellar smells. Ask someone” goes. Its text stays with this one. This cannot be undone." With the same title: "The other “…”, captured today at 7:50 AM, goes." |

- **C3 "Cancel" has the keyboard first,** so that Enter never merges by accident.

## R After the merge

<img src="screens/Result.png" width="200" alt="Merged: the Outcome that stays, and what became of the other"> <img src="screens/Capture-Result.png" width="200" alt="Merged: the Capture that stays, with both texts"> <img src="screens/Habit-Result.png" width="200" alt="Merged: the Habit that stays, with the new streak">

- **R1 The user is where the merge started,** now with the result: on its page, or at the questions (T6). A line at the top says "“Ring the plumber about the leak” is now part of this Outcome." ("this Capture", "this Habit"). It has × and no Undo, and goes when the page is left. Screen readers hear it. Back goes where Back went before the merge. A series ends on the list instead (S4).

## S Three or more

<img src="screens/Series-First.png" width="200" alt="The first two in the order of the list, and what comes after them"> <img src="screens/Series-Second.png" width="200" alt="The second page: one side is the result of the first"> <img src="screens/Series-End.png" width="200" alt="All three are one: back on the list"> <img src="screens/Series-Stop.png" width="200" alt="Stopped after the first: back on the list, and what stayed as it was">

More screens: [Each merge has its own confirmation](screens/Series-Confirm.png).

- **S1 One merge after another.** The first two in the order of the list, then the result with the next. Each has its own page and its own confirmation.
- **S2 How many remain.** Above the title "Merge 1 of 2", and under it "Then “Sort out the leak”." With more to come: "Then “Sort out the leak” and 2 more." The last page has no such line.
- **S3 A later page** opens as soon as a merge is confirmed, with "“Ring the plumber about the leak” is now part of “Call the plumber”." The result is 1, stays at first, and its second line begins "Two merged into one just now" ("Three merged…" after that).
- **S4 The end.** Back on the list, with "“Ring the plumber about the leak” and “Sort out the leak” are now part of “Call the plumber”." and nothing selected. From four on: "“Ring the plumber about the leak” and 2 more are now part of “Call the plumber”."
- **S5 Stopping partway** with ×, Back or Esc asks nothing. Confirmed merges stay. The list says both: "“Ring the plumber about the leak” is now part of “Call the plumber”. “Sort out the leak” is as it was." With several left: "“Sort out the leak” and 1 more are as they were." The selection is cleared. Stopped before the first merge, there is no line and the selection stays.
- **S6** Two selected are one merge: no "Merge 1 of 1". It ends on the list like a series.

## O Outcomes

<img src="screens/Merge-Done.png" width="200" alt="One open, one done: Open is selected first"> <img src="screens/Merge-Ties.png" width="200" alt="Both in one Project: the ties that go are named first"> <img src="screens/Merge-Focus.png" width="200" alt="A Focus is running on one of them"> <img src="screens/Merge-Done-Focus.png" width="200" alt="Done is chosen while a Focus runs on one of them">

- **O1 What can differ,** in this order: "Open or done" ("Open" / "Done 29 Dec"), "List" ("Next" / "Someday/Maybe", with the Sublist), "Project", "Next action", "Priority", "Energy", "Time estimate", "Folder", "Area", "Place", "Time", "Due date", "Notes". "Open" is selected first. Two done ones differ in the date, and the page shows both. Timeboxed goes with its estimate: "2h · Timeboxed".
- **O2 No "List"** when the result is done, or is in a Project: an Outcome goes where its Project is (C5 of [Projects](../projects/README.md)).
- **O3 Next action.** Under the two: "The other goes to History as Abandoned."
- **O4 Two Projects.** Under them, for the one that is left: "Leaving Aunt Agatha’s visit cuts its ties there: “Send the programme” no longer starts after this." Without ties there is no such line.
- **O5 Two in one Project** keep the ties of both. Those that go are named first, one line each:

| Tie | Words |
|---|---|
| Between the two | "“Hire the village hall” starts after “Book the hall for the concert”. They become one, so that goes." |
| One that would make a loop | "This no longer starts after “Print the programme”, which starts after this. Each would wait for the other." The other one still starts after the result |

- **O6 A Person.** When the result waits for someone it did not wait for before: "It waits for Biffy, as “Book the hall for the concert” did. So it goes to Waiting For and leaves Next." The second sentence only when it leaves Next.
- **O7 The day.**

| When | Words |
|---|---|
| A Focus runs on either, and the result is open | "Your Focus on “Ring the plumber about the leak” carries on, on the one that stays." |
| A Focus runs on either, and "Done" is chosen | "Your Focus on “Call the plumber” stops, as the result is done. Its time is kept." |
| Both are on Today's Plan | "Both are on Today’s Plan. It will have the one that stays, once." |
| Only the one that goes is on it | "“Ring the plumber about the leak” is on Today’s Plan. The one that stays takes its place." |

## T Captures

<img src="screens/Capture-Merge.png" width="200" alt="The usual merge of two Captures: only the title to settle"> <img src="screens/Capture-Titled.png" width="200" alt="A new title was typed: it stands first, and both texts stay as they were"> <img src="screens/Capture-Inbox.png" width="200" alt="In the Inbox they are one row, with the earlier date"> <img src="screens/Capture-Outcome.png" width="200" alt="Clarified: the Outcome shows both under “Captured from 2 captures”">

More screens: [After Clarify: the card has both texts, each with its own “Edit text”](screens/Capture-Card.png) · [Both have a Folder and an Area, and they differ](screens/Capture-Merge-All.png) · [Merged in Clarify all: one fewer to clarify, and the same question again](screens/Capture-All.png).

- **T1 What can differ:** the title, "Folder" and "Area".
- **T2 Both texts.** The Capture's page has the title of the one that gave it, with its date and its own notes, and under a line "Captured today, 7:50 AM" and the other text, with its own notes, pictures and source. Each is changed where it stands (D2 of [Guided clarify](../guided-clarify/README.md)). The card at the top of the questions (F2 there) has both as well, each with "Captured yesterday, 6:05 PM" above it and its own "Edit text", which corrects that one alone. The limits of E2 there hold for each text. A screen reader hears the card as "Two Captures in one", and the buttons as "Edit text of “The cellar smells. Ask someone”".
- **T3 A title the user typed** while merging stands above both: on the page as the title, under "2 texts", and in the card under "Capture". Both texts stay as they were captured. Changing that title later changes it alone.
- **T4 After more merges** the page and the card have every text, the earliest first after the one that gives the title. The screen reader says the number.
- **T5 In the Inbox** it is one row, with the title, the earlier date and "2 texts".
- **T6 Started during the questions,** the result is the Capture in front of the user, at the first question, whichever of the two stays. Answers given before the merge are forgotten. In "Clarify all" and the rituals the count has one fewer: "2 of 7 clarified" becomes "2 of 6 clarified".
- **T7 Clarified,** the Outcome shows both under "Captured from 2 captures", each with its date. Discarding the result discards both.

## H Habits

<img src="screens/Habit-Merge.png" width="200" alt="The usual merge of two Habits: the repeat rule, and the streak said first"> <img src="screens/Habit-Paused.png" width="200" alt="One active, one paused: Active is selected first"> <img src="screens/Habit-Measured.png" width="200" alt="Done-or-not into measured: those Check-ins wait for an amount"> <img src="screens/Habit-Waiting.png" width="200" alt="Merged, with Check-ins that wait for an amount">

More screens: [Two units: one never becomes the other](screens/Habit-Units.png) · [A circle of anchors: the one that goes is named first](screens/Habit-Anchors.png) · [Everything differs](screens/Habit-All.png).

- **H1 What can differ,** in this order: "Repeat", "State", "Anchor", "Area", "Place", "Energy", "Time estimate", "Notes". "Repeat" is the rule and the target as one: "Every day, 30 minutes". When only one of the two is measured, the other says "done or not". Under it: "Days gone by are judged by the rules of the Habit that stays."
- **H2 "State"** is "Active", "Paused until 10 Jan" or "Archived". "Active" is selected first if either is active. Chosen over a pause: "Active ends the pause today."
- **H3 The streak** is always said: "The streak is worked out again from the Check-ins of both. It can be lower than it was."
- **H4 Check-ins that do not fit:** "14 Check-ins of “Walking” have no minutes. They count as nothing until you enter an amount in the calendar." In another unit: "11 Check-ins of “Read a book” are in minutes. They count as nothing until you enter the pages in the calendar." After the merge the line says "“Walking” is now part of this Habit. 14 Check-ins wait for an amount." / "Open the calendar".
- **H5 Anchors.**

| When | Words |
|---|---|
| Another Habit comes after the one that goes | "“Stretch” comes after “Walking”. It will come after this Habit." |
| The two are anchored to each other | "“Walking” comes after “Walk round the park”. They become one, so that goes." |
| It would make a loop | "This no longer comes after “Stretch”. “Stretch” comes after “Walking”, so each would wait for the other." |

## X When something else happens

<img src="screens/Merge-Changed.png" width="200" alt="A value was changed on another device while the page was open"> <img src="screens/Merge-Gone.png" width="200" alt="One of them is gone: the page closes, and nothing is merged"> <img src="screens/Merge-Error.png" width="200" alt="The merge could not be saved"> <img src="screens/Capture-Gone.png" width="200" alt="Clarified on another device meanwhile: the page closes">

- **X1 Changed on another device.** The page shows the new value with "was 1h" under it, and says at the top: "“Ring the plumber about the leak” was changed on another device. This is how it is now." A side chosen by hand stays chosen. What the user typed stays. An open confirmation closes, so that nobody agrees to old values.
- **X2 One of the two is gone.** The page, and an open confirmation, close on the page of the one that is left, or on the list if the one it started from is gone. The line there:

| What happened | Words |
|---|---|
| To Trash | "“Ring the plumber about the leak” was moved to Trash on another device. Nothing was merged." |
| Clarified | "“The cellar smells. Ask someone” was clarified on another device. Nothing was merged." |
| Discarded | "… was discarded on another device. Nothing was merged." |
| Merged | "… was merged into “Call the plumber” on another device. Nothing was merged here." |

- **X3 In a series** X2 ends it. The merges already confirmed stay, and the line on the list begins with them (S5).
- **X4 Not saved:** "The merge was not saved. Nothing was altered." / "Try again", at the top of the page with every choice as it was. "Try again" does not ask once more.

## L Wide windows, keys and large text

<img src="screens/Wide-Merge.png" width="560" alt="The page beside the list, where the Outcome was"> <img src="screens/Wide-Find.png" width="560" alt="The picker opens beside the row. Type, ↑ ↓ and Enter"> <img src="screens/Wide-Confirm.png" width="560" alt="The confirmation over the window. Cancel has the keyboard first"> <img src="screens/Wide-Series.png" width="560" alt="A selection in a wide window: the count, and the list still ticked beside it">

More screens: [In a row’s menu, after Labels…, and with no key of its own](screens/Wide-Menu.png) · [Merged: the one that stays, open beside the list](screens/Wide-Result.png) · [Three ticked: Merge is last in the bar under the list](screens/Wide-Select.png) · [1200: the sidebar and two panes](screens/Merge-1200.png) · [840 with the sidebar folded: the list and the page](screens/Merge-840.png) · [840 with the sidebar open: the page takes the list’s place](screens/Merge-840-Open.png) · [A Capture: the page beside the Inbox](screens/Wide-Capture.png) · [A Capture’s menu beside the Inbox](screens/Wide-Capture-Menu.png) · [Merged: the Capture beside the Inbox, with both texts](screens/Wide-Capture-Result.png) · [In the Weekly Review: the merged Capture, and one fewer to clarify](screens/Wide-Ritual.png) · [A Habit: the page beside the list](screens/Wide-Habit.png).

- **L1 The page opens where the Outcome, Capture or Habit was:** beside its list, or in the list's place where there is one pane. The layout follows W of [Wide windows](../wide-windows/README.md). F opens beside the row or the ⋮ it came from. C is over the whole window.
- **L2 Opening another row, or changing what is ticked,** closes the page and merges nothing. In a series that is stopping it (S5), except that what the user just ticked stays ticked.
- **L3 Keys.** In F: ↑ ↓, Enter and Esc. On the page: Tab goes from group to group, the arrow keys choose within one, Space sets or clears a tick, ⌘Enter (Ctrl on Windows and Linux) presses "Merge…", and Esc closes. In C: Esc is "Cancel", and Tab reaches "Merge". `?` lists them.
- **L4 At 320 dp with text at 130%** nothing is cut. Values that no longer fit side by side go one below the other. In the selection bar "Select all" is an icon with that name.

<img src="screens/Small-Merge.png" width="200" alt="Short values go one below the other when they no longer fit side by side"> <img src="screens/Small-Confirm.png" width="200" alt="The confirmation"> <img src="screens/Small-Select.png" width="200" alt="The selection bar: the words go on a line of their own">

More screens: [Finding the other one](screens/Small-Find.png) · [Two texts in the card](screens/Small-Capture.png) · [Two Habits](screens/Small-Habit.png).

## Decisions

**Before the design,** by the board: what is under "Already decided" in the brief of 2027-01-02 on [#1860](https://github.com/TMaYaD/Jeeves/issues/1860).

**2027-01-02,** by the board, while designing:

- All ten suggestions in the brief are taken as they are: the one the user started from stays at first (P1); "Merge with…" is in the ⋮ menu and in a row's menu, with no key (M1, M2); before typing, all of that kind, newest first (F2); done Outcomes come last (F4); the page is never skipped (P9); the confirmation is a box with "Merge" (C1); the user lands on the result, and after a series on the list (R1, S4); a result in a Project is not asked for a list (O2); changes from another device show, and one that is gone closes the page (X1, X2); both texts are in the card (T2).
- The title follows the one that stays, and can be edited. It is not a choice of its own (P2).
- A value only one of the two has is one short line under "Also kept", with a tick (P5).
- A Capture can be merged wherever it is clarified, and the count goes down by one (M1, T6).
- The page of differences is agreed as drawn (P).

**2027-01-02,** by the designer. Merging this design confirms them. Those most worth a look:

- **"Done" chosen while a Focus runs: the Focus stops and its time is kept** (O7). The issue only says that a Focus carries on.
- A loop of "Starts after", or of anchors: the result no longer comes after the other one, and the other one still comes after the result (O5, H5).
- "Merge" is last in the selection bar, and only from two selected. The phone bar gets a second line, as five words do not fit beside the count (M3).
- Stopping a series asks nothing (S5).
- "Cancel" has the keyboard first (C3).
- An open confirmation closes when a value changes on another device (X1).

The others:

- The two are numbered, and every value has the number of its own (P1, P3). Only title and notes can be typed.
- Area, Sublist, Timeboxed and the date done are differences too (O1).
- A result that waits for a Person leaves Next, and the page says so first (O6).
- Two with the same title are told apart in the confirmation by list or date (C2).
- Opening another row closes the page and merges nothing (L2).
- The confirmation for Captures says that the text stays (C2). A typed title stands above both texts (T3). The Inbox row says "2 texts" (T5).
- "Merge with…" is in the menu of a Capture's own page, on a phone too, where that page had no menu. Each text has its own "Edit text" (M1, T2). Drawn after the design for [#1829](https://github.com/TMaYaD/Jeeves/issues/1829) was approved the same day.
- Merged Habits with Check-ins that wait have "Open the calendar" (H4).

Rules and words that no screen shows, by the same pattern: notes only one of the two has (P6); confirming when nothing differs, and two Habits or Captures with the same title (C2); a series of four or more (S2, S4, S5); only the one that goes is on Today's Plan (O7); two Habits anchored to each other (H5); the other ways one can be gone (X2).

## What this changes in the issues

| Issue | What the design means for it |
|---|---|
| [#1860](https://github.com/TMaYaD/Jeeves/issues/1860): "A running Focus carries on, on the result" | Unless "Done" is chosen: then it stops, and its time is kept (O7) |
| [#1860](https://github.com/TMaYaD/Jeeves/issues/1860): an estimate is a difference | Timeboxed goes with it. Area, Sublist and the date done are differences too (O1) |
| [#1775](https://github.com/TMaYaD/Jeeves/issues/1775): the selection bar has four words | Five from two selected, on a line of their own on a phone (M3) |
| [#1839](https://github.com/TMaYaD/Jeeves/issues/1839): the bar under the list | "Merge" is last, from two ticked (M3) |
| [#1841](https://github.com/TMaYaD/Jeeves/issues/1841): a row's menu | "Merge with…" after "Labels…", with no key (M2) |
| [#1819](https://github.com/TMaYaD/Jeeves/issues/1819): Check-ins that wait for an amount | A merge can make some, and links to the calendar (H4) |
| [#1829](https://github.com/TMaYaD/Jeeves/issues/1829): "Edit text" | A merged Capture has one for each text, and its page has each text to change in place (T2) |

Changed in the same pull request: [Wide windows and the keyboard](../wide-windows/README.md) L7, L9 and I1 with four pictures, [Projects](../projects/README.md) C6 with five, and [Guided clarify](../guided-clarify/README.md) F2 and D8 with sixteen.

On `main`:

- `docs/REQUIREMENTS.md`: merging two Outcomes, two Captures and two Habits, and that it cannot be undone.
- `docs/DESIGN.md`: the page of differences, the selection bar on two lines, and the card with several texts.
- `CONTEXT.md`, Capture: one Capture can hold the texts of several, after the user merged them.

## Not decided

Nothing.

## Out of scope

- Finding ones that are alike, and warning while typing ([#1816](https://github.com/TMaYaD/Jeeves/issues/1816)).
- Merging different kinds, one page for three or more, and undoing a merge.
- Selecting several Captures or Habits to merge.
- Merging Labels, Folders, Sublists and People, which is built and stays as it is.
- A dark theme.
