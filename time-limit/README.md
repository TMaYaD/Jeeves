# At the time limit

DRAFT, not published. What happens when an approach reaches its time limit: stopping it, carrying on, raising the estimate, and how Estimates count it. Epic: [#44](https://github.com/TMaYaD/Jeeves/issues/44).

Canvas (private): https://claude.ai/code/artifact/36fb8aa8-a293-4b72-a6cc-fd949aac0ca3

## Decisions

**2027-01-01**, taken by the board:

- **One approach is one Outcome.** Another approach is a new Outcome with its own estimate and limit, not a new next action on the same Outcome.
- **A stopped approach is done, not trashed.** It is a spike: the test was run, it discovered something, and the result decides the next step. Done has no exception here.
- **Another approach needs a Project.** When the Outcome is in none, the app asks "What would you call the whole thing?" first, as "Add next step" does.
- **A Timeboxed Outcome differs in two things only:** how going over the limit is shown at the end, and the first set of options when it is resolved. Everything else is the same as for any Outcome, in design and in code, including how an Outcome becomes part of a Project.
- "Add next step" stays on "Approach stopped", as on "What is next?".
- **Jeeves asks about what comes next.** When an Outcome is done and another approach was added, and something unfinished was to start after it, he asks whether that waits for the new one: "“Book the van” comes next, sir." / "Can it go ahead, or shall it wait until “Ask Biffy which firm he used” is done?" / "Let it wait" / "It can go ahead".
- **Later suggested times move for every Outcome that runs over**, not only a Timeboxed one. When a Sprint starts that would run past the Outcome's planned time, later suggested times make room, and Now says so with the built notice. The notice is about the day, not the estimate: an estimate that is not Timeboxed is still exceeded without comment. This goes beyond the brief (#1117 covers only Timeboxed), so the product owner adds it to the stories.

Replaced the same day by the decisions above:

- "For today" keeps the user on the Outcome. There is no "For today" or "For later" here: the new Outcome goes to Next, like any next step.
- "Estimates count one limit for each approach." Each approach now has its own row, so Estimates need no new rule.
- "More to do…" with a new next action. It is now "Another approach…".
- "No next action written" in History.

**2027-01-01**, proposed by the designer, to confirm:

- The limit counts all time logged on the Outcome. Finishing a next action no longer gives a fresh limit.
- "Another approach…" is "Outcome achieved" and "Add next step" in one tap. It opens the sheets of the Projects design (C1 with no Project, then "Add next step"), word for word, and finishes the stopped Outcome when the new one is added. Cancel changes nothing.
- The new Outcome gets its estimate and Timeboxed where every Outcome does. The sheet does not ask for them.
- "Let it wait" makes it start after the new Outcome. "It can go ahead", or closing the sheet, leaves the order as it is, so it can start. With several, one list: ticked ones wait, all ticked at first.
- The same question is asked after any Outcome, Timeboxed or not: when "Add next step" was used on "What is next?" and the Outcome is then marked achieved. This adds to Projects O3 and F3.
- The board's wording had "we" and an exclamation mark. Jeeves's voice has neither, so the line was reworded.
- Done has no extra mark. That the limit was passed is read from the time logged against the estimate.
- "Raise the estimate" opens on the first step that leaves room for a whole Sprint, not the first step above the time logged (1h 30m after 1h 22m would leave 8m). Smaller values above the time logged can still be saved.
- Its button says "Save and start", since saving starts the Sprint.
- After the other answers the user lands on Now with the message, as built. The brief says Focus Mode moves on.
- "We gave it the time we agreed, sir." becomes a line without "we": Jeeves speaks in the first person singular.

## What this changes elsewhere (draft)

- `CONTEXT.md`, Timeboxed: the limit counts the time logged on the Outcome, not on its current next action.
- `CONTEXT.md`, Next action, and Projects O5: a next action no longer ends as "Stopped at the limit".

## Estimates, worked example (draft)

The rule as built does not change. Three approaches at one goal, each an Outcome: 1h stopped at 1h 22m, 1h stopped at 1h 10m, 1h finished in 40m. Each has its own row: "37% longer", "17% longer", "33% less time". Together: 3h 12m against 3h, "7% longer". The Estimate note counts them the same way.
