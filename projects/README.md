# Projects

How a Project looks and behaves across Jeeves: the Projects tab, the Project page, what needs what, choosing a Project, an Outcome's screen, Someday/Maybe, Done and Trash, the lists, Search, the day and Focus Mode. Epic: [#1340](https://github.com/TMaYaD/Jeeves/issues/1340).

- **This file** is the specification. Section IDs (G, K, T, P, N, C, O, M, E, L, S, D, F, W) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. Names, dates and counts in it are sample data.
- A [live canvas](https://claude.ai/code/artifact/b056ed71-562e-4258-87d1-e8ede1c6bd62) exists for people. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins. Where this file and an issue written before it differ, see [What this changes](#what-this-changes-in-the-issues): those are decisions, not slips.

## Who builds what

In build order; what each one waits for is in the issue.

| Sections | Slice | Issue |
|---|---|---|
| G | Say what a Project is in the docs, and which words we no longer use | [#1332](https://github.com/TMaYaD/Jeeves/issues/1332) |
| P1, P4, P5 (Rename), C1–C4, O1 (the Project line) | Put an Outcome in a Project, and see the Project on its own page | [#1761](https://github.com/TMaYaD/Jeeves/issues/1761) |
| T1–T3 | See all my Projects on one Projects tab | [#1333](https://github.com/TMaYaD/Jeeves/issues/1333) |
| C6, C7, P5 (Add Outcomes) | Put several Outcomes in a Project at once | [#1775](https://github.com/TMaYaD/Jeeves/issues/1775) |
| M1–M5, C5, L3 (Someday/Maybe), T2 (its heading), P5 (Move to Someday/Maybe) | Put a whole Project in Someday/Maybe | [#1776](https://github.com/TMaYaD/Jeeves/issues/1776) |
| E3–E5, L3 (Done and Trash), P5 (Mark as done, Trash) | Mark a Project as done, trash it, or bring it back | [#1341](https://github.com/TMaYaD/Jeeves/issues/1341) |
| M1–M4, L3 (its Sublist, which no screen here shows) | Choose the Sublist for a Project in Someday/Maybe | [#1777](https://github.com/TMaYaD/Jeeves/issues/1777) |
| N1–N7, O2, P1 (Later), P5 (What needs what), P2 (what a screen reader hears) | Say what starts after what in a Project | [#1334](https://github.com/TMaYaD/Jeeves/issues/1334) |
| G, P1 (Later), L1 (a blocked row) | Keep an Outcome off Next until what it starts after is done | [#1335](https://github.com/TMaYaD/Jeeves/issues/1335) |
| O3, P5 (Add next step), T3 | Add a next step to an Outcome | [#1339](https://github.com/TMaYaD/Jeeves/issues/1339) |
| O3 (the ticks) | Keep what comes next waiting when I add a step | [#1810](https://github.com/TMaYaD/Jeeves/issues/1810) |
| O3, P5 (the choice from the Project page) | Choose what a step added on the Project page starts after | [#1814](https://github.com/TMaYaD/Jeeves/issues/1814) |
| E1, E2, T2 (Is it done?) | Be asked whether a Project is done when its last Outcome is | [#1778](https://github.com/TMaYaD/Jeeves/issues/1778) |
| P2, P3, P4 | See what starts after what as lines on the Project page | [#1779](https://github.com/TMaYaD/Jeeves/issues/1779) |
| L1, L2 | Keep the Outcomes of a Project together in lists | [#1342](https://github.com/TMaYaD/Jeeves/issues/1342) |
| L4, K | See at a glance which Outcomes can start, on every list | [#1780](https://github.com/TMaYaD/Jeeves/issues/1780) |
| S1–S3 | Find a Project in Search | [#1781](https://github.com/TMaYaD/Jeeves/issues/1781) |
| D1–D3 | Plan an Outcome together with the one it starts after | [#1336](https://github.com/TMaYaD/Jeeves/issues/1336) |
| D4 | See on Now and in Focus Mode what has to finish first | [#1782](https://github.com/TMaYaD/Jeeves/issues/1782) |
| D5 | Answer once at Evening Shutdown for Outcomes that follow each other | [#1783](https://github.com/TMaYaD/Jeeves/issues/1783) |
| O1 (the Plan goes) | Turn an Outcome with several Actions into a Project | [#1337](https://github.com/TMaYaD/Jeeves/issues/1337) |
| O4–O6 | Keep one next action on an Outcome, and see how each one ended | [#1784](https://github.com/TMaYaD/Jeeves/issues/1784) |
| F1–F4 | Say what is next after working on an Outcome | [#1338](https://github.com/TMaYaD/Jeeves/issues/1338) |
| W1 (list and Project), W4 | See my Projects and the open one side by side | [#1786](https://github.com/TMaYaD/Jeeves/issues/1786) |
| W1 (the drawing), W2, W3 | Draw what starts after what, and change it by dragging | [#1787](https://github.com/TMaYaD/Jeeves/issues/1787) |

Part of the same work, with no section here: [#1189](https://github.com/TMaYaD/Jeeves/issues/1189) (Folder names in the code), [#1785](https://github.com/TMaYaD/Jeeves/issues/1785) (removing what is left of Actions) and [#1788](https://github.com/TMaYaD/Jeeves/issues/1788) (the stored Folder type). An Outcome beside its list (`Wide-Outcome`) concerns every list and not only Projects: see [Wide windows and the keyboard](../wide-windows/README.md), L.

## G Rules that apply everywhere

- **G1** **A Project follows the same rules as an Outcome.** It is on Next, in Someday/Maybe, Done or in Trash, and Restore brings it back. It has no state of its own beyond these: no "on hold", no "archive", no "All done".
- **G2** **Someday/Maybe is the user's choice about the whole Project.** It is never worked out from one Outcome, and no Outcome in a Project can be in Someday/Maybe by itself.
- **G3** An Outcome is in at most one Project, and separately in at most one Folder. "Starts after" exists only inside one Project.
- **G4** An Outcome with an unfinished earlier Outcome is off Next and returns by itself when the last of them is done. A trashed one counts as done. One that waits for a Person does not.
- **G5** **Nothing is reordered.** There are no drag handles and no "set order". The user says what starts after what, and the rows place themselves.
- **G6** Jeeves notes and never blocks. He interrupts with a question only in M2, E1 and E3; every other change is done at once, with Undo.
- **G7** Every state has its own shape and words. Nothing depends on colour, and no mark uses amber or red.
- **G8** Anything done by dragging can be done without it.
- **G9** Lines marked as Jeeves's are drawn from a pool.
- **G10** At 320 dp with text at 130%, words wrap and are never cut.
- **G11** On screen: Outcome, Project, Folder, next action, next step, Starts after, Someday/Maybe, Done, Trash. Never: task, todo, item, subtask, dependency, prerequisite, graph, blocker, milestone, parent, on hold, archive, or "Waits for" between Outcomes. "Action" appears only in "next action".

<img src="screens/Small-Page.png" width="200" alt="The Project page"> <img src="screens/Small-Order.png" width="200" alt="What needs what"> <img src="screens/Small-Outcome.png" width="200" alt="The Outcome’s screen"> <img src="screens/Small-Hold.png" width="200" alt="The Someday/Maybe question">

More screens: [The selection bar: a count, and the words under it](screens/Small-Bulk.png).

**G12** One plain error, not in Jeeves's voice, for any change that could not be saved: "That change was not saved. Nothing was altered." / "Try again" ([screen](screens/State-Error.png)).

## K Marks

<img src="screens/Key.png" width="560" alt="The marks">

| Mark | Means |
|---|---|
| Joined boxes (`account_tree`) | a Project, everywhere. Never the Folder glyph |
| Ring with a dot | an Outcome that can start |
| Dashed ring | an Outcome that starts after another |
| Hourglass | waiting for a Person |
| Tick | Done |
| Bin | in Trash |

The ring is blue on the Project page and grey in lists.

## T Projects tab

<img src="screens/Main.png" width="200" alt="Projects: one waiting for your word, one in Someday/Maybe, one with no Outcomes, one long name"> <img src="screens/Projects-Menu.png" width="200" alt="The side menu: one Projects entry, Folders keep theirs"> <img src="screens/Projects-Empty.png" width="200" alt="No Projects at all: how one comes about">

More screens: [Opening for the first time](screens/Projects-Loading.png).

- **T1 One entry** in the side menu, "Projects". Folders keep theirs; a Project gets none.
- **T2 The list.** Name, then "4 open · 15 done" or "No Outcomes". Order: first those with "Is it done?" (E2), then those on Next by name, then those in Someday/Maybe under that heading. Names wrap. No search, no button and no filter: a Done Project is in Done, a trashed one in Trash.
- **T3 Empty.** "One begins when an Outcome needs a next step.", the three ways in words, and "Go to Next".

Jeeves's lines, no Projects: "No Projects at present, sir." · "Nothing on so grand a scale, sir." · "Every Outcome stands alone, sir."

## P Project page

<img src="screens/Page-Branch.png" width="200" alt="A branch and a join: two can start now, one comes after both"> <img src="screens/Page-Chain.png" width="200" alt="A simple chain of three"> <img src="screens/Page-Large.png" width="200" alt="A large Project after the update: 4 open, 15 done, 3 trashed. Only the open ones take space"> <img src="screens/Page-Menu.png" width="200" alt="The page’s menu: the same three places an Outcome can go, for the whole Project">

More screens: [Nothing starts after anything: no lines, and nothing is Later](screens/Page-NoOrder.png) · [One Outcome only: nothing else could come first, so the button is not there](screens/Page-One.png) · [No Outcomes](screens/Page-None.png) · [Only trashed Outcomes: the Project itself can be trashed](screens/Page-OnlyTrashed.png) · [The same page with “15 done” open: newest first, no lines](screens/Page-LargeOpen.png) · [Changing the name](screens/Page-Rename.png).

- **P1 Top to bottom:** "Can start now", "Waiting For", "Later". A heading with nothing under it is not shown. Rows carry the marks a list row has.
- **P2 The lines alone show what starts after what.** No row says "Starts after …" here, and there is no `|→` mark. A screen reader hears it: "Starts after Book the van and Pack". Lines run circle to circle, with as few crossings as possible.
- **P3 One colour runs the length of a branch.** Where branches meet, the one that carries on in its lane keeps its colour. Four colours: olive `#5F7A12`, pink `#D6409F`, navy `#1E3A6E`, violet `#8B5CF6`. A fifth branch takes one that is not in use beside it. The colour only helps; the words and shapes say the same.
- **P4 Finished work steps back.** A line is drawn only from what is unfinished. Done and trashed Outcomes fold into "15 done" and "3 trashed" at the foot, opening newest first.
- **P5 Foot and menu.** "Add Outcomes" and "Add next step". The menu: Rename · What needs what · Move to Someday/Maybe (or Move to Next) · Mark as done · Trash.

Jeeves's lines. No Outcomes: "Nothing in it yet, sir." · "A name, sir, and as yet nothing more." Only trashed ones: "Nothing left in it, sir." · "All of it has gone to Trash, sir."

## N What needs what

<img src="screens/Order-Set.png" width="200" alt="What needs what: every “Starts after” of the Project on one page. The cross removes one, the blue button adds one"> <img src="screens/Order-Add.png" width="200" alt="“And after…” opens the same list as on the Outcome’s screen"> <img src="screens/Order-Removed.png" width="200" alt="One removed with its cross: said once, with a way back"> <img src="screens/Order-Pick.png" width="200" alt="On the Outcome’s screen: “Starts after” opens the Project’s other Outcomes. Tick to add, untick to remove">

More screens: [What already comes after Get quotes is not in the list, so a loop cannot be chosen](screens/Order-PickLoop.png) · [Nothing left to choose: it says why](screens/Order-PickNone.png) · [Two devices made a loop: the page says which one was ignored](screens/Order-Ignored.png) · [Try it: remove one with its cross, add one with a blue button](screens/Order-Try.png).

- **N1 One page, "What needs what",** opened from a link and the menu of the Project page. Beneath the title: "What has to finish before each one can start." With one open Outcome there is no link.
- **N2 Every "Starts after …" has its own line** with a cross to remove it. The first is added with the blue "Starts after…", more with "And after…". Where nothing else can come first, there is no blue button. A `|→` in the colour of its line stands in front of each.
- **N3 Removing** is done at once: "Hand over the keys no longer starts after Pack" / Undo.
- **N4 The list** has the Project's other open Outcomes, with ticks for one or more: "What must finish before Hand over the keys". The Outcome's own screen opens the same list (O2).
- **N5 No loops on a phone.** The list leaves out whatever would make one, so there is nothing to refuse. With nothing left: "Every other Outcome in Move house already comes after Get quotes."
- **N6 Two devices made a loop.** The newer one is ignored on both, and the Project page says which: "I have ignored the newer one: “Get quotes starts after Hand over the keys”." / "Very good".
- **N7** Rows cannot be moved.

Jeeves's lines, N6: "Your devices disagreed, sir." · "Two of your devices were at odds, sir." · "There were two opinions on what needs what, sir."

`Order-Try` works in the canvas: the exact behaviour, line colours included, is in `source/Order-Try.dc.html`.

## C Choosing a Project

<img src="screens/In-Pick.png" width="200" alt="From the Outcome’s screen: one sheet, to find a Project or name a new one"> <img src="screens/In-Name.png" width="200" alt="A name you do not have yet: one tap makes the Project"> <img src="screens/In-PickMany.png" width="200" alt="With 58 Projects: the last three used, then all by name. The list scrolls under the search"> <img src="screens/In-PickMove.png" width="200" alt="Already in another Project: the cost of moving is said beforehand">

More screens: [No Projects yet: the same sheet, with nothing to list](screens/In-PickNone.png) · [Typing narrows it, and the same words can name a new one](screens/In-PickFind.png) · [Moved, and undone if need be](screens/In-Moved.png) · [Taken out](screens/In-Out.png) · [Two loose Outcomes selected in Next: Project joins the bar](screens/In-Bulk.png) · [Named: they stand together at the top of Next](screens/In-NameDone.png) · [Several, from different Projects: none is ticked, and the line says what is lost](screens/In-BulkMixed.png) · [A Someday/Maybe Outcome into a Project: it goes where the Project is, and the picker says so](screens/In-HoldAsk.png) · [On the Project page: Add Outcomes, from those still open](screens/In-Add.png).

- **C1 One sheet finds a Project and names a new one.** It is the same sheet from the Project line, from "Add next step" with no Project, and from several selected Outcomes. Its title is "What would you call the whole thing?", or "Project" when the Outcome already has one. The field: "Find one, or type a new name".
- **C2 Typing narrows the list** and offers `New Project “house”` above it. Nothing is made until the user taps. A name that exists already is not offered as new. There is no second screen for the name.
- **C3 Made for 50 to 60 Projects.** The field stays while the list scrolls. "Last used" has three, then "All 58" by name. With seven or fewer there is no "Last used". Each row says "3 open", "No Outcomes" or "Someday/Maybe".
- **C4 The cost is said first:** "Moving it cuts its ties to the rest of Village concert." No dialog; Undo puts back the Project and the ties. "Take it out of Village concert" is at the foot.
- **C5 An Outcome goes where its Project is.** From Someday/Maybe into a Project on Next, it comes to Next; into one in Someday/Maybe, it leaves Next. The sheet says so before the choice, and nothing is asked. Taken out of a Project in Someday/Maybe, it stays in Someday/Maybe by itself.
- **C6 Several at once.** The selection bar has the count with × and "Select all", and on a second line a word under each glyph: Folder, Project, Labels, Status, and from two selected Merge ([Merge two into one](../merge-two/README.md), M3). When they are in different Projects, none is ticked and the sheet names what is lost.
- **C7 "Add Outcomes"** on the Project page lists open Outcomes, "With no Project" first, then "In another Project" with the cost on the row.

Jeeves's lines, no Projects yet: "No Projects as yet, sir." · "You have none so far, sir."

## O The Outcome's screen

<img src="screens/Outcome-Full.png" width="200" alt="In a Project, and blocked. The Plan is gone"> <img src="screens/Outcome-None.png" width="200" alt="No Project, no next action"> <img src="screens/Outcome-History.png" width="200" alt="History, read-only: each finished next action, how it ended, and the time"> <img src="screens/Outcome-Peek.png" width="200" alt="The smaller sheet in Daily Planning: the same parts, same words">

More screens: [Add next step, in a Project: one question](screens/Step-In.png) · [With no Project, 1 of 2: the same sheet. Find one, or type a new name](screens/Step-Name.png) · [With no Project, 2 of 2: the step](screens/Step-Name2.png) · [Added: the Outcome now shows its Project, and what follows](screens/Step-Done.png).

- **O1 The Plan section goes.** The Project line stands under the Folder and the title. The line opens C1; the arrow at its end opens the Project.
- **O2 What it starts after** opens N4. What starts after it is read-only: "Hand over the keys starts after this".
- **O3 "Add next step"** makes an Outcome that starts after this one, in the same Project. With no Project, C1 comes first and then the step. Opened from an Outcome, the sheet does not say "Starts after" that Outcome: it is implied. Opened from the Project page (P5), where nothing is implied, the line is there to choose. When something unfinished already starts after the same Outcome, each has a line with a tick, ticked at first: "Hand over the keys starts after this". Ticked, it starts after the new Outcome too; not ticked, its order stays as it is.
- **O4 Next action** is one line. Empty: "Where to start, in a line".
- **O5 History** is read-only: each finished next action, how it ended (Done or Abandoned) and the time logged, if any. "Stopped at the limit" stays on those already recorded; no next action ends that way from now on ([At the time limit](../time-limit/README.md), R2).
- **O6** Place, time, due date and Labels are the lines of [Places and time](../places-and-time/README.md), O1 and O2, unchanged. The sheet in Daily Planning has the same parts.

## M Someday/Maybe

<img src="screens/Page-Hold.png" width="200" alt="In Someday/Maybe: the whole Project, and one tap moves it to Next"> <img src="screens/Hold-Ask.png" width="200" alt="Someday/Maybe chosen on one Outcome: it means the whole Project, or the step is not needed"> <img src="screens/Hold-AskMany.png" width="200" alt="For several at once: one question, every Project named"> <img src="screens/Hold-Started.png" width="200" alt="Moved to Next: the whole Project, and what can start now">

More screens: [From the Project’s menu: done at once, with Undo. The choice was already about the whole Project](screens/Hold-Put.png) · [An Outcome of a Project in Someday/Maybe: the mark sits on the Project’s line](screens/Hold-Outcome.png) · [The Project afterwards, in the list and the picker](screens/Page-Hold2.png).

- **M1 From the Project's menu** it is done at once, with Undo. The page has "Someday/Maybe" and "Move to Next" at the top; its headings become "First" and "Later".
- **M2 From one Outcome in a Project** Jeeves asks "Put all of Move house in Someday/Maybe?" with three answers: "Right ho, all of it" · "No, trash Book the van" · "Leave things as they are".
- **M3 Several at once** make one question that names every Project. An Outcome with no Project goes by itself.
- **M4 "Move to Next"** moves the whole Project. The message names what is really on Next: "Get quotes and Pack are on Next".
- **M5** The mark is the star and words an Outcome has. It is on the tab, the page, C1 and the Outcome's Project line.

"Yes" can also be "Very good, the whole thing".

## E Done and Trash

<img src="screens/Done-Focus.png" width="200" alt="The last one done in Focus Mode"> <img src="screens/Done-Later.png" width="200" alt="Dismissed: it waits at the top with the question, and Jeeves does not ask again"> <img src="screens/Arch-Open.png" width="200" alt="Marked as done with Outcomes still open: Jeeves asks whether they were done"> <img src="screens/Page-Archived.png" width="200" alt="Done: a record of what it took. Restore is the one button">

More screens: [The last one done from a list](screens/Done-List.png) · [The last one done in Evening Shutdown: asked there, before the next card](screens/Done-Shutdown.png) · [Nothing left open: the page keeps the question until it is answered](screens/Page-AllDone.png) · [All of them done: the Project goes to Done with them, and Undo takes back both](screens/Arch-AllDone.png) · [Restored from Done, as an Outcome is. There is room for one more step](screens/Arch-Back.png) · [Given up: the whole Project trashed from its menu, with Undo](screens/Arch-Trash.png) · [In Trash: one row, which opens the Project. Restore it there, or any one of its Outcomes](screens/Arch-InTrash.png).

- **E1 The last open Outcome is done:** Jeeves asks one time, wherever that was. "Right ho, it is done" / "Not yet: one more step", which opens "Add next step". In Evening Shutdown he asks before the next card.
- **E2 Dismissed,** the Project waits at the top of the tab with "Is it done?", and its page keeps the two answers. He does not ask again.
- **E3 "Mark as done" with Outcomes open:** "Four Outcomes are still open, sir. Were they done?" Answers: "Right ho, all done" · "No, trash all four" · "Leave things as they are". One Undo takes back the Project and its Outcomes.
- **E4 Trash** asks nothing. Open Outcomes go with it; finished ones stay done. Undo brings all of it back.
- **E5 Restore** is the one button on a Done or trashed Project. Restoring one of its Outcomes restores the Project too.

Jeeves's lines. Last one done: "That was the last of Move house, sir. Is it done?" · "Nothing is left of Move house, sir. Might I call it done?" · "That would seem to be Move house, sir. Is it done?" On the page: "That is the whole of it, sir." · "Every part is finished, sir." · "It wants nothing further, sir." Outcomes open: also "Four remain open, sir. Did you see to them?"

## L Lists

<img src="screens/List-Next.png" width="200" alt="Next: three Projects, two of them with a single Outcome here"> <img src="screens/List-Places.png" width="200" alt="Places: the Place still leads, and a Project’s Outcomes keep together inside it"> <img src="screens/List-Someday.png" width="200" alt="Someday/Maybe: a Project here is one row, and opens the Project"> <img src="screens/List-Done.png" width="200" alt="Done: a finished Project is one row. The finished part of one still going stands as a group">

- **L1 The Project's name is a small line above its first Outcome.** A thin line at the left joins the others to it. It is one size below a heading, so Places, windows and People still lead on their own pages. Next, Time, Places, Waiting For.
- **L2 Sort.** Projects come before Outcomes with no Project, with a short rule between. A Project stands where its first Outcome would have, and its Outcomes keep the list's own sort.
- **L3 In Someday/Maybe, Done and Trash a Project is one row** that opens it. The finished Outcomes of a Project still going are a group in Done, as on Next.
- **L4 Every Outcome row starts with its ring** (see K), and titles line up, on every list, on Now and in Daily Planning. The checkbox takes its place while selecting. Timeline tiles and the Evening Shutdown card have none.

## S Search

<img src="screens/List-Search.png" width="200" alt="Search: only Outcomes match, so only Outcomes are listed"> <img src="screens/List-SearchProject.png" width="200" alt="A Project that matches is one row. Outcomes in it that match too are nested under it">

- **S1** Only the Project's name matches: the Project alone. Only an Outcome matches: the Outcome alone, without its Project's name.
- **S2** Both match: the Outcome is nested under its Project, and both matches are highlighted.
- **S3** Projects first, then the Outcomes that matched alone. No headings.

## D The day

<img src="screens/Day-UpNext.png" width="200" alt="Up Next: Book the van is offered because Get quotes is on the Plan"> <img src="screens/Day-Off.png" width="200" alt="Get quotes taken off: the message names what went with it"> <img src="screens/Day-Now.png" width="200" alt="Today’s Plan: the later one keeps its place, without a Start button"> <img src="screens/Day-Shutdown.png" width="200" alt="Evening Shutdown: one question, and Book the van follows it">

More screens: [The timeline: the later one comes after, with other work between](screens/Day-Timeline.png) · [Focus Mode on an Outcome that cannot start yet: said, not blocked](screens/Day-Focus.png).

- **D1 Up Next** offers a later Outcome only when everything it starts after is on the Plan, and says why: "After Get quotes, which is on the Plan".
- **D2 Taking the earlier one off** takes the later one too: "Get quotes is off the Plan, and Book the van with it" / Undo.
- **D3 Timeline.** A thin line joins the two. A later tile dragged above the earlier one stops just below it. Other work can stand between.
- **D4 Now and Focus Mode.** The list on Now is the tab Plan ([Wide windows and the keyboard](../wide-windows/README.md), N). One that cannot start yet has no Start button, only its reason. Opened from its own screen, Focus Mode says what comes first and still offers "Start anyway".
- **D5 Evening Shutdown** asks about the one that could be worked on: "Book the van was planned to follow. It goes the same way as your answer." After "Done" he asks about Book the van next.

Jeeves's lines, D4: "Get quotes comes first, sir." · "If I may, sir: Get quotes is not yet done." · "A little early, sir. Get quotes precedes it." Answer: "Right ho, take me there".

## F What is next?

<img src="screens/What-Ask.png" width="200" alt="After work on an Outcome: four answers, and one thing to add"> <img src="screens/What-More.png" width="200" alt="More to do: the new next action replaces the old, for today or for later"> <img src="screens/What-Step.png" width="200" alt="A next step added: it is noted, and the question still stands">

- **F1** The sheet is headed "What is next?" and asks where the Outcome stands: "Outcome achieved" · "More to do…" · "Waiting on someone…" · "Defer…".
- **F2 More to do** is one line and two buttons, "For today" and "For later". The old next action goes to History.
- **F3 "Add next step"** stands apart under the answers. Once added, the question is still open.
- **F4 Defer** to a time is about this Outcome. Defer to Someday/Maybe in a Project asks M2.

"Approach stopped" shares this frame. See A in [At the time limit](../time-limit/README.md).

## W Wide

<img src="screens/Wide-Project.png" width="560" alt="Projects: the list and the open Project side by side, with what starts after what drawn beside its words"> <img src="screens/Wide-Drag.png" width="560" alt="Adding by dragging from a ring: the sentence appears before you let go"> <img src="screens/Wide-Large.png" width="560" alt="A large Project: only the open Outcomes are drawn. Done and trashed stay as two lines"> <img src="screens/Wide-Planning.png" width="560" alt="Daily Planning: the Plan, Up Next and the timeline at once">

More screens: [Dragging into a loop: refused before you let go](screens/Wide-DragLoop.png) · [Removing: select a line, and it says what it means](screens/Wide-Remove.png) · [The same by keyboard: arrows move between Outcomes, Enter opens one, and A opens its “Starts after” list](screens/Wide-Keys.png) · [Next: the same groups by Project, on the full width](screens/Wide-Next.png) · [An Outcome beside its list: the Project picker opens next to its line](screens/Wide-Outcome.png) · [840 px: the list alone. A Project opens in its place](screens/Mid-Projects.png) · [840 px: the open Project, with the lines beside the words and no separate drawing](screens/Mid-Project.png).

- **W1 From 1200 px** the list of Projects and the open one stand side by side, with the open Outcomes drawn beside the list in the same colours. The drawing flows downwards. Focus in one frames the other. When nothing starts after anything, there is no drawing.
- **W2 Drag from the ring under an Outcome** to another to say it starts after. This is the only dragging, and it never moves an Outcome. A loop is refused before the drop, in plain words that name the Outcomes. Boxes say "Later", not what they start after.
- **W3 Removing:** select a line, or Tab to it and press Delete. Arrows move between Outcomes, Enter opens the Outcome, A opens N4.
- **W4 At 840 px** with the side menu open, the list and the Project take turns, without the drawing.

## Decisions

**2026-12-30**, while designing. These replace what the issues said until then; the full list is in [What this changes in the issues](#what-this-changes-in-the-issues).

- Someday/Maybe belongs to the whole Project, and an Outcome goes where its Project is (G2, C5, M1–M4).
- A Project is on Next, in Someday/Maybe, Done or in Trash, and has no other state: no "on hold" and no "archive" (G1).
- Any Project can be trashed, and its open Outcomes go with it (E4).

**2026-12-30**, questions the design had left open:

- Restoring a trashed Project brings back the Outcomes that went to Trash with it, not those trashed earlier (E5).
- Outcomes marked done together with a Project stay done when it is restored later (E3, E5).
- When two devices put one Project in different places while apart, the later choice stands. Outcomes that were marked done stay done. If a Done Project gets a new open Outcome from the other device, it goes back to Next (E, M).
- At Evening Shutdown, an Outcome that starts after two unfinished ones goes on the next Plan only if both do. No screen shows this (D5).
- Guided clarify uses the sheet of C1 to C3, and the word "Project", on the one screen that names the whole thing. When adding to an existing Project, it does not offer Someday. See P2 and P6 in [Guided clarify](../guided-clarify/README.md).

**2026-12-30**, cases no screen shows:

- Moving one Outcome of a Someday/Maybe Project to Next moves the whole Project. Nothing is asked, and there is Undo (M4).
- Daily Planning does not ask about an Outcome only because it has no next action (O4).
- Restore always puts a Project on Next (E5).
- If the last open Outcome is trashed or moved out, Jeeves does not interrupt. The Project waits on the tab with "Is it done?" (E2).
- Two devices that make a Project with the same name while apart keep both (T2).
- A Folder's page groups Outcomes by Project, as Next does (L1).
- Search shows a Done Project only when Done is included, and never a trashed one (S).
- In the update that ends Actions, an Outcome already in a Project adds its steps to that Project. A trashed Outcome with several Actions becomes a trashed Project, and Restore brings back the Outcome and its unfinished steps (O1).

**2026-12-31:**

- A Project in Someday/Maybe goes in the default list or in the Sublist the user chooses. It uses the "Move to Sublist" sheet and the Sublist line that Outcomes have today, with no new drawing (M, L3).

**2027-01-01**, from [At the time limit](../time-limit/README.md):

- A time limit counts all the time logged on the Outcome. This replaces the decision of 2026-12-30 that it counts only the current next action (O5).
- "Add next step" keeps what comes next waiting, with a tick for each, and leaves out the "Starts after" that is implied (O3).

**2027-01-01**, from [Wide windows and the keyboard](../wide-windows/README.md):

- On the drawing Enter opens the Outcome, as in every list, and A opens "Starts after" (W3). This replaces Enter for "Starts after" and O for the Outcome, as O is Folder everywhere.
- Beside its list an Outcome closes with ×, and Now has the tabs Plan and Schedule (pictures `Wide-Outcome` and `Day-Now`).

**2027-01-02**, from [Merge two into one](../merge-two/README.md):

- The selection bar has two lines on a phone, and a fifth word, "Merge", from two selected (C6).

## What this changes in the issues

These were settled with the user while designing, after the issues were written. The issues were brought in line on 2026-12-30.

| Issue says | The design says |
|---|---|
| [#1335](https://github.com/TMaYaD/Jeeves/issues/1335), [#1340](https://github.com/TMaYaD/Jeeves/issues/1340): one Outcome in Someday/Maybe puts the Project "on hold"; "Start again" | Someday/Maybe belongs to the whole Project (M1–M4). The words "on hold" and "Start again" are gone |
| [#1335](https://github.com/TMaYaD/Jeeves/issues/1335): putting a Someday/Maybe Outcome in an active Project asks, and holds the Project | The Outcome goes where the Project is; nothing is asked (C5) |
| [#1341](https://github.com/TMaYaD/Jeeves/issues/1341), [#1340](https://github.com/TMaYaD/Jeeves/issues/1340), [#1337](https://github.com/TMaYaD/Jeeves/issues/1337): archive, unarchive, a filter, "All done" | Done, Restore, no filter, "Is it done?" (E) |
| [#1341](https://github.com/TMaYaD/Jeeves/issues/1341): only an empty Project can be trashed | Any Project can be trashed; its open Outcomes go with it (E4) |
| [#1341](https://github.com/TMaYaD/Jeeves/issues/1341): archiving leaves open Outcomes in their lists | Jeeves asks whether they were done: all done, or trash them (E3) |
| [#1334](https://github.com/TMaYaD/Jeeves/issues/1334): a cycle is refused with a message | On a phone it cannot be chosen (N5); only the wide drawing refuses (W2) |
| [#1334](https://github.com/TMaYaD/Jeeves/issues/1334): the order is set on the Project page | On its own page, "What needs what", and on the Outcome's screen |
| [#1335](https://github.com/TMaYaD/Jeeves/issues/1335): a blocked row names what it waits for | Only the line shows it on the Project page (P2); lists, Now and the Outcome's screen use words |
| [#1761](https://github.com/TMaYaD/Jeeves/issues/1761), [#1339](https://github.com/TMaYaD/Jeeves/issues/1339): "New Project", then a naming question | One sheet does both (C1) |
| [#1342](https://github.com/TMaYaD/Jeeves/issues/1342): Someday/Maybe, Done and Search group Outcomes | A Project is one row in Someday/Maybe and Done (L3); Search shows only what matched (S) |
| [#1336](https://github.com/TMaYaD/Jeeves/issues/1336): Evening Shutdown does not ask about the later one | It does after "Done", as it can now be worked on (D5) |

[Guided clarify](../guided-clarify/README.md) is affected too: its Someday answer for Outcomes added to an existing Project (P6) does not fit C5, and its chips of existing Projects (P2) do not hold 50 to 60. Both sections there now say what replaces them, and [#1385](https://github.com/TMaYaD/Jeeves/issues/1385) builds it.

## Not decided

Nothing.

## Out of scope

Clarifying one Capture into several Outcomes; the flow that opens from a planning Outcome ([#1387](https://github.com/TMaYaD/Jeeves/issues/1387)); a notice about the update; Projects inside Projects, links between them, dates or progress for one; changes to Folders or the Weekly Review; sharing; a dark theme.
