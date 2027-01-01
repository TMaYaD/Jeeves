# At the time limit

DRAFT, not published. What happens when an approach reaches its time limit: stopping it, carrying on, raising the estimate, and how Estimates count it. Epic: [#44](https://github.com/TMaYaD/Jeeves/issues/44).

Canvas (private): https://claude.ai/code/artifact/36fb8aa8-a293-4b72-a6cc-fd949aac0ca3

## Decisions

**2027-01-01**, taken by the board:

- **One approach is one Outcome.** Another approach is a new Outcome with its own estimate and limit, not a new next action on the same Outcome.
- **A stopped approach is done, not trashed.** It is a spike: the test was run, it discovered something, and the result decides the next step. Done has no exception here.
- **Another approach needs a Project.** When the Outcome is in none, the app asks "What would you call the whole thing?" first, as "Add next step" does.
- "For today" keeps the user in Focus Mode, on the new Outcome, not started. Its tile starts at the current time, and later suggested times move as on a calendar change. This changes what is built, which always moves on.
- "Add next step" stays on "Approach stopped", as on "What is next?".

Replaced the same day by "One approach is one Outcome":

- "Estimates count one limit for each approach." Each approach now has its own row, so Estimates need no new rule.
- "More to do…" with a new next action. It is now "Another approach…".
- "No next action written" in History.

**2027-01-01**, proposed by the designer, to confirm:

- The limit counts all time logged on the Outcome. Finishing a next action no longer gives a fresh limit.
- The new Outcome takes over the Project and what starts after the stopped one, and is Timeboxed from the start. Its estimate is asked for each time.
- The mark "Stopped at the limit" is on the Outcome, beside Done.
- "Raise the estimate" opens on the first step that leaves room for a whole Sprint, not the first step above the time logged (1h 30m after 1h 22m would leave 8m). Smaller values above the time logged can still be saved.
- Its button says "Save and start", since saving starts the Sprint.
- After the other answers the user lands on Now with the message, as built. The brief says Focus Mode moves on.
- "We gave it the time we agreed, sir." becomes a line without "we": Jeeves speaks in the first person singular.

## What this changes elsewhere (draft)

- `CONTEXT.md`, Timeboxed: the limit counts the time logged on the Outcome, not on its current next action.
- `CONTEXT.md`, Next action, and Projects O5: a next action no longer ends as "Stopped at the limit".
