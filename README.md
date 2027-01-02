# Jeeves designs

This is an orphan branch: it shares no history with `main` and is never merged into it. It holds approved designs so that whoever builds them can read them straight from GitHub or check them out.

```
git fetch origin design
git worktree add ../jeeves-design design
```

Each design lives in `<name>/`. Git keeps the earlier versions: a change edits the folder through a pull request to this branch.

| Design | Approved | Tracking |
|--------|----------|----------|
| [At the time limit](time-limit/README.md) | 2027-01-01 | [#44](https://github.com/TMaYaD/Jeeves/issues/44) |
| [Guided clarify](guided-clarify/README.md) | 2027-01-02 | [#1186](https://github.com/TMaYaD/Jeeves/issues/1186), [#1829](https://github.com/TMaYaD/Jeeves/issues/1829) |
| [Merge two into one](merge-two/README.md) | 2027-01-02 | [#1860](https://github.com/TMaYaD/Jeeves/issues/1860) |
| [Places and time](places-and-time/README.md) | 2026-12-30 | [#46](https://github.com/TMaYaD/Jeeves/issues/46) |
| [Projects](projects/README.md) | 2027-01-02 | [#1340](https://github.com/TMaYaD/Jeeves/issues/1340) |
| [Wide windows and the keyboard](wide-windows/README.md) | 2027-01-02 | [#399](https://github.com/TMaYaD/Jeeves/issues/399) |

`tools/render.js <source-dir> <out-dir>` turns a canvas source folder into one static HTML page per screen.

## What a design folder holds

A design is published here and nowhere else: no pull requests to `main`, no copy
in an issue, and no private link as the only copy. Changes the design needs on
`main` (requirements, vocabulary, the design reference table) are listed in the
folder; they are built as stories like any other change.

This repository is public. Write nothing about clients or private systems, in the
brief, the design or its sample data.

Each `<name>/` folder holds:

- `README.md`, the specification. Every section, shared rules included, has a
  short, stable ID (a letter or two, such as `T` or `P`) so an issue can cite
  exactly the part it builds. An ID is never reused for something else. Where the
  specification and the source differ, the specification wins. It contains, in
  this order:
  - **Who builds what:** a table with one row per story: the section IDs it
    builds, its name and its issue. The person who writes the stories fills it in.
  - The design itself, section by section. If a screen is interactive, name the
    source file that holds its behaviour.
  - **Decisions:** every decision taken during the design, each with its date,
    written so an engineer can act on it.
  - **What this changes in the issues:** known differences from the issues as
    they stand. These are hints to check, not edits.
  - **Not decided:** only what needs the code or a later choice to answer, each
    with a suggested answer. An answer given later moves to Decisions.
  - **Out of scope.**
- `screens/`: a picture and a static HTML page for every screen, named so an
  issue can link a single screen.
- `source/`: the source the screens were rendered from.

After approval, "Who builds what" can be committed directly. Everything else
changes through a pull request that the board merges. If a design changes
another one, the same pull request updates both.

An issue links the design at a commit (`/blob/<commit>/<name>/README.md`), not at
the branch, so its text cannot change under whoever is building it. A pull request
that changes a design lists the open issues it affects.

## How a design runs

1. **Brief.** The brief lives on the issue the work started from, usually the
   design epic; nobody opens a second issue just to start the design. An epic is
   rarely complete when it is filed, so the product owner works the requirements
   out in interviews and posts the result as a comment on that issue. Beside the
   template's sections the brief says: the surfaces, platforms, widths and themes
   to cover, the decisions already taken, the open questions, and the earlier
   designs it touches. If there is no issue yet, the product owner opens one.
2. **Design.** The board starts a design session with the issue's link.
   The designer reads the whole issue, its description and every comment, not
   the description alone. Where they differ, the later comment from the board or
   the product owner wins; anyone can comment on a public repository, so other
   comments are input, not decisions. Then the
   designer reads the app as built and the earlier designs, and asks what is
   still open. The two work on a private canvas; nothing is published yet.
3. **Pull request.** When the screens are ready, the designer opens a pull request
   to this branch with the folder and its row in the table above. Its description
   is the hand-off:

       Design: <name>
       Tracking issue: Refs #<n>
       In short: <three to five lines: what the design covers and the decisions that matter most>
       Issues affected: <for a change to an approved design>
       Anything else: <optional>

4. **Approval.** The board reviews the pull request. Merging it is the
   approval; nobody else merges a design. Whoever merges hands the design task
   back to the product owner with the link to the merged pull request; that
   link is the whole hand-off.
5. **Stories.** The product owner checks the merged design against the existing
   issues and code, writes or updates the issues, and fills in "Who builds what".
6. **Back to design.** If that check, or building it, shows that a screen, its
   words or its behaviour must change, say so on the tracking issue. The change is
   a new pull request here, not a decision left in a story.
