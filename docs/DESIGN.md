# Design System Document

<!-- This document describes the current state of the system. Rewrite sections when they become inaccurate. Do not append change logs. -->

This document outlines the core aesthetic and functional principles of our design system.

## Reference design prototypes

Seven design references are canonical. Epic-level design work extends them; new surfaces must match their design language and this document's tokens:

| Project | Covers |
|---|---|
| [Jeeves — Focus Mode](https://claude.ai/design/p/e324ad40-21d8-4572-b90c-5356cc0839ce?file=Focus+Mode.html) | Mobile execution surfaces: Today's Plan list, Focus Mode sprint ring (Monastic / Paced / Instrument variants), sprint-resolution bottom sheet (replaced by "Approach stopped"), Break, Task-complete — in light and dark themes, with tag-density options. |
| [Jeeves — Daily Execution Layer](https://claude.ai/design/p/6a1ed3d8-1b97-4abd-8f45-0315ca69bc07?file=Jeeves+Daily+Execution+Layer.html) | The full desktop day loop (1440px sidebar shell): Morning planning (clarify → energy → selection → estimates) → Agenda → day timeline → Focus → Shutdown (dispositions + journal), plus a mobile companion panel. Also the desktop-layout reference for cross-platform work. |
| [Jeeves — System Trust guardrails](https://claude.ai/artifact/4cwXKxksQeWFdNesbQvAFQ) | The guardrail surfaces of TMaYaD/Jeeves#45: the Banner's Bertie buttons and swipe dismiss, the Now screen's empty-state nudge, Inbox too full, System Trust in Settings, the Weekly Review's Bypassed step — light and dark. |
| [Day timeline and sprints](proposals/day-timeline-and-sprints-design.html) | The epic-level pass for TMaYaD/Jeeves#43, phone first and then wide: the day timeline with suggested-time tiles beside hatched calendar events, Autoflow chunking and batching, the Timeboxed switch on the estimate and its red overflow dots, Focus Mode's "Sprint N" with hint dots, short and long breaks, and the capacity bar — light and dark. Open the file in a browser. |
| [Jeeves — Habits](https://claude.ai/artifact/PNwLJBVCVMv6QTG7MRSLRR) | Every habit surface of TMaYaD/Jeeves#400: list, detail, field editors, Check-in, Planning, Shutdown, Focus, reminders. |
| [Places and time](https://github.com/TMaYaD/Jeeves/blob/ec325aeeb4553a24cbd4531da6d448de8427e738/places-and-time/README.md) | TMaYaD/Jeeves#46: Places, Time, filters, Outcome lines, Next, rituals, devices. |
| [Projects](https://github.com/TMaYaD/Jeeves/blob/ec325aeeb4553a24cbd4531da6d448de8427e738/projects/README.md) | TMaYaD/Jeeves#1340: the Projects tab and page, what starts after what, choosing a Project, the Outcome's screen, Someday/Maybe, Done and Trash, lists, Search, the day, Focus Mode, wide screens. |

The first two are accessible via the claude_design MCP (`https://api.anthropic.com/v1/design/mcp`, auth via `/design-login`); the third and fifth are claude.ai canvases; the last two are on the `design` branch.

### Epic-level design precedes stories

Stories with UI work wait for an approved design; this keeps the experience coherent instead of accreting per-story patches. The [`design` branch README](https://github.com/TMaYaD/Jeeves/blob/design/README.md) says how a design is made and approved.

## Brand

### Logo marks

Two marks, one brand — choose by context, not preference:

| Mark | Role | When to use |
|---|---|---|
| **Pointillist** | Primary | Anywhere pastels render ≥ 32 px: app icon, onboarding, splash, marketing, large chrome |
| **Signature** | Backup | Single-colour contexts, dense UI ≤ 32 px, favicons, monochrome print |

### Design tokens

```
INK    #1A1A2E   — base text / dark background
BRAND  #2667B7   — Jeeves Blue; always the Signature tittle
WHITE  #FFFFFF

Pointillist dot palette (top→hook order):
  brand  #2667B7   sky  #60A5FA   lav  #C4B5FD
  peach  #FDBA74   blush #F9A8D4  mint #6EE7B7
  butter #FDE68A

Wizard footer tokens:
  SKIP_GREY      #6B7280   — Skip button foreground (de-emphasised escape hatch)
  ACCENT_WEEKLY  #059669   — Weekly Review accent (emerald)
  ACCENT_DAILY   #2563EB   — Daily Planning accent (blue)
```

### Canonical source files

`app/assets/brand/` contains the eight authoritative SVGs:

| File | Description |
|---|---|
| `logo-pointillist.svg` | 7-dot mark, transparent, light surface |
| `logo-pointillist-on-dark.svg` | same + per-dot `rgba(255,255,255,0.85)` hairline |
| `logo-pointillist-appicon.svg` | dots on INK rounded-square plate (256 viewBox, rx=56) |
| `logo-signature.svg` | Calligraphic j, INK stem + BRAND tittle, transparent |
| `logo-signature-on-dark.svg` | WHITE stem + BRAND tittle, transparent |
| `logo-signature-appicon.svg` | WHITE stem + WHITE tittle on BRAND plate |
| `wordmark-light.svg` | Pointillist + "Jeeves" (Manrope 700, INK) |
| `wordmark-dark.svg` | Pointillist-on-dark + "Jeeves" (Manrope 700, WHITE) |

Raster icons (`icon-source-1024.png`, `icon-adaptive-fg-1024.png`) are generated
by `tools/generate_icons.py` — treat the SVGs as source of truth, not the PNGs.

### Flutter widget — `JeevesLogo`

`app/lib/widgets/jeeves_logo.dart`

```dart
JeevesLogo(
  variant: JeevesLogoVariant.auto,  // auto | pointillist | signature | wordmark
  size: 64,                          // mark height/width in logical pixels
  onDark: null,                      // null → inferred from Theme brightness
  appIcon: false,                    // true → plated variant (INK/BRAND plate)
)
```

**Auto-swap rule:** `variant: auto` (default) selects **Signature** when
`size < 32`, otherwise **Pointillist**.

**Clear space:** the widget applies `Padding(EdgeInsets.all(size * 0.5))`
automatically. Do not add extra external padding expecting a tight bounding box.

**Minimum size:** `size >= 16` (asserted). Below 16 px even Signature is illegible.

### Usage rules (must hold everywhere)

- ✅ Clear space ≥ 0.5 × mark height on all sides (widget-enforced)
- ✅ Pointillist only at ≥ 32 px
- ✅ Signature tittle always BRAND `#2667B7`, never recoloured
- ✅ Signature stem: INK on light, WHITE on dark — use `onDark`, not ColorFilter
- ✅ On dark: Pointillist dots direct-on-background with per-dot hairline
- ❌ No stretch, rotate, outline, drop-shadow, or gradient fills
- ❌ No white plate behind Pointillist on dark surfaces

### Platform icons

App icons are generated from `assets/brand/icon-source-1024.png` using
`flutter_launcher_icons`. Re-run after any brand update:

```sh
cd app && dart run flutter_launcher_icons
```

Web icons and the 32 px favicon are produced by `tools/generate_icons.py`.

## Brand Identity

### Color Palette
Our color palette is designed for a **light** color mode, prioritizing clarity and user experience.
*   **Primary Color**: `#2667B7` — the main accent, for calls to action and primary interactive elements.
*   **Secondary Color**: `#1E4F8F` — a deeper shade supporting the primary, for less prominent components and secondary actions.
*   **Tertiary Color**: `#4A5568` - A sophisticated gray-blue accent, providing depth for highlights or decorative elements.
*   **Neutral Color**: `#4A5568` - This versatile neutral forms the foundation for backgrounds and general UI surfaces.

**Amber (`#F59E0B`) means "worth your eye, not your action."** One meaning covering its uses: the capacity bar's approaching-a-limit segment (§ Capacity bar), the sync indicator's calm state (§ Sync health), and the start of the sprint ring's overtime blend, which runs from amber to red. Read narrowly as "warn", the later uses would look like drift; read as above, they are the same statement about the same kind of thing. **Amber is spent on those three.** Red means a limit has been passed: the capacity bar over capacity, and a Timeboxed Action's sprint dots started past the limit. It is not available for a transient or in-progress state — see § Sync health for why a "working on it" indicator should not be a colour at all.

**Priority** colours come from the logo palette and never from red or amber:

| Level | Fill | Word |
|---|---|---|
| High | peach `#FDBA74` | INK `#1A1A2E` |
| Medium | butter `#FDE68A` | INK `#1A1A2E` |
| Low | sky `#60A5FA` | INK `#1A1A2E` |

### Typography
Our brand font is **Manrope**, used consistently across every surface of the app. Manrope ships as an embedded variable font (`assets/fonts/Manrope-VariableFont_wght.ttf`) so the app works without internet access.
*   **Headlines**: `Manrope` - Modern and highly legible for titles and headings.
*   **Body Text**: `Manrope` - Ensures readability for all long-form content.
*   **Labels**: `Manrope` - Clear and concise for UI labels and interactive elements.

## Visual Language

### Roundedness
The canonical radii scale is the reference design system's tokens (`jeeves.css` in the Daily Execution Layer project — see Reference design prototypes above):

*   **2px** (`--radius-xxs`) — buttons: primary, soft, outline, text, icon
*   **4px** (`--radius-xs`) — chips, tags, badges, small meta, inputs, segmented controls (the default small radius)
*   **6px** (`--radius-sm`) — cards, rows, sheets, and most surfaces (the default surface radius)

**Pill radii are out** — including on chips. Only genuine circles (status dots, the sprint ring and its button) stay circular, and on/off switches keep Material's track, which cannot be reshaped. [`theme.dart`](../app/lib/theme.dart) gives Material's components these corners.

### Spacing
We maintain a **normal (2)** level of spacing, balancing information density with visual comfort.

### Icon vocabulary
A handful of glyphs carry a fixed meaning across the app. They are reserved: a
screen wanting one of these meanings uses the glyph, and a screen wanting a
different meaning uses a different glyph.

*   **`+` / `Icons.add`** — **reserved** for *add to the list or context I am
    currently looking at*: task detail's planned Action and context tag
    (`task_detail_screen.dart`), the clarify surface's carve and merge
    (`capture_outcomes_section.dart`), and the folder and person-tag pickers.
    Never for capture — capture is global, and a `+` in the title bar reads as
    "add an item *here*".
*   **`Icons.move_to_inbox`** (filled) — the global **Capture** action, pinned in
    the title bar (`capture_action.dart`). The glyph names the destination: a
    tray with an arrow going into it is Capture → Inbox.
*   **`Icons.inbox_outlined`** — the **Inbox as a destination**: drawer nav,
    empty states, and "Captured from" provenance. An action and the place it
    delivers to must not share a glyph.
*   **`Icons.account_tree_outlined`** — a **Project**, everywhere; never the Folder glyph.
*   **`Icons.filter_alt_outlined` / `Icons.filter_alt`** — the **filter**
    sidebar's pinned title-bar slot: outlined with no filter set, filled while
    one is.
*   **`Icons.bolt` / `Icons.bolt_outlined`** — **energy**, wherever an energy
    level is shown or set.
*   **Routing destinations** — Next Action, Waiting For, Someday, Done and Trash
    take their label, glyph and colour from
    `routing_destination_style.dart`; every picker reads it.

The rule that generates these: **in the title bar and drawer, an outlined glyph
names a place and a filled one names an act** — outlined Inbox for the
destination against filled `move_to_inbox` for the action, and filled
`Icons.play_arrow_rounded` for task detail's Start focus. The distinction reads
with no colour at all (cf. § Sync health).

### Wizard footers — one forward affordance at a time
The Weekly Review and Daily Planning Ritual footers expose a single forward
affordance, never two. The footer reserves one fixed-size slot on the right
and renders exactly one button into it:

*   **Skip** — secondary, outlined, `SKIP_GREY` (`#6B7280`) foreground. Shown
    (always enabled) while the current step's per-item cursor still has items
    to consume. It advances the cursor by one, never across steps. On the
    three Clarify Inbox steps it instead sets the rest aside: the step jumps
    to its last page; Back returns to the skipped-from Capture.
*   **Next step** — primary `FilledButton` in the screen's accent
    (`ACCENT_WEEKLY` `#059669` for Weekly Review, `ACCENT_DAILY` `#2563EB` for
    Daily Planning). Shown when the cursor is spent, or the step has no
    per-item cursor. It crosses into the following step. It is disabled only
    while a list-driven step's snapshot is still loading. Inbox flow: **Done**, ink.

The two are mutually exclusive and swap inside the same fixed-width, fixed-height
slot, so the button's shape, size, and position never shift across the swap.
Skip is the de-emphasised escape hatch; Next step is the emphasised path of
progress.

While the wizard's page transition is animating, the footer slot absorbs taps.
The footer swaps to the incoming step's widget the moment the step index
changes, which would otherwise put an identically-positioned forward button
under the user's finger mid-transition — a double-tap must advance exactly
one step. This absorption is owned by the `Wizard` widget.

### Ceremony intro step — the duration-estimate briefing
The Daily Planning and Weekly Review wizards open on a shared intro step
(`app/lib/widgets/ceremony/intro_step.dart`) that sets expectations before the
numbered steps. It is a real first `PageView` step but is **excluded from the
progress-segment count** via `Wizard.leadingNonProgressSteps`: on the intro the
segmented bar renders empty and the "Step N of M" narration is suppressed
(the step passes an explicit empty subtitle), so the working steps still read
"1 of 5" / "1 of 4". Its title is neutral UI ("Before we begin"); the persona
lives in the body.

The body is a single Jeeves-speak sentence (§ Voice) with the time estimate
rendered **inline** as a bold, larger, accent-coloured run — the scannable
focal point sits inside the sentence, not stacked above it. The estimate is an
approximation: 2m per Capture and 30s per Outcome to be walked, plus a flat 5 for Daily
Planning's Energy/Time checks and selection (Weekly Review adds no flat),
rounded up to the nearest 5 and floored at 5 so a zero-item ceremony reads
"about 5m", never "0"; durations use the shared `h`/`m` form (`3h 30m`). At zero items the copy switches to a shared
light-day pool. Copy is drawn once per performance from a seedable pool (the
`elapsed_timer_widget.dart` / `onboarding_card.dart` idiom). The proceed
control rides the standard footer's fixed slot but carries a **Bertie-speak**
label (`WizardFooter.nextLabel`, e.g. "Right ho", "Tinkerty-tonk") — the user
answering Jeeves — and is enabled except while starting a Weekly Review session; the label shrinks-to-fit rather than
truncate. System back on the intro exits the ceremony (it is the first step);
back from the first item of the following step returns to the intro.

### Terminal verdicts share the slot the destinations vacate
Where a surface collects routing destinations *and* one terminal verdict, the
verdict occupies the slot a withheld destination leaves behind, laid out by
the same parent as the destinations — not positioned to match them by hand.

The clarify surfaces are the reference case. Their routing bar offers four
destinations — Next Action, Waiting For, Someday, **Already done** — and
withholds **Trash** on a Capture. The Capture-level verdict renders in that
vacated slot, through the same button as the destinations, so its horizontal
inset, height, corner radius and the gap above it are theirs by construction.
Where offered, **Make it a Habit** sits between Someday and Already done. In
the wizards it opens a bottom sheet, like the Waiting For person picker; the
standalone Inbox clarify screen opens the new Habit's detail instead.

Exactly one verdict shows at a time, and its label swaps with meaning:
**"Done with this
Capture"** once the Capture has yielded at least one Outcome, **"Discard
Capture"** at zero. Each takes its meaning's colour — `#16A34A` (routing-Done
green) for the completing verdict, `#DC2626`
(routing-Trash red) for the discarding one. Discard is a legitimate
clarification verdict, not a destructive escape hatch, so it earns that slot
rather than sitting permanently beside the happy path where it would read as a
warning. Neither verdict opens a confirmation dialog.

## Voice

Jeeves is the app's persona — a valet in the mould of P.G. Wodehouse's Jeeves;
the app speaks as Jeeves would to Bertie Wooster: deferential, unflappable,
drily witty, a step ahead. The UI is an interface TO Jeeves — the user hands
him things and he keeps them. Three registers, kept distinct:

- **Jeeves speak** — Jeeves's own utterances (onboarding, empty states, nudges,
  ceremony sign-offs, timer remarks). First person ("I/me/let me"), addresses
  the user as "sir", archaic-formal, dry understatement, no exclamation marks,
  no emoji, short. Authored as what Jeeves RECEIVES ("tell me", "leave it with
  me"), never as UI instructions ("tap the field above"). Carries a consistent
  visual treatment — inline weighted text set apart from ordinary copy: a bold
  header line (15px, w700, ink) over a lighter subtitle (w500, muted), the same
  treatment the nudge banner and the elapsed-timer `voiceStyle` use.
  There is no single shared Jeeves-text widget yet; each surface styles inline
  to this shape. Always written as a POOL of alternatives, one picked at random
  per occasion, so the app doesn't repeat itself — `nudge_banner.dart` (a pool
  keyed to the day) and `elapsed_timer_widget.dart` (a seedable `Random` draw)
  are the reference implementations; the onboarding card, the Inbox empty state
  and `two_minute_lines.dart` (the guided two-minute offer and time-up lines)
  follow the latter, seedable for deterministic tests.

- **Bertie speak** — the USER's voice answering Jeeves: breezy upper-class
  affirmatives ("Right ho", "Push on", "Very good"). Used ONLY on an affordance
  that directly replies to a Jeeves utterance (the Daily-Planning and
  Weekly-Review nudge-banner CTAs answer Jeeves's nudge → Bertie speak). A
  control that isn't answering Jeeves (Inbox "Add", "Save", "Start fresh") is
  NOT Bertie speak — it stays neutral.

- **Neutral UI** — plain functional labels for everything that isn't Jeeves
  talking or the user answering him.

Vocabulary follows CONTEXT.md's domain terms and Avoid lists (a Capture is never
a "todo", "item", "thought", or "note").

**One surface deliberately opts out of the Jeeves register: the sync-health
screen.** It is where a user lands when they suspect something is broken.
Character in that moment reads as evasive — a valet's understatement about data
the user is worried about is the wrong instrument. The Jeeves register stays where
the app is helping rather than accounting for itself. The opt-out is asserted by
test (`sync_health_copy_test.dart`), so reintroducing the persona there means
deleting a test to do it. See § Sync health.

## App title bar

One shared bar carries every screen's chrome (`AppTitleBar`,
`app/lib/widgets/app_title_bar/`).
It is a `PreferredSizeWidget` mounted in `Scaffold.appBar` (with `wrapTitle`,
first in the page body instead, its height not being fixed), configured
**entirely by constructor parameters passed top-down** — never by a provider or
`content_for`-style slot written into from below, which during a route
transition would race between outgoing and incoming screens. Every screen
adopts it: the shell list routes (via `AppShell`, one bar keyed off route
state), task detail, clarify, settings, import, search, active focus, the
three ceremonies (via the shared `Wizard`), and the Re-clarify sub-flow
(`ReclarifyRoute`, pushed by `ProcessToHandlers._reclarify`, #519) — the one
adopter reached via `Navigator.push` rather than a `router.dart` route. The
auth routes keep their own minimal chrome.

### Anatomy

Left to right:

    [leading] [overline / title] [badge] … [page actions] [pinned capture] [pinned filter] [⋮]

*   **leading** — `drawer` on the shell list routes, `back` on pushed routes,
    `none` inside a ceremony (which has no unguarded exit). The screen names
    which; the bar never inspects the router. A screen whose way out is a `go`
    or is guarded passes its own `onLeadingPressed`. A screen that must gate the
    way out while a route transition is in flight passes `leadingEnabled: false`
    — the leading renders visually disabled (`onPressed: null`) rather than
    tappable (Clarify does this while `_routing`).
*   **overline** — the small label, with an optional icon, that sits above the
    title and names what the title belongs to: the folder above a task title,
    the ceremony above a step title. 12px, w600, 0.8 letter-spacing, grey
    `#6B7280`. Optional; when absent the bar is one row shorter.
*   **title** — a plain string, 20px w700 `#1A1A2E`, one line, ellipsised. It
    gets whatever width the actions leave. Screens needing richer chrome (a
    search field, a progress bar) put it in the content region flush beneath
    the bar; the bar has no below-title slot.
*   **badge** — an optional count beside the title (the Inbox's unprocessed
    count). A typed parameter, not a number smuggled into the title string; it
    costs no action slot. 4px radius per Roundedness below.
*   **page actions** — the screen's own icon actions, declared in priority
    order and laid out **ascending in priority left to right**, so the
    highest-priority sits nearest the pinned slot. Each carries a stable
    `Key` and a label, used as its tooltip in the bar and its row text in the ⋮
    menu. An action may override its foreground colour to stay a call to action
    (task detail's Start focus keeps the primary blue `#2667B7`).
    `AppShell` supplies the shell list routes' page actions from route state:
    Now's Re-plan and Add while a session is open, and the Inbox's Clarify
    (`Symbols.sweep`, the Re-clarify glyph) while it holds a Capture.
*   **pinned capture** — the fixed action slot reserved for capture. Identical
    position on every screen that pins it; never overflows. It carries the
    reserved capture glyph, never a plain `+` (§ Icon vocabulary). The Inbox is
    the one screen that suppresses it — its `QuickAddBar` already captures.
*   **pinned filter** — right of capture, on the filtered screens (REQUIREMENTS
    § Filter Sidebar); opens the filter sidebar. Never overflows. Outlined
    funnel with no filter set, filled while one is; the tooltip says which.
*   **⋮ overflow** — renders **only** when something overflowed, rightmost of
    all.

### Action budget

The number of action buttons is budgeted by **screen-width breakpoint**, not by
measured available width: a fixed budget is deterministic and testable, where
measuring creates layout feedback loops and per-device surprises.

| Width | Total action buttons (incl. the pinned action and the ⋮ when shown) |
|---|---|
| < 600 px (phone) | 3 |
| 600–1023 px | 4 |
| ≥ 1024 px (desktop) | 5 |

When the page actions plus the pinned actions fit the budget, everything
renders and there is **no ⋮**. Otherwise the ⋮ claims a slot too, and
the bar holds `budget − 1 − pinned` page actions, where `pinned` counts capture
and filter. Either way the rest — always the lowest-priority tail — move into
the ⋮ menu in priority order. On a phone with a pinned capture: two actions
render `[Action 2][Action 1][Capture]`; three render
`[Action 1][Capture][⋮ → Action 2, Action 3]`.

Because placement moves with the breakpoint, tests never `find.byKey` a bar
action directly — see the finder helper in [TESTING.md](./TESTING.md).

Bar surfaces follow the canonical 2/4/6 scale (§ Roundedness) — the badge and
any chip in the bar are 4px, never pills.

## Interaction Patterns

### Managing tags, folders, sublists and people
Settings → Manage opens one list per kind (row: name, active-Outcome count);
tapping a row opens a bottom sheet with Rename, Merge into…, Delete and — for
tags only — Recolour. Merge targets are the same kind only. Merge and delete
confirm in a dialog that says what happens to the Outcomes and that it cannot
be undone. Sublists list in the user's own order, which a drag handle
rewrites; a row offers Rename, Merge into… and Delete; deleting one leaves its
Outcomes in the default list.

### Someday/Maybe and Sublists

| Element | Contract |
|---|---|
| Nav | The drawer lists the default Someday/Maybe list, then the user's Sublists in the order they set, each indented under it and carrying its Outcome count. |
| Sublist page | A filtered list in the Folder idiom, with the sidebar funnel and the filter bar. |
| Outcome detail | A Sublist row beside the Folder row, shown only while the Outcome waits in Someday/Maybe. |
| Sublist assignment | Never stamps the Outcome's clarified time. |

### Named time windows
Settings → Manage lists the user's named time windows beside the label, folder and people lists.

| Element | Contract |
|---|---|
| Manage list | One row per window: its name, its hours in words ("Mon–Fri 09:00–17:00"), and the number of actions using it. The title bar's New action makes one; tapping a row edits it. An empty list says so in Jeeves's voice, from a pool. |
| Editor | A name, and the hours of each day: the same on chosen days, or day by day. An end before the start is the next day, and is labelled so. |
| Save and Delete | Save stays disabled until the name and the hours are acceptable. Delete asks how many actions and places lose the window; the places lose their hours, and the window goes. |
| Chip | The Time context chip reads the window's name, or "from <place>" when the Action's place supplies the hours, and its sheet offers the user's windows beside the one-time time. Picking a window attaches it; a one-time time replaces it. The clarify card's Capture shape has the same chip (TIME field) and sheet, drawn through the same view: a draft at a named Place with hours and no time of its own shows those hours, as the Outcome's chip does for the Action's Place. Its Outcome shape shows the current Action's time through that chip, and drops the field when the Outcome has no current Action. |
| Time page | A drawer page, in the Waiting For idiom: one group per named window, its hours in the header, then a "One-time" group. Each row says "On Next", "Elsewhere", or when its time opens — glyph and words carry it, never a colour. |

### Ceremony back navigation
System back inside a ceremony mirrors the footer Back affordance — it invokes
the exact callback the active step's footer renders, retreating the per-item
cursor, then the step. An open filter sidebar closes on back. Inside the
wizard the performance stays in-progress. When footer Back is unavailable
(first step, first item — or a completion screen), system back exits the
ceremony to the execution home (`/focus`, user-titled "Now") — never to the
launcher — and abandons the performance. The contract is uniform across all
three ceremonies and every launch path (button, nudge banner, notification
deep-link). Implemented by `CeremonyPopScope`
(`app/lib/widgets/ceremony/ceremony_pop_scope.dart`), which wraps each
ceremony screen.

### Filter sidebar
A right-side end drawer headed Filter, with Clear all beside it. Energy: bolt heading, Low, Medium and High chips, purple when selected. Time estimate: timer heading, one single-select `≤` chip per option, blue. Labels: the cloud. Tags render as `@`-text in three size steps (12/13/15 sp) by count relative to the busiest visible tag, in alphabetical order ignoring case; every eligible tag shows. A selected tag is a badge: its text in bold on its tag colour at 15% opacity, 4px radius. The Outcome context-tag editor reuses the cloud with unused tags included, `Find…` always shown and `Add "name"` for an unknown name. For one Outcome, several or a Habit, the Edit Labels sheet is that cloud alone; Clarify lists applied Labels with a dotted-circle `+` that opens it.

### Long-press multi-select
Batchable lists enter multi-select on **long-press**. A **contextual bar** shows above the list (not in the app bar, which the shared title bar owns): the selected count, a per-batch preview where relevant (total planned time), Select all, Clear (×) and a primary commit button. Cards swap trailing actions for a leading checkbox; a tap toggles. Deselecting the last item exits the mode. Each toggle fires a light haptic.

Used on Build Today's Plan (commit "Add to Today") and the Next, Someday/Maybe, Sublist, Waiting For and Folder lists, whose bar offers Folder, Project, Labels and Status, a word under each glyph, plus Sublist on the Someday/Maybe and Sublist lists. Done, Trash and NOW never enter the mode.

**Select all checkbox.** Tri-state: unchecked, dash or checked as no, some or all visible selectable rows are ticked. Labelled "Select all", or "Deselect all" when all are; acts on visible rows only. Heads Add to Today's Plan, Bulk add, the lists' bar, Build Today's Plan; the last two exit the mode.

### Capacity bar — two-tone fill
The Plan Summary capacity bar fills in two segments. Minutes from Outcomes with a real time estimate render in the load-status tone — green (`#16A34A`) at or below 0.8 of available time, amber (`#F59E0B`) up to 1.0, red (`#DC2626`) over — keyed off the *combined* ratio so the warn/over thresholds are unchanged. Minutes contributed by selected Outcomes that carry **no** estimate (counted at the configurable default, see REQUIREMENTS Daily Planning Step 5) render immediately after them as a lighter-blue segment (`#93C5FD`, Tailwind blue-300 — same family as the Daily Planning accent `#2563EB`). The lighter blue marks that provenance; the estimate-less cards look like any other card (no chip). When nothing is counted at the default the bar is a single status-tone fill, unchanged. The bar keeps its 10px height, 4px corner radius, and `#E5E7EB` track.

### Timeline tile
A Plan entry's suggested time, drawn at the day's scale: 1.2 px a minute in the stacked layout, 1.5 in the two-pane one. The day is part of the page, not a box of its own. Calendar events stand in their own column; with none, the tiles take the whole column. A tile shows only what fits its height and text size.

| Element | Contract |
|---|---|
| Tile states | Upcoming `#E6EFFA` on a `#2667B7` border; running `#2667B7` on `#1E4F8F` in white, with a live dot; done `#E5F5EB` on `#16A34A`, with a check; not started no fill and a dashed `#667085` border. |
| Tile rows | Under 40 px one line: the title and the Sprint count. From 40 px a meta line; from 56 px the tags; a piece of two hours or more lists the Sprints it ran. The lines are measured at the text size in force, so large text makes the tile taller rather than overflowing it. |
| Marks before the title | The state: a check for a tile that is done, a dot for the one that is running, each with a spoken label. The clash: a mark for a tile that covers an event, also with a spoken label — but only when the tile has no chip naming the event, so the clash is spoken once. The clash is the only sign of the overlap on a tile too short for the chip that names it, so it is the last of the two to give way when the tile is too narrow for them. The title comes first: a mark is kept only while the title still has room to be read in — 24 pixels at the usual text size, more at a larger one — so a tile too narrow for both shows its title alone. |
| Overlaps | A tile that covers another is drawn beside it, in lanes; any number may overlap and none hides another. A tile kept at its window's start is drawn to the right of the tile it covers. |
| Words on a tile | A chunked piece reads "part N"; a user-set time carries a "Set by you" chip; a Timeboxed Action carries a "Timeboxed" chip; a tile that covers an event carries an "Overlaps <event>" chip, since the event stands in a column of its own; one kept at its window's start says why on a line of its own. A chip is white in every state, so its words are `#18202E`. |
| Events | Hatched, read-only, in the column beside the tiles; the line with the time only when the event is tall enough for it. |
| Now line | A line across the day with a label that reads "Now" and the time. The label is as tall as its words at the text size in force, so it never covers the line. |
| Timeboxed | A heavier bottom edge on the tile. |
| Sprint lane | Each recorded Sprint is a bar in the lane at the real time it ran — a record, never a correction of the tile. The day's window grows to hold a Sprint that ran outside it; the planned tiles do not move. A Sprint still running is striped. |
| Sprint count | The meta line ends with the Outcome's Sprints and their time: "2 sprints · 46m". A running Sprint counts the time since it started. A tile too short for a meta line shows the count beside its title, and drops it when the tile is too narrow for the count and the title both; the title keeps its room at the text size in force, so the count gives way first. |

### Outcome peek sheet
On the Daily Planning Plan Summary step, a plain **tap** on any card (Today's Plan, Up Next, or Skipped) opens the **Outcome peek** — a bottom sheet (`OutcomePeekSheet`, `app/lib/widgets/outcome_peek_sheet.dart`) that reads as a viewer and edits in place. Title and notes are borderless fields saved on focus loss and flushed on dismissal; energy, time estimate and due date are tappable chips; below them sit the Labels, the people it waits on and the Plan. The sheet reuses the Task Detail editors (`outcome_attribute_editors.dart`, `outcome_plan_section.dart`) and writes through `TaskDetailNotifier`, so stamping and the deleted-Outcome guard behave as on the detail screen. The **Time context** chip (`time_context_sheet.dart`, also at the end of the Task Detail attribute strip) shows the current Action's time — a named window's name, or a quiet `Time context`; it opens a sheet offering the user's named windows beside the one-time From date, day chips and Between range, with a Save disabled while the value is invalid and `Clear time context`. Time logged stays read-only, summed from `time_logs`. Status changes and folder assignment are not offered, and Areas have no editor yet.

Opening, editing or dismissing never selects, skips or touches the pick-up state, and an unedited open writes nothing. An edit can change what Up Next shows — a higher energy than the day's level, or a delegate on an Outcome with no current Action, drops it from the pool — without changing any selection. The modal sits over the never-unmounted list, so scroll and selection are preserved.

Tap and long-press are split by mode: **tap peeks, hold selects**. Long-press enters multi-select (above); while multi-select is active, tap reverts to its selection meaning on Up Next cards and the peek is unavailable — tap is inert on Today's Plan / Skipped cards, whose action buttons stay functional. Exiting multi-select restores tap-to-peek. The sheet follows the 2/4/6 radii scale — 6px top corners (sheet surface), 4px meta chips.

### Task-detail Plan section
The task-detail screen (`/task/:id`) carries a **Plan** section (`OutcomePlanSection`, `app/lib/widgets/outcome_plan_section.dart`) above the Notes area — the Outcome's "what's next" outranks free-text notes. Its anatomy, top to bottom:

*   **Section label** — a `PLAN` overline styled like the `NOTES` label (12px, `#9CA3AF`, tracked caps) with a checklist icon.
*   **Current-action anchor row** — the current Action's text with a leading filled marker and two trailing controls: a down-arrow **"Move to plan"** demote button and an archive-glyph **"Abandon"** button. Both render only when a current Action exists. When the Outcome is **Actionless**, a quiet `No current action` placeholder holds the slot — the empty state that makes promotion meaningful.
*   **Planned queue** — a `ReorderableListView` with per-row explicit drag handles (so taps stay free for the row's own tap target). Each row is two lines: the planned Action text, then its **effort meta line** — an energy chip (`#7C3AED`, bolt glyph) and a time-estimate chip (`#2563EB`, timer glyph), or, when it carries neither, a quiet `Set` prompt in `#9CA3AF`. Trailing the row are an up-arrow **promote** affordance and a **remove** (×) affordance. Reordering writes the new dense order.
*   **Planned-action sheet** — tapping anywhere on a planned row's body opens a bottom sheet carrying the Action's phrase and both effort pickers; `+ Add planned action` opens the same sheet empty. It reuses the clarify surfaces' `ClarifyEnergyPicker` and `ClarifyEstimatePicker` (seven estimate chips sharing one row), so effort means the same thing wherever it is set. The confirm button (`Add` / `Save`) is disabled while the phrase is blank; dismissal cancels silently, matching the Replace and Abandon sheets. **A blank phrase never deletes a row** — in edit mode it only parks the sheet un-confirmable, and dismissing leaves the row's text as it was. Removing a planned Action is the × and nothing else.
*   **Add affordance** — an inline `+ Add planned action` row (primary blue) that opens the sheet. No SnackBars — affordances are inline.

**The effort chips are read-only by construction**, the same structural guarantee the history rows carry: `MetaChip` contains no gesture, icon button or field, so the row's single tap target is the ancestor covering its whole body. There is exactly one way to change a planned Action's effort, and it is the sheet.

**The current-action anchor row carries no chips and no sheet.** Its effort is edited by the Outcome-level energy and estimate editors in the header attribute row, above the Plan section, which write through `TodoDao.updateFields` — the one live writer of these fields on an existing Outcome (`docs/ARCHITECTURE.md`, D1). The split is a division of labour, not a correctness boundary: `ActionDao.applyEditAction` mirrors onto the Outcome columns itself whenever the row it edits is `current`, so effort set through the planned sheet cannot strand the columns even if a row is promoted mid-edit. Two alternatives were rejected: giving the anchor row the same sheet (two competing editors for one value, on one screen), and giving planned rows inline pickers instead of a sheet (three controls per row does not fit a 320dp row, and the effort attributes are set together more often than separately).

**Promotion copy is honest about supersession.** With no current Action the up-arrow promotes directly. With a current Action it opens a bottom sheet naming both Actions and a single **"Replace current action"** confirm (supersede-and-promote) — never a silent replace. **Empty states** use CONTEXT.md vocabulary verbatim: **Planless** (no current, no planned) shows the placeholder anchor plus `No plan yet — add the actions you're thinking of.`; a current Action with an empty queue shows the add affordance under the anchor.

**Abandon and Remove are different acts, and the copy says so.** **Abandon** takes the *current* Action out of play with no replacement and files it in the Outcome's history — an engaged Action leaves a record. **Remove** (the × on a planned row) hard-deletes an unengaged note that never earned one. Abandon therefore goes through a confirm sheet, the same idiom as "Replace current action": title `Abandon this action?`, the Action named under a `CURRENT` label, a line stating that it moves into the outcome's history and nothing takes its place, and a single **Abandon** confirm button. Remove stays a bare tap. There is no un-abandon.

### Task-detail Action history
Directly under the Plan section, so the whole Action chain — what's next and what came before — reads in one place, the task-detail screen carries the Outcome's **History** (`_ActionHistorySection`, same file). It is an `ExpansionTile` styled like "Captured from…": flat (no dividers), a clock-arrow leading icon, a `History (n actions)` title in the 12px `#6B7280` section voice, **collapsed by default**, and **absent entirely** when the Outcome has terminated no Action.

Each row is two lines: a 16px icon naming the ending, the Action's text (14px, `#374151`), then a meta line (12px, `#9CA3AF`) reading `Done YYYY-MM-DD`, `Abandoned YYYY-MM-DD` or `Stopped at the limit YYYY-MM-DD · limit 1h · logged 1h 22m`, with ` · 25m` appended when that Action logged time. Icons: `check_circle_outline`, `remove_circle_outline`, `timer_off_outlined`. Zero minutes are omitted, not rendered as `0m`. Rows are newest-first by terminal timestamp. **No successor link is drawn** between an abandoned Action and its replacement — the model stores none, so the surface invents none.

**Read-only by construction.** History rows are text and an icon and nothing else: no icon buttons, no tap-to-edit, no drag handles, no remove. A terminated Action is a record, so the absence of affordances is structural — the only tap target in the section is the expander itself.

### Guardrails — nudges, never blocks
The System Trust surfaces (reference: [Jeeves — System Trust guardrails](https://claude.ai/artifact/4cwXKxksQeWFdNesbQvAFQ); decisions on TMaYaD/Jeeves#45) follow one rule: a guardrail nudges the user back towards the habit and never blocks anything. Behind a [live Focus](CEREMONIES.md#the-nudge-queue), three nudges share the Nudge queue's single slot, in priority order **Inbox too full** (more than 50 Captures) → **Weekly Review** (due, or late) → **Daily Planning**; a higher one hides the lower while it is active — not done, not swiped away for the day.

**Banner.** Every Banner's button is Bertie speak (§ Voice), and no Banner has a ✕: the Weekly Review and Daily Planning Banners close for the day with a horizontal swipe, and Inbox too full and the live Focus cannot be closed — the first clears at 50 Captures. The Ritual Banners keep their tints; Inbox too full is the untinted one, ink on white with no pulse and a filled-ink button. Because the button no longer names the ceremony, every Weekly Review first line names the Weekly Review and carries the days late ("The Weekly Review, sir. Three days late."), and the second line is the remedy, always saying a short session counts. A Ritual left unfinished brings its nudge back at once in continue wording ("Push on"). Copy is pooled per § Voice; the pools are on the canvas.

**Now screen.** It carries no Banner. The surface head renders in the Today's Tasks empty state — glyph, the Jeeves pair, one full-width Bertie button in the ritual's accent (ink, `ACCENT_WEEKLY`, `ACCENT_DAILY`) — and nothing while a session with tasks is active, unless no row can resume a live Focus. While a nudge other than Daily Planning holds the empty state, the title bar's sun action (Re-plan's slot) opens Daily Planning.

**System Trust in Settings.** The first section, SYSTEM TRUST, with the combined state as a glyph at the far right of the header row: a filled green tick (`#16A34A`) when all is good, an empty ink ring when something needs attention. Shape carries it, not colour (the § Sync health rule), and amber stays spent. Below, one tappable row per signal states the fact — Captures in the Inbox; last Weekly Review N days ago, or not done yet, counted from the first Capture or Outcome; Bypassed Outcomes — each with its own tick or ring, each opening the place to fix it. The bypass threshold setting sits in the same section. No number anywhere.

**Bypassed step.** When at least one Bypassed Outcome is in the session, the Weekly Review gains **Decide Bypassed Outcomes** right after Process Inbox, in the `ReviewItemCard` idiom: the headline says why (bypassed N times in Daily Planning), the card shows title, current Action and notes, and the routing bar offers Someday/Maybe or Trash, with a line that Trash keeps the Outcome restorable. No Skip: the footer is `BackOnlyFooter` until every Outcome is decided. Short sessions rank Bypassed Outcomes with everything else (sort → cut off → group), and the completion line says how many wait for a longer session. Daily Planning shows Bypassed Outcomes unmarked.

### Sync health — report, don't interrupt
The drawer's sync indicator and the screen behind it (`/sync-health`,
`app/lib/screens/sync_health/`) hold to three lines, and they are the whole
behaviour of the surface.

**Reachable** — the indicator is tappable if and only if there is something to
report: any unresolved integrity alarm, or any unreleased refusal whose reason is
not self-healing. **A device with nothing to report has no entry point at all.**
There is deliberately no permanent way into this screen from Settings or the
drawer, and that is a decision rather than an omission: a standing way to check on
a subsystem that is working is a standing invitation to worry about it. A device
whose only condition is a wrap in flight also has no entry point — that is not an
event.

**An error** — the indicator is red if and only if something of the user's is
stuck or lost: an *actionable* alarm stands, or the folder this device syncs
through cannot be used. Every other alarm kind and every refusal report instead.
Across the device's two Workspaces the worst *undecided* news wins, so a calm
Workspace beside one holding an actionable alarm still renders red.

**Worth knowing** — the calm state between them: amber `#F59E0B` with
`Icons.cloud_done_outlined`, against healthy's green `#16A34A` with the filled
`Icons.cloud_done`. **Both glyph and tone differ, because colour alone is not an
accessible difference** — amber against green can collapse under deuteranopia at
20px, and the outlined-versus-filled shape reads with no colour at all. Tooltip:
*A few things worth knowing*. A device syncing through a folder rests on
`Icons.folder_shared` in the same green, tooltip *Syncing through a folder*.
Before the state is known: grey `Icons.cloud_outlined`, *Checking sync*.

A resolution in flight is the blue Syncing indicator plus a row-level progress bar,
never amber.

The screen itself is a plain `ListView` under `AppTitleBar(title: 'Sync')`, white,
2/4/6 radii, per-Workspace overline sections in the Settings `_sectionHeader`
idiom. Two groups — **NEEDS ATTENTION** and **HANDLED** — and, whenever nothing
needs attention, one sentence above them saying so. **A condition offers only the
resolutions its kind has**, as text buttons under its sentence, and never a
dismiss.

Two copy rules, both asserted by test (`sync_health_copy_test.dart`):

*   **Banned vocabulary.** The user has Tasks, lists, devices; they edited,
    finished, deleted things. They never see *op*, *envelope*, *epoch*, *chain*,
    *attestation*, *quarantine*, *upstream*, *seq*, *author*, *stream*,
    *workspace*, *prune*, *HLC*,
    *alarm* or *kind*, and no snake_case reaches the collapsed screen. Raw codes
    live only inside a per-row expandable, and no id is shown anywhere.
*   **The device rule.** *Name the device where its name resolves, say "another
    device" where it does not, and never an id.* One neutral phrase, and no id
    anywhere.

There is **no healthy or empty state copy**, because a healthy device cannot reach
the screen. The absence is deliberate.


## Outcome representations

The contracts and inventory below map each Outcome surface to its representation.
Attribute vocabulary follows [CONTEXT.md](../CONTEXT.md#language); shared labels and chips live in
[`meta_chip.dart`](../app/lib/widgets/meta_chip.dart). Deliberate differences
are listed with their reasons.

### Component contracts

| Representation | Fields and layout | Interaction contract |
|---|---|---|
| `OutcomeMetaLine` | Read-only chips, ordered energy · estimate · time logged · due · place. Unset attributes omitted; the caller supplies the attributes it shows. The place chip is grey-blue and rides the Next list's rows and Daily Planning's Up Next rows. | No gestures; the containing surface owns the tap target. |
| [`PriorityLabel`](../app/lib/widgets/priority_label.dart) | The level's word in INK on its fill, clearing WCAG AA on all three fills in any theme; 4px radius, no icon, never muted, absent with no Priority. First in the metadata of every [`OutcomeRow`](../app/lib/widgets/outcome_row.dart) and under the title on [`OutcomeReviewCard`](../app/lib/widgets/outcome_review_card.dart). Read out as "Priority: High", so it is never heard as Energy's High, Medium or Low. | No gestures. |
| [`AddedDuringTheDayTag`](../app/lib/widgets/added_during_the_day_tag.dart) | Text tag `Added during the day`, marking an Outcome added to the Plan during Execution rather than chosen in Planning. Last item in the row's meta line. 12sp medium `#4B5563` on `#F3F4F6`, 4px radius, no icon; the text carries the state, not colour. Shown on the Now screen's Plan list and on the Evening Shutdown unfinished-Outcome card and Settled rows. | No gestures; the containing surface owns the tap target. |
| [`OutcomeRow`](../app/lib/widgets/outcome_row.dart) | Optional leading slot, title (normal, muted or struck), secondary line, metadata (default `OutcomeMetaLine`, preceded by the `PriorityLabel` when the Outcome has a Priority), optional trailing slot. Flat or framed with r6 border and h16/v12 padding. | Whole-row tap and long-press callbacks. No ink or chevron when no tap callback exists. |
| [`OutcomeReviewCard`](../app/lib/widgets/outcome_review_card.dart) | Banner (icon, text, tone), people chips, title, the `PriorityLabel` under the title when the Outcome has a Priority, current Action, notes, optional metadata and actions. Absent Action and notes are omitted. | Injected `ProcessToHandlers` or resolution buttons. |
| [`LoggedTimeField`](../app/lib/widgets/logged_time_field.dart) | Digits only, labelled "Time spent (optional)", a `min` suffix, quick picks at 15m, 30m and 1h, an error past 600 minutes (10h), and a line for the caller's own words about the value. The caller's controller holds the value, so the caller can empty it when the card moves on. | The field on the Evening Shutdown disposition card, above Done. |
| Outcome detail / [`OutcomeAttributeStrip`](../app/lib/widgets/outcome_attribute_strip.dart), [`OutcomeLabelsAndPeople`](../app/lib/widgets/outcome_labels_and_people.dart) | Title → editable attribute strip → Labels → people → Plan → notes. The strip uses the metadata order with shared attribute editors, and starts with Priority; the Labels and the people it waits on are the one block Task detail and Peek both draw, with the people sorted by name, ignoring case. | Each editable chip has an ancestor tap target; logged time stays read-only. |
| [`PlaceChip`](../app/lib/widgets/place_chip.dart) | Quiet "Place", or the Place's name — "Pin" for a one-time pin without one. Grey-blue `#4A5568` when set, grey `#9CA3AF` when not. The clarify card's Capture shape has a draft chip of its own, drawn through the same `PlaceChipView`, so the two cannot drift apart in their words or their colour; its Outcome shape shows the current Action's Place through this chip, and drops the field when the Outcome has no current Action. | Opens the place picker; the chip is the target. |
| Place picker — [`place_picker_sheet.dart`](../app/lib/widgets/place_picker_sheet.dart) | The user's named places, most recently used first, with a name search; "New place…", "Drop a pin…", "Clear place". | Chooses a Place: for the current Action, or for the Action a clarified Capture will create. |
| Place editor — [`place_editor_sheet.dart`](../app/lib/widgets/place_editor_sheet.dart) | Name, point, area, and optional Hours: a time window or hours of its own, with a time zone that starts as the phone's. The area runs 50 m – 2 km in 50 m steps and is shown in metres. | Saves a named Place; the point comes from "Use where I am", an address or coordinates. The coordinate field is the point: a pair that is one makes the Place saveable, and one that is not leaves it without a point. Delete says how many Actions and Habits lose the Place. |
| Arrival switch and sheet — [`arrival_permission_flow.dart`](../app/lib/providers/arrival_permission_flow.dart) | In the editor of a saved Place: a "Tell me when I arrive" switch; and, when the phone does not allow the location for arrivals, the line that says how to allow it, with an "Open settings" button — "All the time" when the background permission is missing, the precise location when the phone allows the location at all times but only approximately. The Places list says "Tells you on arrival" under a Place whose switch is on. | Turning the switch on opens the explanation sheet — one line from a pool, then "Not now" / "Continue". The phone is asked only after "Continue". The switch shows on only while the phone allows the location at all times and to the precision an arrival needs. |
| [`CaptureSourceLink`](../app/lib/widgets/capture/capture_source_link.dart) | "From <sender>" over the link, one line, where the sender is the name Android gave the verified package; "Original item" when there is none. Absent with no link. | Own tap target: opens the original. An inline message under the row when nothing can open it or the link breaks the link rules. |
| Make it a Habit sheet — [`make_habit_from_capture_sheet.dart`](../app/lib/screens/habits/make_habit_from_capture_sheet.dart) | Title and notes prefilled from the Capture, then Check-in, Repeat and Anchor rows, each opening the Habit detail's own sheet. The Capture's Area and Labels come from its hints. | Confirm creates the Habit and clarifies the Capture, then the wizard advances; Cancel, the barrier and system back write nothing. |
| [`HabitCheckInMark`](../app/lib/widgets/habit_check_in_mark.dart) | 28px circle in a 48px tap target, theme colours: `primary` ring (open), filled with `onPrimary` check (done), ring with `add` (measurable, below target), dashed `outline` ring with `remove` (not due), `outline` ring on `surfaceContainerHighest` with `pause` (paused). | Tap on open, done and add-amount; none when not due or paused. |
| [`FilteredScaffold`](../app/lib/screens/common/filtered_scaffold.dart) | The page frame of every screen with the filter sidebar. It owns the funnel, the sidebar and the active-filter strip, and hands the strip to the page, which places it directly above what the filters narrow, under any search field. | The strip's × clears one filter; Clear all clears them all. |
| [`OutcomeSuggestionRow`](../app/lib/widgets/outcome_suggestion_row.dart) | Tinted frame under the Outcome field on every clarify layout: `auto_awesome`, "Suggested Outcome", the suggested title, **Use** and ✕. "Suggesting an Outcome…" while the phone's built-in model answers; nothing at all without a model, after Use, or after ✕. The frame holds room for the label and two lines of the suggestion, so the usual answer arrives without moving the fields below; a longer one grows the frame rather than cutting the text short. | **Use** hands the title to the host, which says whether it set the field; the row goes only when it did. ✕ dismisses for good. |

Clarify options mark keyboard focus with an INK ring outside the border.

Energy uses purple `#7C3AED` and `bolt_outlined`; estimate uses blue `#2563EB`
and `timer_outlined`; logged time uses green `#16A34A` and
`history_toggle_off_outlined`; due uses red `#DC2626` and `event_outlined`.
`formatMinutesLabel` renders durations as `45m`, `2h` or `2h 5m`.
`formatDueDateLabel` converts to
local time and renders `MMM d, y` (for example, `Nov 9, 2026`).

### Surface inventory

Paths are under `app/lib/`; DPR means Daily Planning and ES means Evening Shutdown.

| Surface / source | Fields | Layout / representation contract | Interactions |
|---|---|---|---|
| Task detail — `screens/task_detail/task_detail_screen.dart` | Folder, status, title, attributes, Labels, people, Plan, History, notes, reminders, captured-from | Full Outcome detail; the title field hints `Title`, and the Labels and people come from the shared `outcome_labels_and_people.dart` block | Autosave edits; status menu; attribute editors |
| Peek — `widgets/outcome_peek_sheet.dart` | Title, Priority, energy, estimate, logged time, due, Labels, people, Plan, notes | Bottom-sheet Outcome detail; the Labels and people come from the same shared block | Edit in place; close |
| Clarify — `widgets/clarify_card.dart` | Title, notes, folder, labels, Priority, energy, estimate, due, Place, time, process-to | Outlined form; shared labels and estimate picker; the Place and the time ride the draft on a Capture and the current Action on an Outcome; a Capture's time field shows the hours its Place gives while the draft carries no time of its own; on a Capture the suggested Outcome row sits under the title | Capture draft or Outcome autosave, reporting failed saves; process-to routing |
| DPR plan summary — `screens/planning/steps/plan_summary_step.dart` | Title, off-Up-Next reason ("Not open before Evening Shutdown" when time-gated), estimate, energy | Framed `OutcomeRow`; Up Next rows carry a `schedule` glyph with "from HH:MM" when the time opens later today; Add to Today's Plan shares mark and reason; checkbox and selection controls | Peek, long-press selection, Select/Skip/Undo |
| Estimate note — `screens/planning/steps/estimate_note.dart` | Jeeves-speak pair, `history_toggle_off` glyph | Neutral grey row under the capacity summary; never a status colour, never above the bar | Swipe or Dismiss hides it for the local day on this device |
| Re-clarify prompt — `widgets/reclarify_prompt_sheet.dart` | Heading, lead, four verdicts (Outcome achieved / More to do… / Waiting on someone… / Defer) | Bottom sheet; the shared `ProcessToHandlers` bar | Defer opens the chooser (`widgets/defer_chooser_sheet.dart`); More to do… opens the next-action dialog |
| Sublist chooser — `widgets/sublist_chooser_sheet.dart` | Default Someday/Maybe list, the Sublists in the user's order, New Sublist | Bottom sheet; on Someday it opens only when a Sublist exists, with the Outcome's current Sublist preselected | Opens on Someday from the clarify card, the n-m section, DPR re-clarify, Weekly review Bypassed, Next and Waiting For, the re-clarify prompt's Defer → Someday/Maybe, Task detail's status menu (Someday, Restore to Someday/Maybe), bulk Status → Someday (nothing preselected) and ES Defer → Someday/Maybe (held until Close Day); dismissing leaves the Outcome as it was, though a Sublist already being created may still be saved. Guided clarify does not open it on Someday: it shows an optional Sublist row that does, and "File it" works without it |
| DPR re-clarify — `screens/planning/steps/task_review_step.dart` | Hint, people, title, Priority, notes, current Action | [`OutcomeReviewCard`](../app/lib/widgets/outcome_review_card.dart) | `ProcessToHandlers` |
| DPR scheduled — `screens/planning/steps/scheduled_review_step.dart` | Title, due, estimate | Framed `OutcomeRow` | None |
| Calendar offer — `screens/planning/steps/calendar_offer_row.dart` | One line on reading the calendar for today's time and the read-only note; after a refusal, the refusal and where to allow it | In the Time Check's agenda box in place of "No calendar connected", only where a calendar exists, while the switch is off and until "Don't ask again" | Grant (asks the OS, then turns the switch on) / Ask again / Don't ask again (device-local; turning the switch on clears it) |
| ES settled — `screens/shutdown/steps/settled_review_step.dart` | Group heading and icon, title, estimate vs actual, added-during-the-day tag | Framed `OutcomeRow` | None |
| ES disposition — `screens/shutdown/steps/unfinished_tasks_step.dart` | Title, Priority, current Action, notes, estimate, logged, added-during-the-day tag, and the optional Time spent field above Done | [`OutcomeReviewCard`](../app/lib/widgets/outcome_review_card.dart) | Done (verdict sheet; a Time spent writes one closed stint on the completed Action; a refused write says so on the card) / Roll over (with a not-open note) / Return to Next / Defer (opens the chooser, widgets/defer_chooser_sheet.dart: Time context or Someday/Maybe, which asks for the Sublist; only Someday/Maybe when there is no current Action) |
| Weekly review — `screens/periodic_review/steps/list_review_step.dart` | Banner, people, title, Priority, current Action, notes, coming-week time (Next step) | [`OutcomeReviewCard`](../app/lib/widgets/outcome_review_card.dart) | Injected `ProcessToHandlers` |
| Focus — `screens/focus_screen.dart` | Title, due, estimate, sprint hint, added-during-the-day tag; carried-over: muted title, estimate | Flat `OutcomeRow`, trailing Start/status | Open detail; Start/Resume |
| Search — `screens/search/widgets/search_result_tile.dart` | Title, snippet, match hint, status | Flat `OutcomeRow` | Capture → clarify; Outcome → detail |
| GTD lists / Folder / Waiting For (grouped by person) — `screens/common/gtd_list_screen.dart` | Title, energy, estimate, due when set; Next adds the Place name | Flat `OutcomeRow` | Open detail; long-press multi-selects |
| Add Outcomes (from a Project) — `screens/project/add_outcomes_screen.dart` | Title, and where it stands: Waiting for a Person, Someday/Maybe, On Next, or its other Project; grouped "With no Project" then "In another Project" | `selectableOutcomeRow`, always selecting; search over title and notes | Add N puts them in the Project, with Undo; Close adds nothing |
| Time page — `screens/time_page/time_page_screen.dart` | Title, marker (On Next, Elsewhere, or when the time opens) | Grouped `OutcomeRow`, one group per named window then one-time | Open detail; long-press multi-selects |
| Places — `screens/place_page/place_page_screen.dart` | Place name, Outcome or Habit, and a marker: "On Next", "Elsewhere" or "Habit"; a "Near each other" line over a group of two or more | Grouped by the Places that are near each other; inside a group, the Places in name order, then the pins, each under its own name | Open detail; long-press multi-selects |
| Location-unknown line — [`location_unknown_line.dart`](../app/lib/widgets/location_unknown_line.dart) | One calm line from a pool, drawn once, and "Allow location" only where the permission is refused | Above the Next list, only when an Outcome on Next has a Place | Ask again, or open the app's settings where the OS will not ask |
| Next all-hidden empty state — [`next_empty_state.dart`](../app/lib/screens/next/next_empty_state.dart) | Jeeves pair from a pool, drawn once; Time and Places links | Replaces Next's empty state only when Next has Outcomes and time or place hides every one | Go to the time page or the place page |
| Projects tab — `screens/projects/projects_screen.dart` | Name and counts | Flat rows, or placeholder rows while loading; empty: a Jeeves line from a pool, the ways that work now, and "Go to Next" | A tap opens the Project |
| Habit list and detail — `screens/habits/habits_screen.dart` | Title, Place, anchor, state; notes, Check-in, Repeat, Area, Labels, Place, energy, estimate | Detail beside the list from 840 px; theme colours | Edit in place; sheets with Done/Cancel; pause, archive, restore |
| Check-in calendar — `screens/habits/habit_calendar_screen.dart` | Month of day marks (done, partial, missed, not due, paused, away, before the Habit); "5 of 8", "2×", repeat-changed flag; legend | Round marks by shape, never colour; missed is never red; one painter for month, year and strip; phone layout on every width | Title opens the year; a day opens the day sheet: add, change, remove at once with no confirmation or undo |
| Add to an existing Outcome — `widgets/capture_note_draft_screen.dart` | Title, notes draft | Full page | Save; Save anyway when the notes changed elsewhere; Link only (n-m) |
| Linked Outcomes — `widgets/capture_outcomes_section.dart` | Title, next Action, contexts, Capture provenance count | Framed `OutcomeRow` | Unlink |
| Estimates widget — `screens/statistics/estimates_widget.dart` | Timer glyph, eyebrow, figure wording, two period lines with their figures and trend glyphs | Neutral figures only: no amber, no red, and no colour that says good or bad; estimate blue names the estimate and green names logged time, whichever way the two came out | The whole card opens Estimates; each trend glyph keeps its own tooltip and does not navigate |
| Estimates page — `screens/statistics/estimates_screen.dart` | Intro, two period cards, Outcome title, completion date, Est and Actual chips, two bars | Two selectable period cards; the Actual chip is always green, unlike ES settled, which colours it by the ratio, and the row's difference is in words | Switch period; Go to Now from the empty state |

### Deliberate variations

| Surface | Difference | Reason |
|---|---|---|
| Task detail | Folder and status above; History, reminders and captured-from below | The full record lives here. |
| Peek | No folder or status control | Peeking must not change pick-up state. |
| Clarify | Outlined fields, required title, inline pickers; draft for Captures; routing sets status | Clarification is a form. |
| Clarify due picker | Today through +365 days | A new deadline is not set in the past. |
| Inbox clarify screen | No folder and no labels in All on one screen | Reads the Capture's tag hints once as draft input; no picker to edit them. [`Capture`](../CONTEXT.md#language) |
| Guided clarify | One question per screen, reusing the clarify view's field widgets; answers worded as answers ("It's not worth keeping" files "Capture discarded") | Clarification asked, not a form. [`Clarification`](../CONTEXT.md#language) |
| Guided two-minute timer | The Sprint ring's look — no sprint dots, no Sprint number, no skip control — and it records no Sprint and no TimeLog; the host's footer steps aside while it runs | [`TimeLog`](../CONTEXT.md#language) |
| Re-clarify screen | No Place and no time while the Outcome has no current Action | [`Place` and `Context`](../CONTEXT.md#language) |
| n-m New Outcome form | No folder, no labels, no Place and no time on the form, and no routing bar of its own — the section's bar routes the Outcome the form carves; routing to Next with an action phrase also creates the Action, whose Place and time are set on task detail or in the re-clarify screen | [`Outcome`](../CONTEXT.md#language), [`Capture`](../CONTEXT.md#language), [`Place` and `Context`](../CONTEXT.md#language), [`Action`](../CONTEXT.md#language) |
| Re-clarify prompt | The four verdicts and no fields | A routing prompt, not a clarify view. [`Clarification`](../CONTEXT.md#language) |
| Waiting For sheet follow-up | Optional `Follow up from <date>` row on every Waiting For sheet — routing bar, Task detail's status menu, bulk select; today through +365 days, like every defer picker. When a current Action carries a time window, a line under the row says a date replaces it: by name for one Outcome, by count in bulk. × clears the date the row shows, including one chosen while the sheet is open; in bulk the row shows the date the selected Outcomes share, or says that their dates differ; left alone, it changes none. A route that cannot write what was chosen — a Person deleted meanwhile, a date with no Action to carry it, a date that would replace a time window the sheet did not mention, or a removal whose Action or date has changed — is refused and writes nothing | A wait can carry a date to come back on. |
| Waiting For | Person appears in group header | Avoid repeating the person on every row. |
| Focus | Sprint hint beside estimate; settled title struck | Supports engagement and settlement. |
| Focus carried-over | Muted and read-only | Records yesterday rather than offering work to act on. |
| Search | Match snippet, hint and status; includes Captures, never Trash | Explains why the item matched. |
| DPR plan summary | Off-Up-Next reason, capacity bar, skipped tone, selection controls | Supports choosing today's Plan. |
| DPR scheduled | Due-date ordering | Makes deadlines visible first. |
| ES settled | Estimate-versus-actual ratio colours; zero totals shown as a dash | Estimate accuracy is the purpose of this step. |
| Linked Outcomes | Context chips and merge provenance; no navigation | The surface edits Capture links. |
| DPR re-clarify | Hint banner | Explains why the Outcome is queued. |
| ES disposition | Four resolution buttons (Done floats the session verdict sheet) with previous choice | Records the unfinished Outcome's disposition. |
| Habit rows | The Place's name leads the row's second line — Daily Planning, the Habits list, Evening Shutdown | A Place says where a Habit is; it never hides one. |
| Outcome picker and n-m title suggestions | At most 8 matches, in title order; Daily Planning and Add to Today's Plan list every match in their own order | Finds one Outcome; not a list to work through. |

`TaskStatusRow` is a status control, and `CaptureListItem` represents Captures;
neither is an Outcome representation. Blank-title handling and the energy
picker's per-level colours remain surface-specific.
