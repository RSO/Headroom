# Headroom

A minimal macOS menu bar app that shows one bar per usage limit for your AI
subscriptions. For now: Claude and Antigravity.

| Dark | Light |
| --- | --- |
| ![Headroom design, dark](docs/reference/design-dark.png) | ![Headroom design, light](docs/reference/design-light.png) |

**Status:** the app shell and popover are written to match the design, but the
code has not been compiled yet, and it shows placeholder numbers
(`SampleUsageProvider`), not live data.

## Run

Requires macOS 14 or later and Xcode 15 or later (or its command line tools).

```sh
swift run                      # quick run from the terminal
bash Scripts/package_app.sh    # build dist/Headroom.app
open dist/Headroom.app
```

You can also open `Package.swift` in Xcode and press Run.

"Launch at login" only works from the packaged `Headroom.app`.

Builds from several checkouts (git worktrees) can run side by side. A build
run from a checkout keeps its own settings and shows its branch in the popover
footer, and `swift run` only replaces the previous instance from the same
checkout. An app packaged in the main checkout is the real one: no branch
line, normal settings.

## Layout of the project

| Path | What it holds |
| --- | --- |
| `Sources/Headroom/HeadroomApp.swift` | App entry point, `MenuBarExtra`, Settings scene |
| `Sources/Headroom/PopoverView.swift` | The popover: sections, footer, menu rows |
| `Sources/Headroom/LimitRow.swift` | One limit row and the capsule bar |
| `Sources/Headroom/MenuBarIcon.swift` | The robot menu bar glyph |
| `Sources/Headroom/ProviderLogo.swift` | The Claude and Antigravity logos, drawn from vector paths |
| `Sources/Headroom/Models.swift` | `Subscription` and `Limit` |
| `Sources/Headroom/UsageStore.swift` | Observable store, refreshes every 5 minutes |
| `Sources/Headroom/UsageProvider.swift` | Data source protocol and the placeholder provider |
| `Sources/Headroom/DevInstance.swift` | Tells development builds from different checkouts apart |
| `Sources/Headroom/SettingsView.swift` | Used/left switch, launch at login |
| `Resources/Info.plist` | Bundle metadata (`LSUIElement`, placeholder bundle id) |
| `Scripts/package_app.sh` | Builds `dist/Headroom.app` |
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

## Next: real data

Neither Claude nor Antigravity has an official public usage API as far as we
know, so this relies on unofficial routes that can break.

1. **Fastest:** write a `UsageProvider` that runs the `codexbar` command line
   tool from [CodexBar](https://github.com/steipete/CodexBar)
   (`brew install steipete/tap/codexbar`) and maps its output to
   `[Subscription]`. Check its output format first.
2. **Self-contained:** port only the Claude and Antigravity fetching code from
   CodexBar (MIT license, keep the notice) into two `UsageProvider` types.

Then pass the provider to `UsageStore(provider:)` in `HeadroomApp.swift`.
Keep the App Sandbox off: running a CLI and reading stored credentials do not
work inside it.

## To do

- [ ] Compile, run, and fix whatever the compiler reports.
- [ ] Compare the running popover with `docs/reference/design-dark.png`.
- [ ] Replace `SampleUsageProvider` with real data.
- [ ] Replace the placeholder bundle id `com.example.Headroom` in `Resources/Info.plist`.
