# Places and time

How Places and times look and behave across Jeeves: the Places and Time pages, making a Place, the two filters, an Outcome's own lines, Next and the rituals. Design issue: [#46](https://github.com/TMaYaD/Jeeves/issues/46).

- **This file** is the specification. Section IDs (G, K, P, E, A, F, O, W, S, T, N, R, H, D) are what issues cite.
- **`screens/`** has a picture of every screen; `screens/html/` has the same screens as static HTML.
- **`source/`** is the design canvas source. Names, dates and distances in it are sample data. "Now" in the samples is Tue 12 Jan, 10:00, in Berlin.
- A [live canvas](https://claude.ai/code/artifact/ef433403-3f6c-4b35-90d0-da224e348a8e) exists for people. This folder is the copy to build from.

Where this file and the canvas source differ, this file wins. The navigation drawer and the Settings list in the pictures are only a setting for the screens: "Projects" there is today's **Folders**, and the counts beside the pages are not part of this design.

## Who builds what

| Sections | Slice | Issue |
|---|---|---|
| E1–E4, E6, E9 | Set a Place's point on a map | [#1709](https://github.com/TMaYaD/Jeeves/issues/1709) |
| E5, D3 | Choose from the matching addresses when I look for a Place | [#1710](https://github.com/TMaYaD/Jeeves/issues/1710) |
| E7 | Read a Place's hours on the clock of where it is, without picking a time zone | [#1711](https://github.com/TMaYaD/Jeeves/issues/1711) |
| O4 | See hours in another time zone in my own time as well | [#1712](https://github.com/TMaYaD/Jeeves/issues/1712) |
| O6 | Set an Outcome's own time on another city's clock | [#1713](https://github.com/TMaYaD/Jeeves/issues/1713) |
| O1, O2 | Read an Outcome's Place, time and due date as plain lines | [#1714](https://github.com/TMaYaD/Jeeves/issues/1714) |
| O5 | Go back to the Place's hours from the time sheet | [#1715](https://github.com/TMaYaD/Jeeves/issues/1715) |
| O3 | Be told when an Outcome is due before its time opens | [#1716](https://github.com/TMaYaD/Jeeves/issues/1716) |
| P3, P4, P5 | Choose errand stops by Place, in the order I want them | [#1717](https://github.com/TMaYaD/Jeeves/issues/1717) |
| P5 (two routes) | See which errand route I have opened when there are two | [#1718](https://github.com/TMaYaD/Jeeves/issues/1718) |
| P5 (no map app) | Copy the addresses of my errand stops, or get the map app, when it is missing | [#1745](https://github.com/TMaYaD/Jeeves/issues/1745) |
| P2, T2 | See every reason an Outcome is waiting on the Places and Time pages | [#1719](https://github.com/TMaYaD/Jeeves/issues/1719) |
| T1 | See when my windows are open over the coming week | [#1720](https://github.com/TMaYaD/Jeeves/issues/1720) |
| N2, N3 | See what opens next, and what is nearest, when Next is quiet | [#1721](https://github.com/TMaYaD/Jeeves/issues/1721) |
| N1 | See which Outcomes have just come back to Next | [#1722](https://github.com/TMaYaD/Jeeves/issues/1722) |
| P7 | See what is due here when I open an arrival notification | [#1723](https://github.com/TMaYaD/Jeeves/issues/1723) |
| O7 | See how far each Place is, and its hours, when choosing one | [#1724](https://github.com/TMaYaD/Jeeves/issues/1724) |
| E8, W3, S | See what uses a Place or a time window before I change or delete it | [#1725](https://github.com/TMaYaD/Jeeves/issues/1725) |
| W1, W2 | Read in words what a time window covers while I edit it | [#1746](https://github.com/TMaYaD/Jeeves/issues/1746) |
| A1, A2 | Know what "Tell me when I arrive" does before the phone asks | [#1747](https://github.com/TMaYaD/Jeeves/issues/1747) |
| R3 | See when a Place opens next before rolling an Outcome over | [#1726](https://github.com/TMaYaD/Jeeves/issues/1726) |
| R1, R2 | Read why an Outcome does not fit its time on the day's timeline | [#1727](https://github.com/TMaYaD/Jeeves/issues/1727) |
| R4 | See a Place's opening times for the week in the Weekly Review | [#1728](https://github.com/TMaYaD/Jeeves/issues/1728) |
| K, R1, H | Tell where and when from the rest at a glance on every list | [#1729](https://github.com/TMaYaD/Jeeves/issues/1729) |
| F3, F4, F8 | Filter for Outcomes without a Place or without a time | [#1730](https://github.com/TMaYaD/Jeeves/issues/1730) |
| F1, F4–F7, D4 | Filter for Outcomes near a point | [#1731](https://github.com/TMaYaD/Jeeves/issues/1731) |
| F1 (its map), D4 | Choose the point of the Place filter on a map | [#1755](https://github.com/TMaYaD/Jeeves/issues/1755) |
| F2, F4, F5, F7 | Filter for Outcomes I could do at a given time | [#1732](https://github.com/TMaYaD/Jeeves/issues/1732) |
| P1, P6 | The map on the Places page | [#1091](https://github.com/TMaYaD/Jeeves/issues/1091) |
| P4, P5 | Route through every stop of my errands on every native platform | [#1457](https://github.com/TMaYaD/Jeeves/issues/1457) |
| D1, D2 | Location and address search on iPhone and Mac | [#1455](https://github.com/TMaYaD/Jeeves/issues/1455) |
| D3 | Location and address search on Linux and Windows | [#1498](https://github.com/TMaYaD/Jeeves/issues/1498) |
| D1 | Arrivals on iPhone | [#1456](https://github.com/TMaYaD/Jeeves/issues/1456) |
| D2 | Arrivals on the Mac | [#1490](https://github.com/TMaYaD/Jeeves/issues/1490) |

Design issues this answers: [#1219](https://github.com/TMaYaD/Jeeves/issues/1219) (Place filter), [#1218](https://github.com/TMaYaD/Jeeves/issues/1218) (time filter). Already built as designed, so in no issue: O8 and the arrival steps in A3.

## G Rules that apply everywhere

- **G1** Only Next hides. No "Show all", no "N hidden", no "I am at…" picker. Without a location, nothing is hidden by Place.
- **G2** The location is read only while Jeeves is open, except for arrivals. It is never stored.
- **G3** A Habit is never hidden and never filtered.
- **G4** Jeeves notes and never blocks. He plans no routes.
- **G5** Every screen with a map works without it, and everything on the map can be reached from the list.
- **G6** Lines marked as Jeeves's are drawn from a pool, once per visit. The pools here extend or replace the built ones.
- **G7** At 320 dp with text at 130%, words wrap and are never cut, and a sheet scrolls while its main button stays.
- **G8** On screen: Place, pin, time window, Outcome. Never: location or venue for a Place, geofence, task, item, tag.

<img src="screens/Small-Places.png" width="200" alt="320 dp, text at 130%: marks wrap, never cut"> <img src="screens/Small-Outcome.png" width="200" alt="320 dp, text at 130%: the lines wrap under their glyph"> <img src="screens/Small-Time.png" width="200" alt="320 dp, text at 130%: the sheet scrolls, Save stays">

More screens: [320 dp, text at 130%: hours stack under the day](screens/Small-Window.png) · [320 dp, text at 130%: setting the point](screens/Small-Point.png).

## K Marks and pins

- **K1** Marks (Place, time, "Elsewhere") are an outlined glyph and slate words with no fill. Tinted chips are for what the user sets about the work: Priority, energy, estimate.
- **K2** A short mark on a list ("opens 11:00") is always in the user's own time.
- **K3** "Just back" stays until the user next opens Next.
- **K4** A solid ring is a Place's area; a dashed ring is a filter's range.

<img src="screens/Key.png" width="560" alt="Every mark and pin, and where each is used">

## P Places page

<img src="screens/Main.png" width="200" alt="Places: map and list"> <img src="screens/Places-Choose.png" width="200" alt="Choosing stops: numbered in the order chosen"> <img src="screens/Places-Navigate.png" width="200" alt="Navigate: up to 10 stops"> <img src="screens/Places-Offline.png" width="200" alt="Offline: the list stands on its own">

- **P1 Map** above the list, with a pin for each Place on the page. A named Place is a square with its Outcomes counted, a one-time pin is round on a stem, Habits show their glyph. Pins too close to tell apart become a stack that opens as a list. The map also opens full screen; tapping a pin shows its Outcomes, Navigate and Edit place.
- **P2 Rows and headers.** The header has the count, the Place and, where it has hours, "Store hours · opens 11:00". A row shows every reason it is off Next: "Elsewhere" and "opens 11:00" side by side.
- **P3 Near each other** is a frame around those Places, not a line above them.
- **P4 Choose stops** is a labelled button. The user ticks Places, not rows, and they are numbered in the order chosen: "Stops keep the order you choose them in." A frame of near Places has "Choose all 3". The foot says "3 stops" and Navigate. Long press still selects Outcomes for bulk edits; Navigate leaves that bar.
- **P5 Navigate.** Google Maps "All 3 stops"; Waze "Next stop only: Hardware store". Past 10 stops: "Google Maps takes 10 stops at a time, so there are two routes. Come back here for the second." An opened route is marked "Opened", with "Open again"; the other is marked "Next". An app that is missing says "Not installed on this phone" with "Get it", and "Copy the addresses" gives the stops in the user's order.
- **P6 States.** Offline: "The map cannot load just now", "The list and Navigate work without it.", "Try again". Location unknown: no dot, nothing "Elsewhere", and one line that says so.
- **P7 From an arrival notification** the page opens at that Place, with a greeting and what is due: "Welcome home, sir." / "Two Outcomes and one Habit await you here."

Jeeves's lines, opened from an arrival: "Welcome home, sir." (only a Place named Home) · "You have arrived, sir." · "Here we are, sir." Nothing at any Place: "Nothing awaits you anywhere, sir." · "No Place has a claim on you, sir." · "The map is quite clear, sir."

More screens: [Full-screen map, one Place selected](screens/Places-MapFull.png) · [Many Places close together: the stack opens as a list](screens/Places-Close.png) · [Navigate: 14 stops become two routes](screens/Places-Navigate14.png) · [Navigate: an app that is not installed](screens/Places-NoApp.png) · [Opened from an arrival notification, at Home](screens/Places-Arrived.png) · [Map loading: pins and list first](screens/Places-Loading.png) · [Location unknown: no dot, nothing Elsewhere](screens/Places-Unknown.png) · [Nothing at any Place](screens/Places-Empty.png) · [Long press: bulk edit only, Navigate has moved out](screens/Places-Bulk.png).

Wide: list and map side by side from 1440 px, pointing at each other: the focused row rings its pin. At 840 px the map is above the list.

<img src="screens/Wide-Places.png" width="560" alt="Places: list and map side by side. The focused row rings its pin"> <img src="screens/Wide-Choose.png" width="560" alt="Choosing stops on the map or in the list, then Navigate">

More screens: [840 px: the map sits above the list again](screens/Mid-Places.png).

## E Making and editing a Place

<img src="screens/Editor-New.png" width="200" alt="1. New Place opens where you are, with the point already set"> <img src="screens/Editor-Name.png" width="200" alt="2. A name, and Save. The rest can wait"> <img src="screens/Editor-FirstAsk.png" width="200" alt="The first map picker: the reason, then the phone asks"> <img src="screens/Editor-NoPoint.png" width="200" alt="After “Not now”: the whole world, with no point">

- **E1 Two steps.** The point on a map, then a name and Save. Hours and arrivals are optional rows. The name starts as the address found, and can be saved as it is.
- **E2 The pin stays still and the map moves.** The map opens where the user is, so the point is already set. The locate icon above the zoom buttons brings the map, and the pin, back.
- **E3 First map picker asks for location,** after Jeeves's reason: "Not now" / "Right ho". Only "Right ho" lets the device ask. After "Not now" he asks again only when the user taps the locate icon. This replaces the ask after the first saved Place.
- **E4 No location:** the whole world, or as far out as the map service allows. Never 0,0. It is turned so that the device's time zone is in the middle, if the map can turn; nothing is asked, stored, sent or said about it, and the language is not used. There is no point, and "Use this point" is off, until the user searches or zooms in.
- **E5 One field** takes an address or coordinates and lists the matches. Not found: "That address is not one I know." / "Check the spelling, or move the map to the point." The map stays where it was.
- **E6 No map:** a message takes its place, the field still works, and "Use where I am" appears.
- **E7 Time zone** comes from the point and is not editable. The Hours sheet names it above the times, always: "Berlin time, the same as this phone" or "Lisbon time, one hour behind this phone", with the user's own time beneath when they differ. Moving the point to another zone keeps the numbers of the hours, on the new clock. A time window used by several Places follows each Place's clock.
- **E8 Delete** says what loses the Place: "2 Actions and 1 Habit lose their Place. Nothing else about them changes. This cannot be undone." Buttons "Keep" / "Delete".
- **E9 Drop a pin** is the same screen with an optional name: "A pin belongs to this Action alone."

Jeeves's lines, first map picker: "If I may know where you are, sir, I can open the map there, and keep Next to what is within reach." · "With your leave, sir, I could start the map where you stand, and keep Next to what is at hand." · "Might I know your whereabouts, sir? The map would open there, and Next would be the shorter for it." Beneath: "I look only while I am open. Without it, everything stays on Next."

<img src="screens/Editor-Search.png" width="200" alt="Searching: an address, or coordinates in the same field"> <img src="screens/Editor-HoursZone.png" width="200" alt="Own hours at a Place in another time zone"> <img src="screens/Editor-NoMap.png" width="200" alt="Offline: a message takes the place of the map"> <img src="screens/Pin-Drop.png" width="200" alt="Drop a pin: the same screen, name optional">

More screens: [Somewhere else: move the map under the pin. The locate icon brings it back](screens/Editor-Point.png) · [The same on a phone set to Tokyo time: the world is turned](screens/Editor-NoPointTokyo.png) · [An address that is not found: the map stays where it was](screens/Editor-AddressBad.png) · [Where I am: the phone could not say](screens/Editor-LocBad.png) · [Editing a Place](screens/Editor-Edit.png) · [Hours from a time window](screens/Editor-HoursWindow.png) · [Deleting a Place that is in use](screens/Editor-Delete.png).

<img src="screens/Wide-Editor.png" width="560" alt="Editing a Place: the map beside the form">

More screens: [840 px: the editor with its map on top](screens/Mid-Editor.png).

## A Arrival

<img src="screens/Arrival-Ask.png" width="200" alt="Turning it on: Jeeves explains first"> <img src="screens/Arrival-Refused.png" width="200" alt="Permission refused"> <img src="screens/Arrival-Approx.png" width="200" alt="Only an approximate location is allowed"> <img src="screens/Arrival-Notification.png" width="200" alt="The arrival notification">

- **A1** The switch says "Once a visit, and only when something is due there."
- **A2** The explanation names the words the device will use: "The phone will ask next. Choose “Allow all the time”."
- **A3** Refused or only approximate: the switch goes back to off, with the way to change it beside it.

Added lines. The reason: "I could tell you the moment you arrive, sir, if the phone would tell me where you are at any hour." · "I should need your whereabouts at all hours, sir, to greet you on arrival." The notification: "Since you are here, sir: five Outcomes."

## F Filters

<img src="screens/Filter-Sidebar.png" width="200" alt="Filter sidebar with Place and Time window"> <img src="screens/Filter-SidebarOn.png" width="200" alt="Filter sidebar, both set: the tick now adds to the Place"> <img src="screens/Filter-PlaceHere.png" width="200" alt="Place filter: opens on where I am, and follows you"> <img src="screens/Filter-PlaceMap.png" width="200" alt="Move the map: a point between three Places, and 2 km">

- **F1 Place:** a point and a range, 100 m to 50 km. It opens on "Where I am", which follows the user; moving the map makes it a fixed point ("Stays here"). The field also takes a named Place, an address or coordinates. A Place matches when any part of its area is in the range. "Shows 5 Places, Home and Library among them."
- **F2 Time window:** a day and hours, or one of the user's windows over the coming seven days. Any overlap counts.
- **F3 "Without a Place" / "Without a time"** are ticks in the sidebar. Alone, only Outcomes without one. With a Place or time chosen the words become "Also those without a Place" and they are added. An Outcome that follows its Place's hours has a time; one at a Place with no hours does not. Both ticked: Outcomes with neither.
- **F4 On Next** matches that are hidden just now sit under "Not on Next just now", each with its reason and no count.
- **F5 Chips.** One chip per filter: "Within 2 km of Hardware store", "Sat 09:00–12:00". A filter and its tick are one chip ("Within 2 km of Hardware store, or no Place"), as separate chips mean "and". Its × clears both.
- **F6 "Where I am" unknown:** the whole Place filter rests, tick included, and the list is unchanged. "Until I do, this filter is resting and Next is as it was." "Allow location" / "Choose a point".
- **F7 Nothing matches:** offers "Widen to 2 km", "Clear filter" and "Also show those without a Place"; with both filters on, "Leave out the Place" / "Leave out the time".
- **F8 The Places page with only "Without a Place"** finds no Outcomes and says why, with "Open Next"; Habits stay under "Habits are not filtered". The Time page does the same with "Without a time".

Jeeves's lines. Unknown: "I cannot say what is near you, sir, without knowing where you are." · "Near you, sir? I should first have to know where that is." Nothing matches: "Nothing within 500 m of Office, sir." · "That neighbourhood asks nothing of you, sir." Both filters: "Nothing answers to both, sir." · "The hour and the place agree on nothing, sir." Places, only the tick: "Every Outcome here has a Place, sir." · "You will find no strays on this page, sir." Time, only the tick: "Every Outcome here has a time, sir."

<img src="screens/Filter-NextPlace.png" width="200" alt="Next, filtered by Place: hidden Outcomes return with a reason"> <img src="screens/Filter-NextOrNoPlace.png" width="200" alt="Next, near a Place or without one: a single chip"> <img src="screens/Filter-TimeDay.png" width="200" alt="Time filter: a day and hours"> <img src="screens/Filter-WhereUnknown.png" width="200" alt="“Where I am”, when that is not known">

More screens: [Ticked with no Place chosen: only Outcomes without a Place](screens/Filter-SidebarNoPlace.png) · [Tapping the field: where I am, and your named Places](screens/Filter-PlaceList.png) · [Place filter, offline: the same screen without the map](screens/Filter-PlaceNoMap.png) · [Next, only without a Place](screens/Filter-NextNoPlace.png) · [The Places page, when only “Without a Place” is ticked](screens/Filter-PlacesNoPlace.png) · [Place filter, nothing matches](screens/Filter-PlaceNothing.png) · [Time filter: from a named window](screens/Filter-TimeWindow.png) · [Next, filtered by time](screens/Filter-NextTime.png) · [Next, only without a time](screens/Filter-NextNoTime.png) · [Both filters on, on the Places page](screens/Filter-Both.png) · [Both on, nothing matches](screens/Filter-TimeNothing.png).

<img src="screens/Wide-Filter.png" width="560" alt="Next: setting the Place filter from the sidebar"> <img src="screens/Wide-NextFiltered.png" width="560" alt="Next, filtered by Place, on a computer that knows where it is">

## O Place and time on an Outcome

<img src="screens/Outcome-Set.png" width="200" alt="Outcome detail: the Place gives the hours. The dashed line ties them to it"> <img src="screens/Outcome-Lines.png" width="200" alt="Place, time and due date: every variation, in the same lines"> <img src="screens/Outcome-TimeWindow.png" width="200" alt="Time context sheet: the Place’s hours are the first choice"> <img src="screens/Outcome-ZoneOnce.png" width="200" alt="One-time, on New York’s clock, with yours beneath">

- **O1 Lines, not chips.** Each fact is a glyph and plain words; the whole line opens its sheet. The order never changes: Priority, energy and estimate on one line, then Place, time, due date, Labels. An unset line is grey and says what is true: "Anywhere", "Any time", "No due date". With no current Action, neither Place nor time is shown. Outcome detail, the sheet in Daily Planning and the wide page use the same lines.
- **O2 Hours from the Place** stand under it, joined by a dashed line between the glyphs, with "Hardware store's hours" beneath. A time of the Outcome's own has no dashed line and says "…, instead of Hardware store's hours".
- **O3 Due before it opens.** If no open time is left before the end of the due date: "Due before its time opens", or "Due before Farm shop opens" when the hours are the Place's. It is only a line. It goes when a change leaves open time before the due date, or when the due date has passed.
- **O4 Two clocks.** Hours on another clock name it, with the user's own beneath in grey: "Mon–Fri 10:00–18:00, your time". Shown only while the two clocks differ, wherever hours are written out: here, the time sheet, the Hours sheet, Places and Time. The days are given too, as they can shift. It is worked out for the coming opening.
- **O5 Time sheet.** The first choice is "Hardware store's hours", already picked when the Outcome follows them, and is the way back to them. Without such a Place it is "Any time".
- **O6 A time zone of its own.** One-time has a "Time zone" field that starts as "Your time", which follows the user. The picker has "Your time", then the clocks of the user's Places, then a search by city or country that works offline. The zone is a city, so summer time takes care of itself; the from date and the days are on it too. A time window has no such field.
- **O7 Place picker** gives the distance and the hours: "1.1 km away · Store hours".
- **O8 Waiting For:** a follow-up date that replaces a time window says so first.

No time zone found: "I know of no such city, sir." · "That one is not in my atlas, sir."

<img src="screens/Outcome-DueEarly.png" width="200" alt="Outcome detail: due before its time opens"> <img src="screens/Outcome-PlacePicker.png" width="200" alt="Place picker"> <img src="screens/Outcome-ZonePick.png" width="200" alt="Time zone: your time first, then the clocks of your Places"> <img src="screens/Outcome-Peek.png" width="200" alt="The sheet in Daily Planning: a pin and one-time hours">

More screens: [Outcome detail: nothing set. Every line keeps its place](screens/Outcome-Unset.png) · [Outcome detail: a time of its own. No dashed line](screens/Outcome-Own.png) · [Outcome detail: hours in another time zone, with yours beneath](screens/Outcome-Zone.png) · [Time context sheet: the Place’s hours in both times](screens/Outcome-ZoneSheet.png) · [Time context sheet: one-time, in your own time unless you say otherwise](screens/Outcome-TimeOnce.png) · [Searching by city or country. This works offline](screens/Outcome-ZoneFind.png) · [Time zone, nothing found](screens/Outcome-ZoneNone.png) · [Outcome detail: its own time, in another time zone](screens/Outcome-ZoneOwn.png) · [Waiting For: the date replaces a window](screens/Outcome-Waiting.png) · [Waiting For, several Outcomes](screens/Outcome-WaitingBulk.png).

<img src="screens/Wide-Picker.png" width="560" alt="Outcome detail: the Place picker opens beside its line">

## W Time windows

<img src="screens/Window-Same.png" width="200" alt="Time window: same hours on chosen days"> <img src="screens/Window-ByDay.png" width="200" alt="Store hours: day by day"> <img src="screens/Window-Night.png" width="200" alt="A window past midnight"> <img src="screens/Window-Delete.png" width="200" alt="Deleting a window that is in use">

- **W1** The editor repeats the window in words, and says what uses it: "2 Actions and 1 Place use it."
- **W2** Past midnight: "Friday's window ends on Saturday at 02:00. It counts as Friday."
- **W3** Delete: "3 Actions lose their time and stay on Next all day. 1 Place loses its hours. This cannot be undone."

## S Settings lists

<img src="screens/Settings-Places.png" width="200" alt="Settings: Places"> <img src="screens/Settings-Windows.png" width="200" alt="Settings: Time windows">

What uses each one is in words ("2 Actions, 1 Habit"), not a bare number. A Place on another clock names it ("Own hours, Lisbon time").

More screens: [Settings: Manage](screens/Settings-Manage.png) · [Settings: no Places](screens/Settings-PlacesEmpty.png) · [Settings: no time windows](screens/Settings-WindowsEmpty.png).

## T Time page

<img src="screens/Time.png" width="200" alt="Time: the sister page, with the coming week on top"> <img src="screens/Time-Empty.png" width="200" alt="Time, empty"> <img src="screens/Wide-Time.png" width="560" alt="Time: list and week side by side, as Places has its map">

- **T1** A strip of the coming seven days: when each window, and each Place with hours, is open. The list says the same in words. Wide: list and week side by side.
- **T2** Rows show the Place, and "Elsewhere" beside "opens 11:00" when both hold.

Empty: "Nothing carries a time, sir." · "No Outcome keeps hours at present, sir."

## N Next

<img src="screens/Next-Back.png" width="200" alt="Next at the shops: one Outcome has just come back"> <img src="screens/Next-Hidden.png" width="200" alt="Everything is waiting: quiet, not empty"> <img src="screens/Next-Refused.png" width="200" alt="Location refused: the same line, with a way on"> <img src="screens/Next-Nothing.png" width="200" alt="Nothing on Next: truly empty, for contrast">

- **N1** An Outcome that has returned by itself says "Just back" until the user next opens Next.
- **N2** A quiet Next says what is coming: "Next to open: 11:00, Store hours" and "Nearest: Hardware store, 1.1 km", each a link.
- **N3** Truly empty: "Clarify a Capture to add an Outcome."

Everything hidden: "Next is quiet, sir, not empty." · "Nothing for this hour and place, sir." Location unknown: "I do not know where you are, sir, so I have left Next as it was." · "Your whereabouts escape me, sir. Next is as it was."

More screens: [Location unknown: one calm line](screens/Next-Unknown.png).

## R The rituals

<img src="screens/Ritual-UpNext.png" width="200" alt="Daily Planning: Up Next"> <img src="screens/Ritual-Timeline.png" width="200" alt="Today’s Schedule: placed after opening, or saying why not"> <img src="screens/Ritual-Shutdown.png" width="200" alt="Evening Shutdown: the Place is closed tomorrow"> <img src="screens/Ritual-Weekly.png" width="200" alt="Weekly Review: when it opens this coming week">

- **R1** Up Next and the timeline: "from 11:00" and the Place, as marks.
- **R2** The timeline says why in full: "Window too short. Framer opens for 30m, this needs 1h 20m." and "Window full. Office hours are taken by your meetings."
- **R3** Evening Shutdown, on Roll Over: "Hardware store does not open tomorrow. It opens Mon 11:00."
- **R4** Weekly Review: when it opens in the coming week, and whose hours those are.

More screens: [Daily Planning: Habits lead with the Place](screens/Ritual-Habits.png).

<img src="screens/Wide-Planning.png" width="560" alt="Daily Planning: the marks in Up Next and on the timeline">

## H Habits

<img src="screens/Habit-Detail.png" width="200" alt="Habit detail: a Place row after Labels"> <img src="screens/Habit-List.png" width="200" alt="Habits list: the Place leads the second line">

The Place leads a Habit's second line, with its glyph. The Place row on the Habit says "Shown wherever you are. A Place never hides a Habit."

## D Device differences

- **D1 iPhone.** The device's own words: "Change to Always Allow". Once refused, the way is Settings, step by step. At most 20 Places are watched: the ones not watched are named first in the list, and on the Place itself ("On, but not watched just now.").
- **D2 Mac.** Arrivals only while it is awake, and the sheet says so.
- **D3 Computers that cannot tell arrivals** have no switch, and nothing greyed out. Without address search, the field takes only coordinates. Refused location: Jeeves shows where to change it on that system.
- **D4 Web.** Nothing is hidden by Place, there is no locate icon, no "You", no arrivals and no "Where I am". A new Place starts from the whole world.

The system dialogs' words are from memory. Check them on a device before the copy ships.

<img src="screens/iPhone-First.png" width="200" alt="The first map picker, after “Right ho”: the iPhone asks"> <img src="screens/iPhone-Ask.png" width="200" alt="Arrivals: Jeeves names the iPhone’s own words"> <img src="screens/iPhone-Twenty.png" width="200" alt="More than 20 Places: the three not watched are named first"> <img src="screens/iPhone-Unwatched.png" width="200" alt="The same, on the Place itself">

More screens: [Then the iPhone asks its second question](screens/iPhone-Always.png) · [Refused: the iPhone asks only once, so the way is Settings](screens/iPhone-Refused.png) · [Mac: arrivals, with the Mac’s own words](screens/Mac-Ask.png) · [A computer that cannot tell arrivals: no switch, nothing greyed out](screens/Computer-NoArrival.png) · [No address search: the map and the typed point remain](screens/Computer-NoSearch.png) · [Location not allowed on this computer: every Outcome shows, with its Place](screens/Computer-Next.png) · [Refused: where to change it, on each system](screens/Computer-Settings.png) · [Web: no locate icon, no arrivals](screens/Web-Editor.png) · [Web: a new Place starts from the whole world](screens/Web-New.png) · [Web: nothing is Elsewhere, and there is no “You” on the map](screens/Web-Places.png) · [Web: the Place filter’s list without “Where I am”](screens/Web-Filter.png).

## Decisions

The first version was built from the decisions of 2026-11-24, recorded in [two](https://github.com/TMaYaD/Jeeves/issues/46#issuecomment-7121520933) [comments](https://github.com/TMaYaD/Jeeves/issues/46#issuecomment-7122119595) on [#46](https://github.com/TMaYaD/Jeeves/issues/46). They stand where nothing here differs.

**2026-12-29**, before the design:

- The design covers Android, iPhone, Mac, Windows, Linux and web, in the light theme only.
- On a Mac, Windows or Linux computer that is allowed to know the location, Next hides by Place as on the phone. On the web nothing is hidden by Place (D3, D4).
- There is a map on the Places page, in the Place editor and on "Drop a pin", and each of them works without it (P1, E2, E9, G5).
- The Place filter is a point and a range, not a choice of Places. A Place matches when any part of its area is in the range (F1).
- The time filter matches everything whose time overlaps the chosen one (F2).
- With both filters on, an Outcome must match both. On Next, matches that are hidden just now show too, with the reason (F4).
- When a follow-up date replaces a time window, Jeeves says so before the change (O8).

**2026-12-30**, with the design:

- Jeeves asks for the location when the first map picker opens, not after the first saved Place (E3).
- A Place's time zone comes from its point. The user does not pick it (E7).
- An Outcome's one-time time can have a time zone of its own (O6), and hours on another clock show the user's own time beneath (O4).
- Both filters have a "without one" tick (F3).
- Place, time and due date on an Outcome are plain lines, not chips (O1).
- An Outcome due before its time opens says so (O3).

**2026-12-30**, questions the design had left open:

- The map service is OpenFreeMap, at no cost. It does not promise to stay available, and every screen works without the map (G5). The plan of the first map story confirms that it works on all six platforms.
- An existing Place whose time zone was picked by hand takes the zone of its point, as every other Place does. Its hours keep their numbers, so it can open at a different real time than before (E7).
- With more than 20 Places switched on, an iPhone watches those where something is due, nearest first. Known limit, accepted: it can miss a Place if something becomes due there while Jeeves is closed (D1).
- A filter on a fixed day clears itself once that day has passed (F2).
- The time chosen in a filter is in the user's own time zone (F2).
- A window from Friday 20:00 to 02:00 matches a filter for Saturday 01:00 (F2).
- Only the current Action's Place and time count for a filter, not those of planned Actions (F1, F2).
- A filter on a named Place moves with that Place, and clears if the Place is deleted (F1).
- On Waiting For, the "Follow up from" date counts as a from-date (F2).
- In Up Next, an Outcome must match both the planned day and the filter (F1, F2).
- A filter does not change arrival notifications (F, A).

## What this changes in the issues

Points where the design differs from what was built or decided before it. The stories in "Who builds what" already follow the design.

| Built or decided before | The design says |
|---|---|
| The location is first asked for after the first saved Place | When the first map picker opens (E3) |
| The user picks a Place's time zone | It comes from the point (E7) |
| Outcomes with no Place, or no time, never show while that filter is on | A tick adds them (F3) |
| Place, time and due date are chips on an Outcome | Plain lines (O1) |
| [#1091](https://github.com/TMaYaD/Jeeves/issues/1091): a Place with no Outcomes has no pin | One that has only Habits has a pin, with their glyph (P1) |

## Not decided

- How a point becomes a time zone (E7). It must work offline. Suggested: a lookup that ships with the app.

## Out of scope

Setting a Place or a time while clarifying (see [guided clarify](../guided-clarify/README.md)); "When I'm at" in the Weekly Review; Projects replacing Actions; turning @Labels into Places; route planning; booking Outcomes onto weekdays; a dark theme.
