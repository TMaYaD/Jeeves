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
