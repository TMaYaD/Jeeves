# At the time limit

DRAFT, not published. What happens when an approach reaches its time limit: stopping it, carrying on, raising the estimate, and how Estimates count it. Epic: [#44](https://github.com/TMaYaD/Jeeves/issues/44).

Canvas (private): https://claude.ai/code/artifact/36fb8aa8-a293-4b72-a6cc-fd949aac0ca3

## Decisions

**2027-01-01**, taken by the board:

- **"For today" keeps the user on the Outcome.** Focus Mode stays, with the new next action and a full limit, not started. The new tile starts at the current time, and later suggested times move as on a calendar change. Reason: the user had just tapped Start on this Outcome. This changes what is built, which always moves on.
- **Estimates count one limit for each approach.** Each stopped approach adds its own limit to the estimate side. The Outcome still counts in the period's figure and in the Estimate note. This replaces the brief's suggestion to leave such Outcomes out, which would also hide plain overruns.
- "More to do…" offers "For today" and "For later".
- "Add next step" stays on "Approach stopped", as on "What is next?". The brief suggested leaving it out.
- With no next action written, the sheet shows only the Outcome's name, and History says "No next action written". This adds a line to the Projects design, O5.

**2027-01-01**, proposed by the designer, to confirm:

- "Raise the estimate" opens on the first step that leaves room for a whole Sprint, not the first step above the time logged (1h 30m after 1h 22m would leave 8m). Smaller values above the time logged can still be saved.
- Its button says "Save and start", since saving starts the Sprint.
- After the other answers the user lands on Now with the message, as built. The brief says Focus Mode moves on.
- "We gave it the time we agreed, sir." becomes a line without "we": Jeeves speaks in the first person singular.

## Rule for Estimates (draft)

Estimate side = the limit of each approach stopped at its limit, as History shows it, plus the Outcome's estimate once if any time was logged outside those approaches. Logged side = all time logged, breaks included.

Example: limit 1h; stopped at 1h 22m and 1h 10m; finished in 40m. 3h 12m against 3h: "7% longer". Counted against 1h alone it would be "220% longer".
