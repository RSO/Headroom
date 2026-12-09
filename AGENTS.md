# Headroom: notes for agents

Headroom is a minimal macOS menu bar app (SwiftUI, macOS 14+, Swift Package)
that shows one bar per usage limit for Claude and Antigravity.

Read these first:

- `README.md`: status, how to run, project layout, next steps.
- `docs/DESIGN.md`: the design spec with exact sizes and colors.
- `docs/reference/design-dark.png` and `design-light.png`: the target design.
  Look at them before changing any view.

Rules for this project:

- Keep it minimal. The owner found CodexBar too busy. Do not add spend, token
  counts, charts, tabs, plan names or account names unless asked.
- Follow macOS conventions: system font and colors, automatic light and dark,
  standard shortcuts. No custom backgrounds on the popover.
- New data sources implement `UsageProvider` and return `[Subscription]`.
  Views do not fetch.
- `SampleUsageProvider` is placeholder data. Do not present it as live.
  `HEADROOM_SAMPLE_DATA=1 swift run` runs on it; the footer then says
  "Sample data".
- Limit resets are scarce and a spent one does not come back. Never send the
  claim request (`ClaudeUsageProvider.useReset`) and never click "Confirm" in
  the hover detail of a build that runs on live data. Tests build the request
  but do not send it. To try the "Use" button, run with
  `HEADROOM_SAMPLE_DATA=1`.

Build and check:

```sh
swift build
swift run
bash Scripts/package_app.sh && open dist/Headroom.app
```

The initial code was written without compiling it. Expect to fix compiler
errors on the first build.

Running next to other checkouts:

Several git worktrees are often built and run at the same time, and another
agent may be using its instance while you work.

- A build run from a checkout is a development instance (`DevInstance.swift`).
  It keeps its own settings, has an orange menu bar icon and shows its branch
  at the top of the popover footer. Its menu bar item's accessibility label is
  `Headroom (<branch>), usage limits`; use that to find yours.
- `swift run` quits the previous instance from the same checkout when it
  starts. You do not need to stop the old one first.
- Never quit Headroom by name (`pkill Headroom`, `killall Headroom`). That
  also kills the instances of other checkouts. Run
  `bash Scripts/stop_dev.sh`, which stops only this checkout's instances.
- `Scripts/package_app.sh` in a linked worktree builds an app with its own
  bundle id, so it can also run next to the others.
- The owner's own copy is `/Applications/Headroom.app`. Its icon is the normal
  template one, it has no branch line, and its accessibility label is
  `Headroom, usage limits`. Do not quit, replace or reinstall it while working
  on a branch; only update it via `bash Scripts/install.sh` when local `main`
  is updated.
- All instances share one screen. Only one popover can be open at a time, so
  do not take full-screen screenshots or assume the open popover is yours.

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
- Whenever you commit, merge, or pull new changes into local `main`, run
  `bash Scripts/install.sh` so `/Applications/Headroom.app` immediately runs
  the latest `main` (it builds committed `main` in a separate cache directory,
  leaves dev instances running, and is safe to run from any worktree).
