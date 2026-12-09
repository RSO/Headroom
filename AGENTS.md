# Headroom: notes for agents

Headroom is a minimal macOS menu bar app (SwiftUI, macOS 14+, Swift Package)
that shows one bar per usage limit for Claude and Antigravity.

Read these first:

- `README.md`: status, how to run, project layout, next steps.
- `docs/DESIGN.md`: the design spec with exact sizes and colors.
- `docs/reference/design-dark.png` and `design-light.png`: the target design.
  Look at them before changing any view.
- `docs/reference/01-…` to `04-…`: the screenshots the design came from
  (what to avoid, and where the limits come from). `docs/DESIGN.md` says what
  each one is for.

Rules for this project:

- Keep it minimal. The owner found CodexBar too busy. Do not add spend, token
  counts, charts, tabs, plan names or account names unless asked.
- Follow macOS conventions: system font and colors, automatic light and dark,
  standard shortcuts. No custom backgrounds on the popover.
- New data sources implement `UsageProvider` and return `[Subscription]`.
  Views do not fetch.
- `SampleUsageProvider` is placeholder data. Do not present it as live.

Build and check:

```sh
swift build
swift run
bash Scripts/package_app.sh && open dist/Headroom.app
```

The initial code was written without compiling it. Expect to fix compiler
errors on the first build.

Git and commits:

- Make atomic commits for your changes: each commit should cover one logical,
  self-contained change. Separate unrelated edits, refactors, fixes, features,
  and docs into distinct commits.
- Stage only the files that belong to the commit so unrelated working-tree
  changes are not swept in.
- Verify the project builds (`swift build`) before committing code changes so
  every commit stays buildable.
- Write concise commit messages in the imperative mood explaining what changed
  and why (e.g. "Fix bar color threshold at 90%").
- Commit your changes before finishing a task unless asked not to.
