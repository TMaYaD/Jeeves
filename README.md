# Jeeves designs

This is an orphan branch: it shares no history with `main` and is never merged into it. It holds approved designs so that whoever builds them can read them straight from GitHub or check them out.

```
git fetch origin design
git worktree add ../jeeves-design design
```

Each design lives in `<name>/v<n>/`. A later iteration gets a new `v<n>` folder; an approved folder is not rewritten.

| Design | Version | Tracking |
|--------|---------|----------|
| [Guided clarify](guided-clarify/v1/README.md) | v1, approved 2026-12-15 | [#1186](https://github.com/TMaYaD/Jeeves/issues/1186) |
| [Places and time](places-and-time/v1/README.md) | v1, 2026-12-30 | [#46](https://github.com/TMaYaD/Jeeves/issues/46) |
| [Projects](projects/v1/README.md) | v1, approved 2026-12-30 | [#1340](https://github.com/TMaYaD/Jeeves/issues/1340) |

`tools/render.js <source-dir> <out-dir>` turns a canvas source folder into one static HTML page per screen.

## What a design folder holds

A design is published here and nowhere else: no pull requests to `main`, no GitHub
issues or issue comments, and no private link as the only copy. Changes the design
needs on `main` (requirements, vocabulary, the design reference table) are listed
in the folder; they are built as stories like any other change.

This repository is public. Write nothing about clients or private systems.

Each `<name>/v<n>/` folder holds:

- `README.md`, the specification. Every section has a short, stable ID (a letter
  or two, such as `T` or `P`) so an issue can cite exactly the part it builds.
  It contains, in this order:
  - **Who builds what:** a table with one row per section ID and an empty
    "Issue" column. The person who writes the stories fills it in.
  - The design itself, section by section.
  - **Decisions:** every decision taken during the design, each with its date,
    written so an engineer can act on it.
  - **What this changes in the issues:** known differences from the issues as
    they stand. These are hints to check, not edits.
  - **Not decided:** each open question with a suggested answer.
  - **Out of scope.**
- `screens/`: a picture and a static HTML page for every screen, named so an
  issue can link a single screen.
- `source/`: the source the screens were rendered from.

When a design is approved, add its row to the table above with the date. An
approved folder is never rewritten; a later change is a new `v<n+1>` folder.

## How to hand off

When a design is approved, write this and nothing more:

    Design approved: <name> v<n>
    Spec: <link to <name>/v<n>/README.md on this branch>
    Tracking issue: #<n>
    In short: <three to five lines: what the design covers and the decisions that matter most>
    Anything else: <optional>

Checking the design against the existing issues and code, and writing or
updating the issues, happens after the hand-off, not as part of the design.
