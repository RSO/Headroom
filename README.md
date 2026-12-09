# Headroom

A minimal macOS menu bar app that shows one bar per usage limit for your AI
subscriptions. For now: Claude and Antigravity.

| Dark | Light |
| --- | --- |
| ![Headroom design, dark](docs/reference/design-dark.png) | ![Headroom design, light](docs/reference/design-light.png) |

**Status:** builds and runs, and shows live usage for Claude and Antigravity.

## Run

Requires macOS 14 or later and Xcode 15 or later (or its command line tools).

```sh
swift run                      # quick run from the terminal
bash Scripts/package_app.sh    # build dist/Headroom.app
open dist/Headroom.app
```

You can also open `Package.swift` in Xcode and press Run.

"Launch at login" and limit notifications only work from the packaged `Headroom.app`.

## Install

To keep a copy running that follows the main branch:

```sh
bash Scripts/autoupdate.sh install     # from the main checkout
```

This builds the committed main, puts it in `/Applications/Headroom.app`, and
adds two launchd agents. One starts the app at login and restarts it after a
crash. The other installs a new build when main moves, here or on the remote
(checked every 15 minutes). Commits on other branches, uncommitted changes and
development instances do not affect it.

If main does not build, the installed app stays as it is and you get a
notification. `bash Scripts/autoupdate.sh status` shows which commit is
installed, and `uninstall` removes the agents. Leave "Launch at login" off in
this copy: launchd already starts it.

Builds from several checkouts (git worktrees) can run side by side. A build
run from a checkout keeps its own settings, has an orange menu bar icon and
shows its branch in the popover footer, and `swift run` only replaces the
previous instance from the same checkout. An app packaged in the main checkout
is the real one: normal icon, no branch line, normal settings.

## Layout of the project

| Path | What it holds |
| --- | --- |
| `Sources/Headroom/HeadroomApp.swift` | App entry point, `MenuBarExtra`, Settings scene |
| `Sources/Headroom/PopoverView.swift` | The popover: sections, footer, menu rows |
| `Sources/Headroom/LimitRow.swift` | One limit row and the capsule bar |
| `Sources/Headroom/LimitDetail.swift` | The hover detail of a row: pace, reset time, "Use" a reset |
| `Sources/Headroom/Pace.swift` | Where a limit is heading at its current rate |
| `Sources/Headroom/MenuBarIcon.swift` | The robot menu bar glyph |
| `Sources/Headroom/ProviderLogo.swift` | The Claude and Antigravity logos, drawn from vector paths |
| `Sources/Headroom/Models.swift` | `Subscription`, `Limit` and `LimitReset` |
| `Sources/Headroom/UsageStore.swift` | Observable store, refreshes every 5 minutes |
| `Sources/Headroom/LimitNotifier.swift` | macOS notifications at 90% used when the reset isn't soon |
| `Sources/Headroom/UsageProvider.swift` | Data source protocol and the placeholder provider |
| `Sources/Headroom/Providers/` | The live Claude and Antigravity providers and their shared helpers |
| `Tests/HeadroomTests/` | Unit tests (`swift test`) |
| `Sources/Headroom/DevInstance.swift` | Tells development builds from different checkouts apart |
| `Sources/Headroom/SettingsView.swift` | Used/left switch, notifications, launch at login |
| `Resources/Info.plist` | Bundle metadata (`LSUIElement`, placeholder bundle id) |
| `Scripts/package_app.sh` | Builds `dist/Headroom.app` |
| `Scripts/autoupdate.sh` | Installs the app and keeps it on the newest main |
| `docs/DESIGN.md` | The design spec with exact sizes |
| `docs/reference/` | Design renders and the reference screenshots |

## Design

The spec is in [docs/DESIGN.md](docs/DESIGN.md). The images:

| Image | What it is |
| --- | --- |
| [design-dark.png](docs/reference/design-dark.png) | The target design, dark |
| [design-light.png](docs/reference/design-light.png) | The target design, light |
| [01-codexbar-too-busy.png](docs/reference/01-codexbar-too-busy.png) | CodexBar: what to avoid (too much information) |
| [02-claude-usage-page.png](docs/reference/02-claude-usage-page.png) | Claude's usage page: clean, and the source of the Claude limits |
| [03-antigravity-usage-page.png](docs/reference/03-antigravity-usage-page.png) | Antigravity's usage page: source of the Antigravity limits |
| [04-omarchy-menu.png](docs/reference/04-omarchy-menu.png) | Omarchy's agents menu: the simplicity to aim for |

`01-codexbar-too-busy.png` shows a personal email address. Remove or crop it
before making this repository public.

## Where the numbers come from

Neither Claude nor Antigravity has an official public usage API as far as we
know, so both providers rely on unofficial routes that can break. Parts are
adapted from [CodexBar](https://github.com/steipete/CodexBar) (MIT license;
the notices are in the source files).

- **Claude:** reads the credentials the Claude Code CLI (`claude`) stores in
  the Keychain or in `~/.claude/.credentials.json`, and asks Anthropic's OAuth
  usage endpoint. Sign in with `claude` first.
- **Antigravity:** runs `agy usage --json`. Install and sign in to the
  Antigravity CLI (`agy`) first.

Usage is refreshed every five minutes. Keep the App Sandbox off: running a CLI
and reading stored credentials do not work inside it.

For the hover detail, a provider also sets each limit's `window` (its length,
for the pace lines) and `reset` (resets left to spend), and implements
`useReset(on:)`.

- **Claude resets:** the usage response lists the limit resets the account
  holds. A weekly reset shows on Weekly, a Fable reset on Fable · Weekly, a
  5-hour reset on 5-hour. "Use" and then "Confirm" sends the same claim request
  as `/limit-reset` in the Claude Code CLI. This spends a real reset and cannot
  be undone.
- **Antigravity:** has no resets.

To try the popover without touching the real account, run
`HEADROOM_SAMPLE_DATA=1 swift run`. It shows placeholder numbers, the footer
says "Sample data", and "Use" only changes those numbers.

## To do

- [ ] Compare the running popover with `docs/reference/design-dark.png`.
- [ ] Replace the placeholder bundle id `com.example.Headroom` in `Resources/Info.plist`.
