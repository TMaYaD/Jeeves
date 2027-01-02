# Wide windows and the keyboard

Jeeves on a computer and a tablet: the sidebar, an Outcome beside its list, Now at every width, Focus Mode and the rituals in a large window, every key, and a Capture window over other apps. Design issue: [#399](https://github.com/TMaYaD/Jeeves/issues/399).

- **This file** is the specification. Section IDs (W, F, L, I, N, M, R, K, C) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. Names, times and figures in it are sample data.
- A [live canvas](https://claude.ai/code/artifact/cc54e3a6-5817-44f1-a3fe-433994590368) exists for people. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins. This design builds on [Projects](../projects/README.md), [Places and time](../places-and-time/README.md), [Guided clarify](../guided-clarify/README.md) and [At the time limit](../time-limit/README.md), and changes pictures and one section in the first and the last (see [What this changes](#what-this-changes-in-the-issues)).

## Who builds what

In a suggested build order; what each one waits for is in the issue.

| Sections | Story | Issue |
|---|---|---|
| W1–W7, F1, F5, F6 | Keep the sidebar open in a wide window | [#1807](https://github.com/TMaYaD/Jeeves/issues/1807) |
| F2, F3, F4, F5 (folded), W1, W2 | Fold the sidebar to icons | [#1833](https://github.com/TMaYaD/Jeeves/issues/1833) |
| L1–L6 (without the new buttons of L5 and L6), L10, W1, W3–W5, W7 | Open an Outcome beside its list | [#1834](https://github.com/TMaYaD/Jeeves/issues/1834) |
| N1–N4, N9 | Show each fact once on Now, at every width | [#1226](https://github.com/TMaYaD/Jeeves/issues/1226) |
| L9, W7 | Act on an Outcome from its row | [#1841](https://github.com/TMaYaD/Jeeves/issues/1841) |
| L2, L7, W4 | Select several Outcomes with the mouse, and keep the open one in view | [#1839](https://github.com/TMaYaD/Jeeves/issues/1839) |
| K1–K5, K7 | Go through lists and change Outcomes from the keyboard | [#1853](https://github.com/TMaYaD/Jeeves/issues/1853) |
| N4 (its second rule) | Free the time left when I finish an Outcome early | [#1843](https://github.com/TMaYaD/Jeeves/issues/1843) |
| N8, K2 (Setting a time) | Set an Outcome's time without dragging | [#1844](https://github.com/TMaYaD/Jeeves/issues/1844) |
| N5, W1 (Now) | Open an Outcome on Now without leaving the day | [#1845](https://github.com/TMaYaD/Jeeves/issues/1845) |
| N6 | See which Outcome is where on the schedule | [#1846](https://github.com/TMaYaD/Jeeves/issues/1846) |
| N7 | Follow each Outcome from Plan to Schedule | [#1847](https://github.com/TMaYaD/Jeeves/issues/1847) |
| M1, M4–M6 | Keep my notes beside the sprint clock | [#1848](https://github.com/TMaYaD/Jeeves/issues/1848) |
| M1–M4 | Keep the day's schedule in view in Focus Mode | [#1849](https://github.com/TMaYaD/Jeeves/issues/1849) |
| K2 (On Now, Focus Mode), K4 | Work through my day from the keyboard | [#1854](https://github.com/TMaYaD/Jeeves/issues/1854) |
| I1–I4 | Clarify a Capture beside the Inbox | [#1842](https://github.com/TMaYaD/Jeeves/issues/1842) |
| L6 (Done, Trash) | Open a finished or trashed Outcome beside its list | [#1835](https://github.com/TMaYaD/Jeeves/issues/1835) |
| L6 (Search), W3 | Keep the search results beside what I open | [#1836](https://github.com/TMaYaD/Jeeves/issues/1836) |
| L8 | Keep the filter open beside the list | [#1840](https://github.com/TMaYaD/Jeeves/issues/1840) |
| R1–R6 | See everything a Weekly Review step deals with | [#1850](https://github.com/TMaYaD/Jeeves/issues/1850) |
| R1–R6 | See everything a step deals with in Daily Planning and Evening Shutdown | [#1851](https://github.com/TMaYaD/Jeeves/issues/1851) |
| R2, R3, R6 | See every Capture while I process my Inbox in a ritual | [#1852](https://github.com/TMaYaD/Jeeves/issues/1852) |
| K2 (A question in a ritual, Building Today's Plan) | Do a ritual from the keyboard | [#1855](https://github.com/TMaYaD/Jeeves/issues/1855) |
| K6, K7 | Use vim keys | [#1856](https://github.com/TMaYaD/Jeeves/issues/1856) |
| C1–C5 | Capture from any app on a Mac with one key | [#1857](https://github.com/TMaYaD/Jeeves/issues/1857) |
| C1–C5 | Capture from any app on Windows and Linux with one key | [#1858](https://github.com/TMaYaD/Jeeves/issues/1858) |

## W Widths

- **W1** The layout follows the width of the window, never the platform. A tablet and a computer window of one size look the same, and touch, mouse and keyboard work in each. These sizes are defined once, for every platform.

| Window | Sidebar | Page |
|---|---|---|
| Under 840 | The drawer, behind the menu button, on a computer too | One page, as on a phone. An open Outcome takes the page |
| 840 to 1199, sidebar open | Open, 264 wide | One page. An open Outcome takes the list's place |
| 840 to 1199, sidebar folded | Icons, 68 wide | Two panes: the list (340 wide, 372 on Now) and the open Outcome |
| From 1200 | Open or folded | Two panes: the list (440 wide) and the open Outcome. With nothing open the list has the page |
| Now, with 1372 beside the sidebar | Folded from 1440, open from 1640 | Three panes: the list, the schedule and the open Outcome |

- **W2** What becomes of each size in use today:

| Today | For | Now |
|---|---|---|
| 600, 1024 | How many actions fit in the title bar | The same figures, measured on the pane the bar belongs to and not on the window: 3 under 600, 4 under 1024, otherwise 5. The rest go in ⋮ |
| 840 | Habits side by side | 840 with the sidebar folded, otherwise 1200 |
| 840 | The Plan beside the schedule on Now | The same |
| 840 | Building Today's Plan | Stays at 840: it has no sidebar |
| 1200 | Projects side by side | Stays, and 840 with the sidebar folded. The drawing of what starts after what still needs 1200 |
| 1440 | The map or the week beside the list in Places, the Place editor and Time | Stays. An open Outcome covers the map or the week |

- **W3 Every screen of the sidebar:**

| Screen | From 1200 | 840 to 1199 |
|---|---|---|
| Next, Waiting For, Someday/Maybe, a Sublist, a Folder, Done, Trash, Search, Habits | L | L |
| Inbox | I | I |
| Now | N | N3 |
| Projects | Projects, W | Projects, W4 |
| Places, Time | Places and time; L when an Outcome is open | The same |
| Statistics, Settings | One column, 640 wide at most | The same |

- **W4 Resizing** keeps the page, what is open, what is ticked, half-typed words, the cursor and the place in the list. Narrowing with an Outcome open shows the Outcome; widening again puts the list back beside it.
- **W5** The list and the open Outcome scroll separately and their titles stay.
- **W6 Large text.** At 130% the sidebar is 312 wide and keeps its words.
- **W7** Every target is at least 48 by 48 at every width. Nothing depends on hovering, colour or dragging alone. Each pane has a name for screen readers: the sidebar "Navigation", the list by its title, the open Outcome by its name and "open". When a sheet closes, the keyboard is back where it was. With reduced motion every animation here is an instant change.

<img src="screens/Next-1200.png" width="560" alt="1200, the narrowest window with three: sidebar, list and Outcome"> <img src="screens/Text-130.png" width="560" alt="A laptop 1366 wide and 640 high with text at 130%: the sidebar widens with its words, and each pane scrolls by itself">

More screens: [Half a line typed in the open Outcome](screens/Resize-1440.png) · [Narrower than 1200: the Outcome takes the list’s place. The words and the cursor are where they were](screens/Resize-1100.png) · [Narrower than 840: the sidebar goes too. Widening again undoes all of it](screens/Resize-700.png) · [Narrowed with rows ticked: the ticks and the bar stay](screens/Resize-Tick.png) · [A tablet held upright, 768 wide: an Outcome takes the page, as on a phone](screens/Tablet-Upright.png) · [The same tablet turned, 1024 wide: the sidebar arrives and the same Outcome is still open](screens/Tablet-Turned.png).

## F The frame

<img src="screens/Main.png" width="560" alt="Next with an Outcome open beside it: the open row is tinted with a bar, the ring is where the keyboard is"> <img src="screens/Nav-Rail.png" width="560" alt="The sidebar folded to icons: the page takes the room, and Inbox keeps its count"> <img src="screens/Nav-Rail-Hover.png" width="560" alt="Pointed at, it opens over the page. Nothing beneath it moves, and every row stays at its height"> <img src="screens/Nav-Edge.png" width="560" alt="Folding the sidebar: a small arrow on its line. The corner is the logo’s">

More screens: [From 840 to 1199: folding the sidebar makes two panes, here at 840. Opening it goes back to one page](screens/Nav-Rail-840.png) · [Many Sublists and Folders in a short window: the middle scrolls, and the name, Search and Settings stay](screens/Nav-Short.png) · [The sync indicator: beside the name when open, and among the icons only when something is wrong](screens/Nav-Sync.png) · [The Banner spans the panes, beside the sidebar. Its menu closes it for today, as a swipe does](screens/Banner-Wide.png) · [Under 840, on a computer too: one page and the drawer, with no fold button in it](screens/Narrow-Drawer.png).

- **F1 The sidebar** holds what the drawer holds, in the same order: the J logo and "Jeeves", the sync indicator, Search with its key, Inbox, Now, Next, Time, Places, Waiting For, Someday/Maybe with its Sublists under it, Projects, Habits, Statistics, Folders, Done, Trash and Settings, with their counts. In a short window the middle scrolls, and the name, Search and Settings stay. There is no menu button while it shows.
- **F2 Folding.** An arrow in the sidebar's own line, level with the page title, folds it and opens it. It always shows; its target is 48 by 48. Pointed at, or with the keyboard on it, the line turns blue and a label says "Fold the sidebar" with its key, `[` ("Keep the sidebar open" when folded). The sidebar is open at first, and open or folded is remembered on the device. The drawer has no arrow.
- **F3 Folded** it is 68 wide. "Jeeves" and the words go; the J logo, the icons and every row stay at their height. Inbox keeps its count. The logo and the arrow are one button that opens the sidebar and keeps it open; this is how touch opens it.
- **F4 Pointed at,** or while the keyboard is in it, the folded sidebar opens over the page. Nothing beneath moves and no panes change. Esc, or leaving it, closes it.
- **F5 The sync indicator** is beside the name: "Synced", "Syncing", or "Stopped" in amber, which screen readers hear as "Sync stopped". Choosing it opens the page that says what is wrong. Folded, it shows only when something is wrong, as an icon above Search.
- **F6 The Banner** spans the panes, beside the sidebar. Its ⋮ menu has "Close for today", for those who cannot swipe. A Banner that cannot be dismissed has no ⋮.

## L An Outcome beside its list

<img src="screens/Next-Done.png" width="560" alt="Marked Done: the same Outcome stays open and says so, and the keyboard is on the next row"> <img src="screens/Select-Wide.png" width="560" alt="Several ticked, one open, one with the keyboard: a tick, a bar with a tint, and a ring. The actions sit under the list they act on"> <img src="screens/Filter-Wide.png" width="560" alt="The filter stays open beside the list. Opening an Outcome takes its place until you close it"> <img src="screens/Row-Menu.png" width="560" alt="Right-click, a long press or the full stop key: every action on a row, with its key">

More screens: [Nothing chosen: the list has the whole page](screens/Next-Closed.png) · [An empty list: one message in the middle of the page, no second pane](screens/Next-Empty.png) · [A long name, long notes and 412 Outcomes: names wrap in full, each pane scrolls alone, and both titles stay](screens/Long-Open.png) · [Next at 840: one page beside the sidebar](screens/Next-Mid.png) · [The Outcome opens in the list’s place, and Back or Esc returns to its row](screens/Next-Mid-Open.png) · [The same at 840 with the sidebar open: an open Outcome has closed, as the list needs its place](screens/Select-Mid.png) · [At 840 the filter is a drawer over the page](screens/Filter-Mid.png) · [Moved to another list: it stays open and says where it went](screens/Left-Moved.png) · [A change that the filter no longer shows: it stays open and says why it is not in the list](screens/Left-Filtered.png) · [Put in Trash on another device while it was open](screens/Left-Device.png) · [M, or the status line: the choices open beside what was clicked, each on a number key. Esc returns to the line](screens/Move-Pick.png) · [A change that could not be saved says so in the pane where you made it](screens/Error-Wide.png) · [Waiting For: the Person and the follow-up lead the open Outcome](screens/Waiting-Open.png) · [Someday/Maybe, and each of its Sublists: the Sublist is a line, and Move to Next is the button](screens/Someday-Open.png) · [A Folder: its Outcomes by list, and the open one beside them](screens/Folder-Open.png) · [Done: what it took is read only, and Restore is the button. Trash is the same with its own line](screens/Done-Open.png) · [Trash: an Outcome can be read and restored](screens/Trash-Open.png) · [Search: the words stay in the field and the results stay beside what you open. The arrow keys move in the results while you type](screens/Search-Open.png) · [Places, and Time in the same way: the Outcome covers the map or the week until you close it](screens/Places-Open.png) · [Time at 1200: the week needs 1440, so here the list has the page until an Outcome opens beside it](screens/Time-Open.png) · [Habits from 1200: the same pattern, and Start because this one has a time](screens/Habits-Open.png) · [Habits at 840 with the sidebar open: one page, where the app shows two today](screens/Habits-Mid.png).

- **L1 Opening.** With nothing open the list has the whole page; there is no empty second pane. Choosing a row opens the Outcome beside the list, and choosing another replaces it.
- **L2 Three marks,** never by colour alone: the **open** row has a tint, a bar at its left edge and a heavier name; a **ticked** row has a tick in a box; the row with the **keyboard** has a black line around it (K5). One row can have all three.
- **L3 Closing.** Beside its list an Outcome closes with ×. Where it has taken the list's place it has the Back arrow. Esc does either, and the keyboard returns to the row.
- **L4 The title bar.** In two panes Capture and Filter are in the list's bar, and ⋮ and Start in the Outcome's. On one page Capture is in the bar there is. Start has its word where there is room, and is an icon with a name otherwise.
- **L5 When the open Outcome leaves the list** it stays open and a line says so, until another row is chosen. The keyboard goes to the next row, and Enter opens it.

| What happened | The line |
|---|---|
| Marked Done | "Done at 10:42. It has left Next." / Undo |
| Moved | "Moved to Someday/Maybe." / Undo |
| The filter hides it | "Your filter hides it: its time estimate is now 1h." / Undo |
| Another device removed it | "It went to Trash on another device." / Restore |

- **L6 Differences.** Waiting For: the Person and the follow-up lead the open Outcome, and the button is "It has come". Someday/Maybe and its Sublists: the Sublist is a line, and the button is "Move to Next". A Folder groups its Outcomes by list. Done: "Done today at 09:50" and "Took 50m", read only, with "Restore". Trash: "In Trash since yesterday" and "It was on Next", with "Restore". Search: the words stay in the field, and the arrow keys move in the results while you type. Places and Time: the whole page until an Outcome opens, then a list. Habits: the same, with Start only for a Habit that has a time.
- **L7 Selecting several.** The title becomes "3 selected" with × and "Select all". Status, Folder, Labels and Project, and from two ticked Merge ([Merge two into one](../merge-two/README.md), M3), sit under the list they act on. In two panes the open Outcome stays open; on one page it closes. Ctrl-click (⌘-click on a Mac) ticks a row; ⇧-click ticks up to it.
- **L8 The filter** stays open beside the list. Opening an Outcome takes its place until it is closed. From 840 to 1199 it is a drawer over the page.
- **L9 A row's menu** opens with a right-click, a long press, `.` or ⇧F10: Start focus, Done, Move to another list…, Priority…, Energy…, Time estimate…, Folder…, Project…, Starts after…, Labels…, Merge with…, Select and Trash, each with its key except Merge with… ([Merge two into one](../merge-two/README.md), M2). Sheets that rise from the bottom on a phone, and pickers, open beside what was chosen. Their answers have number keys, and a picker with many finds as you type.
- **L10 A change that could not be saved** says so in the pane where it was made: "That change was not saved. Nothing was altered." / "Try again". An empty list says so once, in the middle: "Nothing on Next" / "Clarify a Capture to add one." Long names wrap in full in the list and stop after three lines in the title.

## I Inbox

<img src="screens/Inbox-Open.png" width="560" alt="Inbox with a Capture open beside the list. Clarify starts its questions"> <img src="screens/Inbox-Left.png" width="560" alt="Answered: the Capture leaves the list and says what it became. Enter opens the next one">

More screens: [Nothing chosen: the list has the page](screens/Inbox-Closed.png) · [840 with the sidebar folded: the list and the Capture](screens/Inbox-Mid.png) · [An empty Inbox still takes a Capture](screens/Inbox-Empty.png) · [A long Capture and very many: in full in the list, three lines in its title. Over 50, the Banner says so](screens/Inbox-Long.png) · [After "Clarify": the questions, each answer on a number key](../guided-clarify/screens/Inbox-Wide-Clarify.png) · [the same at 840](../guided-clarify/screens/Inbox-Mid-Clarify.png).

- **I1** The field "What's on your mind?" and "Add" stay at the top of the list. A Capture opens beside the list as its own page, edited in place, with "Clarify" in its title bar and "Clarify", "Merge with…" and "Discard Capture" in its ⋮ menu. That starts its questions in the same pane, at most 520 wide, and Back or Esc returns to the Capture. The page and the words are in [Guided clarify](../guided-clarify/README.md), D and S.
- **I2** Answered, the Capture leaves the list and says what it became: "Clarified. Ring Tuppy is on Next." / Undo, with "Open Ring Tuppy". Enter opens the next Capture, on its page.
- **I3** "Clarify all" is in the list's title bar and starts the approved flow, one Capture at a time.
- **I4** Empty: "A clear slate, sir." / "The moment anything surfaces, do let me know." The field is still there.

## N Now

<img src="screens/Now-Wide.png" width="560" alt="Now: a faint band joins each Outcome to its place in the day. The one you are on is stronger. The list runs in the schedule’s order, so bands never cross"> <img src="screens/Now-Open.png" width="560" alt="Now with an Outcome open: it covers the schedule until it is closed"> <img src="screens/Now-Three-1440.png" width="560" alt="At 1440 with the sidebar folded, an open Outcome gets a pane of its own and the schedule stays">

<img src="screens/Now-Phone-Plan.png" width="200" alt="Now on a phone, Plan: the list, with every action"> <img src="screens/Now-Phone-Switch.png" width="200" alt="Changing tabs: each Outcome travels from its row to its place in the day, along the curve of the bands. It plays in a loop here"> <img src="screens/Now-Phone-Schedule.png" width="200" alt="Now on a phone, Schedule: the day by the clock"> <img src="screens/Now-320-Plan.png" width="200" alt="320 dp with text at 130%, Plan: the action drops under its Outcome, and Re-plan and Add move into the menu"> <img src="screens/Now-320-Schedule.png" width="200" alt="The same, Schedule">

More screens: [From 1640 the same three panes fit with the sidebar open, here at 1920](screens/Now-Three-1920.png) · [Now at 840: the sidebar stays and the page keeps the two tabs](screens/Now-Mid.png) · [840 with the sidebar open, Schedule: the foot says how many have no place on it](screens/Now-Mid-Schedule.png) · [Now at 840 with the sidebar folded: the list and the schedule together, so no tabs](screens/Now-Rail-840.png) · [1200 with the sidebar open](screens/Now-1200.png) · [No Plan yet: Jeeves asks in the list, and the schedule already shows what your calendar holds](screens/Now-Empty.png) · [The same on a phone: no tabs until there is a Plan](screens/Now-Empty-Phone.png) · [Everything answered: struck rows in the order they were finished, a hollow tick for what is settled but not Done, and the way out is filled in](screens/Now-AllDone.png) · [Set the time without dragging: the arrow keys or the buttons move it, and the schedule shows where it will go](screens/Now-SetTime.png) · [On a phone: the Schedule tab, with the same field in a sheet](screens/Now-SetTime-Phone.png) · [“You carried on”: above the schedule, because that is what moved](screens/Now-Notice.png) · [On a phone: above the tabs, so either tab shows it](screens/Now-Notice-Phone.png) · [Scrolled: the bands follow both sides, and go when either end is out of view](screens/Now-Scrolled.png) · [Long names: in full in the list, and cut to fit on the schedule, where the list already says the rest](screens/Now-Long.png).

- **N1 Each fact once.** The list, "Today's Plan" (it was "Today's Tasks"), has the names, the marks, the estimates and every action: Start, Resume, "Set the time". "Today's Schedule" has the times, the sprints, the time logged and "Set by you". Only an Outcome's name is in both. An Outcome without a time is in the list, marked "Not on the schedule", with "Set the time"; the "Not wholly placed" tray goes. One that no longer fits says why instead: "30m has no free time today."
- **N2 The page's actions:** Capture, Re-plan and "Add to Today's Plan" are in the title bar, and "Begin Evening Shutdown" under the list. It is filled in when everything is Done or settled. When everything is Done it reads "End Session", as today. At 320 dp with text at 130% a row's action drops under it, and Re-plan and Add move into ⋮.
- **N3 Two tabs, Plan and Schedule,** one at a time, on a phone and from 840 to 1199 with the sidebar open. Plan opens first, and the chosen tab is remembered while the day is open. Under the schedule a foot says "1 not on the schedule" with "Show in Plan" ("Show" when text is large), which opens Plan at the first of them. With none it goes. With no Plan there are no tabs.
- **N4 The list runs in the schedule's order,** at every width: Done and settled first, in the order they were finished; then the one that is running; then the rest by their time; last, those not on the schedule.
  - Done ones are struck through with a filled tick and have no action. One that is settled but not Done has a hollow tick and says what became of it ("Waiting For Aunt Dahlia"). The tick stands where the ring was, at the start of the row.
  - An Outcome marked Done or settled before its time moves on the schedule too, to end at that moment, and the time it held is free again. Built today: its tile stays at the later time.
  - A row moves together with its tile, and keeps the keyboard.
  - Only what is shown is sorted. The Plan's stored order stays, because Jeeves gives out times in that order.
- **N5 An open Outcome covers the schedule** until it is closed, and then says its time: "On Today's Schedule at 11:00" / "Change the time". Where three panes fit (W1) the schedule stays instead, marks the open one, and that line is not shown. The list and the schedule are 440 each and the Outcome takes the rest. The schedule only changes width; its hours never move. Choosing an Outcome on the schedule opens it too.
- **N6 Bands.** Side by side, a faint, smooth band joins each row to its tile, in a lighter tint of the tile's own colour and with no outline: green for Done, grey for settled, blue for the rest, a little deeper for the one in focus. The one that is open, has the keyboard or is pointed at has the strongest band, and its tile has a heavier edge and a bar. Because of N4 they never cross.
  - An Outcome not on the schedule has no band, and busy time has none. One split into parts has one row and one band, to the first part that is not over.
  - The bands follow when either side scrolls. When one end is out of view, its band goes.
  - They repeat what the names say, so screen readers skip them, and they take no clicks. There are none in the tabs or when an Outcome covers the schedule, and they go when Focus Mode starts.
- **N7 Changing tabs** takes 400 ms. The top and bottom of each row travel to the top and bottom of its tile, eased with the curve of the bands, and the name travels with them. Actions and details go first, hours and busy time come in on the way, and a tile's time comes last. An Outcome not on the schedule fades out. Going back plays it in reverse, a second press turns it round where it is, and tapping works at once. `source/Now-Phone-Switch.dc.html` holds the movement.
- **N8 Setting a time without dragging.** "Set the time" opens a field with − and +, 5 minutes a press, and the schedule shows where the Outcome will go. Under it: "Ends 12:15. Free until 13:00." Buttons: "Cancel", "Set 12:00". On a phone it opens Schedule with the field in a sheet.
- **N9 Notices.** "You carried on, sir, so I have moved two suggested times." (or "one suggested time.") / "Very good" / "Undo" is above the schedule where that is always in view, and above the tabs otherwise, so that either tab shows it. With no Plan yet the nudge stands in the list: "A moment to plan, sir?" / "One finds the day more obliging when given instructions." / "At once", and the schedule already shows the calendar.

## M Focus Mode

<img src="screens/Focus-Wide.png" width="560" alt="Focus Mode: the day’s schedule in the first pane, the sprint clock and the notes in the other"> <img src="screens/Focus-Start.png" width="560" alt="Start pressed: Today’s Schedule slides to the first pane and narrows, and the clock follows it in. It plays in a loop here"> <img src="screens/Focus-Limit.png" width="560" alt="A passed limit: a line in words above the clock, and the minutes past it in red on the schedule">

More screens: [A Break: the ring turns green and says Break, and its button skips it](screens/Focus-Break.png) · [A sheet from a phone opens beside what was clicked: here over Stop. The words are as approved](screens/Focus-Stop.png) · [No notes yet, and nothing else on the Plan: the schedule holds this and your calendar](screens/Focus-NoNotes.png) · [Started with no day open: there is no schedule, so there is no first pane](screens/Focus-NoDay.png) · [The schedule folded away: its button waits beside Back](screens/Focus-Folded.png) · [1200: the clock and the notes side by side](screens/Focus-1200.png) · [840: the schedule stays the first pane, and the notes go under the clock](screens/Focus-Mid.png).

- **M1** From 840, Focus Mode hides the sidebar. The day's schedule is the first pane; the sprint clock and the notes share the other. At 840 to 1199 the notes go under the clock. On a phone nothing changes.
- **M2 The schedule is to read only.** Another Outcome is started through Stop or Done, as today. One that is not on the schedule is named under it. It folds away with the button in its title bar, which then waits beside Back. With no day open there is no first pane.
- **M3 Starting.** Today's Schedule slides from the second pane to the first and narrows, while the clock and the notes come in behind it. Nothing in it changes height, so Now and Focus Mode use one scale for the hours. Back plays it in reverse, and does not stop the Sprint. `source/Focus-Start.dc.html` holds the movement.
- **M4 The states** keep the words they have. A Break turns the ring green and says "Break". A passed limit is a line in words above the clock, "Limit passed at 11:00 · 22m past", and the minutes past it are red on the schedule.
- **M5 Notes** are saved as you type and say so. Empty, they say "Jot down ideas or links…".
- **M6** The sheets of Stop and Done open as a dialog over the clock, with the words of [At the time limit](../time-limit/README.md) and [Projects](../projects/README.md), F.

## R Rituals

<img src="screens/Ritual-Wide.png" width="560" alt="A ritual step: everything it deals with on the left, each with what you decided. Click one to go to it"> <img src="screens/Ritual-StepDone.png" width="560" alt="The step is done: what you skipped is still there to open, and the main button has the keyboard"> <img src="screens/Ritual-Evening.png" width="560" alt="Evening Shutdown, Resolve Unfinished: the same pattern, with its own answers">

More screens: [The same step at 840: the list is narrower, and still there](screens/Ritual-Mid.png) · [Narrowed below 840 in the middle of a step: the list goes, a count takes its place, and the question has not moved on](screens/Ritual-Narrow.png) · [Process Inbox: every Capture on the left. A long one wraps, and the list scrolls to keep the current one in view](screens/Ritual-Clarify.png) · [Back to one you have answered: the answer is marked, and another one replaces it](screens/Ritual-Changed.png) · [The start of a ritual: one centred column, as there is nothing to list yet](screens/Ritual-Intro.png) · [Daily Planning, one question for the whole step: one centred column](screens/Ritual-Form.png) · [A step that only shows a list: one column of readable width, nothing beside it](screens/Ritual-List.png) · [The end of a ritual: centred, one button, which has the keyboard](screens/Ritual-End.png).

- **R1** Rituals have no sidebar. Building Today's Plan keeps its approved layout.
- **R2 A step that deals with several Outcomes or Captures** lists them all on the left from 840 (304 wide; 440 from 1200), under a count: "2 of 8 settled". Each row says what was decided, or "Skipped". Choosing one goes to it. Back and Skip stay. In Process Inbox the Capture's card has "Edit text" ([Guided clarify](../guided-clarify/README.md), E), and a correction shows in the list too.
- **R3 Changing an answer.** One that is answered opens with its answer marked: "You chose this. Choose another to change it."
- **R4 When the step is finished** the list stays, so that anything can still be changed, and "Next step" has the keyboard: "That is Next, sir." / "Seven settled, one skipped. Anything on the left can still be changed."
- **R5** The intro, a step that is one form or one summary, and the end are one centred column.
- **R6** Narrowed below 840 in the middle of a step, the list goes, "4 of 8" takes its place, and the question stays on the same Outcome.

## K The keyboard

<img src="screens/Keys.png" width="560" alt="The list of keys, on ?. It opens with the keys for the page you are on"> <img src="screens/Focus-Looks.png" width="560" alt="What has the keyboard: a black line 3 thick, the same on every control">

More screens: [On Now the list opens with what Now adds](screens/Keys-Now.png) · [In Focus Mode: only what works here](screens/Keys-Focus.png) · [In a ritual](screens/Keys-Ritual.png) · [With vim keys on, each one is shown beside the key it repeats](screens/Keys-Vim.png) · [In a browser: no key that the browser wants](screens/Keys-Web.png) · [A picker with many: it opens beside what was chosen, typing finds, the arrows choose, Enter takes it](screens/Keys-Pick.png) · [Settings: the keyboard, and Capture over other apps](screens/Settings-Keys.png).

- **K1 Every action has a key or is in a row's menu,** and Tab, ⇧Tab and Enter reach every button. So everything works with the letter keys turned off.
- **K2 The keys.** ⌘ is Ctrl on Windows and Linux.

| Where | Key | What it does |
|---|---|---|
| Anywhere | ⌘K or / | Search |
| | ⌘N or C | Capture (only C in a browser) |
| | ⌘Z | Undo |
| | [ | Fold or open the sidebar |
| | ← → | Between the sidebar, the list and the open Outcome |
| | Tab, ⇧Tab | The next control, the one before |
| | Esc | Close, or Back |
| | ? | The list of keys |
| | ⌘, | Settings (G then , in a browser) |
| | G, then a letter | Go to: I Inbox, N Now, X Next, T Time, L Places, W Waiting For, S Someday/Maybe, P Projects, H Habits, A Statistics, F Folders, D Done, R Trash |
| In a list | ↑ ↓ | Up and down |
| | Home, End | First and last |
| | Enter | Open |
| | Space | Tick |
| | ⇧↑ ⇧↓ | Tick several |
| | * | Tick all |
| | F | Filter |
| On an Outcome, in a list or open | S | Start focus |
| | D | Mark Done |
| | M | Move to another list |
| | P, E, T | Priority, Energy, Time estimate |
| | O, R, B | Folder, Project, Labels |
| | A | Starts after… |
| | Delete | Trash |
| | . or ⇧F10 | Its menu |
| On a Capture that is open | E | Edit the title |
| | ⌘Enter | Clarify |
| On Now, as well | S | Start or Resume |
| | W | Set the time |
| | + | Add to Today's Plan |
| | Y | Re-plan |
| | X | Begin Evening Shutdown |
| | V | Plan or Schedule, where there are tabs |
| | → ← | From the list to its time on the schedule, and back |
| Setting a time | ↑ ↓ | 5 minutes |
| | ⇧↑ ⇧↓ | An hour |
| | Enter, Esc | Set it, leave it |
| Focus Mode | B | Start or skip a Break |
| | D, Q | Done, Stop |
| | N | Write a note. Esc leaves it |
| | [ | Fold the schedule |
| | Esc | Back to Now. The Sprint goes on |
| A question in a ritual, and the clarify questions | 1 to 9 | Choose that answer |
| | ↑ ↓, Enter | Move in the answers, choose |
| | S, Backspace | Skip, Back |
| | E | Edit the text of the Capture, while its card shows it |
| | ← → | To the list, or the answers |
| | ⌘Enter | Next step |
| Building Today's Plan | The keys of a list | In the Plan, in Up Next and on the timeline |
| | +, − | Put it on the Plan, take it off |
| | W | Set the time |
| | ⌘Enter | Next step |
| A picker, a sheet or a dialog | 1 to 9 | Choose that answer |
| | Typing | Finds, where there are many |
| | ↑ ↓, Enter, Esc | Move, choose, close |
| The Projects drawing | Arrows, Enter | Move between Outcomes, open |
| | A | "Starts after" |

- **K3 Letters only type** while a field has the cursor. Keys that the system, the browser or a screen reader owns are not used: in a browser ⌘N and Ctrl+N belong to the browser, so Capture is C there.
- **K4 `?` opens the list of keys,** which starts with the keys for the page you are on. Its foot says which switches are on and has "Change in Settings".
- **K5 What has the keyboard** has a black line 3 thick, the same on every control. A field has a blue edge and the cursor instead.
- **K6 Vim keys** are a switch in Settings, off at first. They repeat keys and change none: J K up and down, H L between panes, GG and ⇧G first and last, U undo. No other letter uses H, J, K or L alone. Text fields stay ordinary.
- **K7 Settings, Keyboard:**
  - "Letter keys" / "S starts an Outcome, D marks it Done. Without them, everything is in the menus". On at first. Off, the single letters, and G with a letter, do nothing.
  - "Vim keys" / "J and K move, H and L change panes, beside the usual keys".
  - "All the keys" / "Press ? on any page".

## C Capture over other apps

<img src="screens/Capture-Over.png" width="560" alt="Control, Command and J, over any app: write, Enter, back to work"> <img src="screens/Capture-Error.png" width="560" alt="It could not be saved: the window stays, and so do the words"> <img src="screens/Settings-Capture.png" width="560" alt="Capture over other apps, in every other state">

More screens: [Just opened: the cursor is in it already](screens/Capture-Empty.png) · [Long words: the field grows to six lines, then scrolls. Nothing typed is cut](screens/Capture-Long.png) · [Closed with words in it, then opened again: they are still there, marked so that typing replaces them](screens/Capture-Kept.png).

- **C1 One key opens a small Capture window over any app,** while Jeeves is running: ⌃⌘J on a Mac, Ctrl+Alt+J on Windows and Linux. J is for Jeeves. It is on at first.
- **C2 The window** has the J logo, "Jeeves", "Capture", the field "What's on your mind?" and "Add". The cursor is in the field. Enter adds, closes the window as soon as the words are saved, and returns to the app you were in. Esc closes it. Under the field: "Enter Add and go back to your work · Esc Close". Long words grow the field to six lines, and then it scrolls.
- **C3 Closed with words in it,** they are kept and marked when it opens again, so that typing replaces them: "Kept from 11:40. Type to replace it."
- **C4 When saving fails** the window stays open with the words: "That was not saved. Your words are still here." / "Try again".
- **C5 Settings, Capture:** "Capture over other apps" / "Opens a small window to write in, whatever you are doing. Jeeves must be running", a switch; and "Its key" / "Works in any app", a button with the key.

| State | What it says |
|---|---|
| Changing the key | "Press the new keys now. Esc leaves it as it was"; the button says "Press keys…" |
| The new key is taken | "⌃⌘K is already used by another app. Still ⌃⌘J." The old one goes on working |
| A key that would stop typing | "Hold Ctrl, Alt or ⌘ with a letter, so that it never types" / "J alone would stop you typing it." |
| Taken when Jeeves starts | "Another app took ⌃⌘J. Choose a different one"; the button says "None", Settings in the sidebar carries a 1, and nothing interrupts |
| Switched off | "Off. Capture inside Jeeves still works". The key's row goes |
| In a browser | "Needs the Jeeves app. A browser cannot do this" |
| A Linux desktop that does not allow it | "This desktop does not let Jeeves listen for keys. In its own settings, give a key to: `jeeves --capture`" / "Copy the command" |

On a phone or a tablet these rows are not shown.

## Decisions

**Before the design,** by the board: the nine under "Decisions already taken by the board" in the brief of 2027-01-01 on [#399](https://github.com/TMaYaD/Jeeves/issues/399).

**2027-01-01,** by the board, while designing:

- The sidebar folds to icons, and opens while pointed at, floating over the page without moving it (F2–F4). The brief suggested that it should not fold.
- The J logo has the corner of the sidebar, open and folded. Folding is a small arrow in the sidebar's own line, not a button in that corner (F2).
- "Jeeves" folds away with the rest of the sidebar (F3). Keeping it beside the page title was tried: the title then no longer stands above its own list.
- From 840 to 1199, folding the sidebar makes two panes. Opening it goes back to one page; opening it by pointing does not (W1, F4).
- When the open Outcome leaves its list, the same one stays open and says so (L5).
- Now on a phone is two tabs, Plan and Schedule (N3).
- Where it fits, Now shows three panes with an Outcome open: the list, the schedule and the Outcome (N5).
- Side by side, bands join each row to its tile, faint, in the tile's own colour and with no outline (N6). Lines at the top and bottom were drawn first and looked too busy.
- Changing tabs is animated along the same curves, over time instead of across the gap (N7).
- Done Outcomes stay in the list on Now, struck through (N4).
- The list on Now runs in the schedule's order, so that the bands never cross: Done ones go to the past in the order they were marked Done, the running one stays current, the rest come later (N4).
- Where the schedule shows without the list, a foot says how many Outcomes are not on it (N3).
- In Focus Mode the day's schedule is the first pane, and it slides there from Now. The sprint clock and the notes share the other (M1, M3).
- A ritual step that deals with several Outcomes lists them on the left, and a click goes to one (R2). The brief suggested one centred column.
- Letter keys act, and vim keys are a switch, off at first (K6).
- Capture over other apps is J for Jeeves (C1), and its window has the J logo (C2).

**2027-01-01,** by the designer. Merging this design confirms them. Those most worth a look:

- An Outcome finished before its time moves on the schedule, to end when it was finished, and frees its time (N4). This changes how the schedule works.
- "Today's Tasks" becomes "Today's Plan", the word in `CONTEXT.md`, and the "Not wholly placed" tray goes (N1).
- Beside its list an Outcome closes with ×, not with the Back arrow (L3).
- On the Projects drawing Enter opens the Outcome and A opens "Starts after" (K2). Projects had Enter and O.
- Focus Mode hides the sidebar, and another Outcome cannot be started from its schedule (M1, M2).
- From 840 to 1199 Now has the tabs of a phone, not one above the other (N3).
- The bands' rules for scrolling, split Outcomes and screen readers (N6), and the timing of the tabs (N7).
- `+` and `−` put an Outcome on the Plan and take it off while building it (K2). No picture shows this, as that screen is not redrawn.
- The title bar counts its actions by the width of its pane (W2).
- Statistics and Settings are one column, 640 wide at most (W3).
- If the Capture key is taken when Jeeves starts, Settings carries a 1 and nothing interrupts (C5).

**2027-01-02,** by the board, for [#1829](https://github.com/TMaYaD/Jeeves/issues/1829): a single Capture opens its own page, and its questions start from there (I1). The rest is in [Guided clarify](../guided-clarify/README.md), D and E.

**2027-01-02,** from [Merge two into one](../merge-two/README.md): "Merge" is last in the selection bar, from two ticked (L7), and "Merge with…" is in a row's menu, with no key (L9), and in the menu of a Capture (I1).

The brief's open questions: 1 is K6, 2 and 3 are M1 and M2, 4 is N3, 5 is C1, 6 is F2, and 7 is the order under "Who builds what".

## What this changes in the issues

| Issue says | The design says |
|---|---|
| [#1226](https://github.com/TMaYaD/Jeeves/issues/1226): show each fact once between the list and the timeline on Now | Settled for every width, phones too (N1, N3) |
| [#1807](https://github.com/TMaYaD/Jeeves/issues/1807): wide windows show the phone layout | Answered by W, F and L |
| [#85](https://github.com/TMaYaD/Jeeves/issues/85): more ways to capture | The part for computers is C. The rest stays there |
| [#1809](https://github.com/TMaYaD/Jeeves/issues/1809): the notice "You carried on", on one page with the schedule | Above the tabs on a phone (N9) |
| [#1809](https://github.com/TMaYaD/Jeeves/issues/1809), [#1813](https://github.com/TMaYaD/Jeeves/issues/1813): what no longer fits is under "Not wholly placed" | It is in Plan with "Set the time", and the foot of Schedule counts it (N1, N3) |
| [#1786](https://github.com/TMaYaD/Jeeves/issues/1786): Projects side by side from 1200 | From 840 too, without the drawing, when the sidebar is folded (W2) |
| [#1787](https://github.com/TMaYaD/Jeeves/issues/1787): Enter opens "Starts after" and O opens the Outcome | Enter opens the Outcome and A opens "Starts after" (K2) |

Earlier designs, changed in the same pull request:

- **At the time limit:** D4, and the nine pictures of Now, which now have the two tabs.
- **Projects:** W3 and `Wide-Keys` (the keys above), `Wide-Outcome` (× for the arrow, and Capture once), and `Day-Now` (the tabs, and no times in the list).

The sidebar in older pictures was only a setting. F decides it, and they are not redrawn.

On `main`:

- `docs/DESIGN.md`: the widths of W1, the sidebar, the three marks of L2, the keyboard line of K5, and "Today's Tasks" on the Now screen.
- `docs/REQUIREMENTS.md` and `docs/CEREMONIES.md`: "Today's Tasks" becomes "Today's Plan", what an Outcome finished early does to the schedule (N4), and Capture over other apps.
- `CONTEXT.md`: nothing new. "Today's Plan" is there already.

## Not decided

- **Whether ⌃⌘J and Ctrl+Alt+J are free on a new installation of each system.** On some keyboards Ctrl+Alt also types characters. Suggested: try both on each system before building C; if one is taken, choose another with J.
- **`jeeves --capture` does not exist yet.** Suggested: build it with C. Without it, the Linux row says only "This desktop does not let Jeeves listen for keys."
- **Two Outcomes finished within minutes of each other, early,** could overlap on the schedule (N4). Suggested: each tile is as long as the time logged on it, at least as high as a name, and they stand side by side where they overlap.

## Out of scope

- A dark theme.
- Redrawing the approved wide screens of Projects and Places and time.
- New steps or rules in the rituals, and how suggested times are worked out, beyond N4.
- The other parts of #85: the home-screen widget, email and messaging.
- The running Sprint in the menu bar or tray, which is built.
- Several Jeeves windows at once.
- Correcting a Capture's text ([#1829](https://github.com/TMaYaD/Jeeves/issues/1829)): it is in [Guided clarify](../guided-clarify/README.md), D and E.
