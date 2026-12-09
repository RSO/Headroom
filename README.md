# Headroom

A minimal macOS menu bar app that shows one bar per usage limit for your AI
subscriptions. For now: Claude, Antigravity and Codex.

<img src="docs/screenshot.png" alt="Headroom menu bar popover" width="471">

## Install

Requires macOS 14 or later and Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/RSO/Headroom.git
cd Headroom
bash Scripts/install.sh
```

This builds Headroom, installs it to `/Applications/Headroom.app`, and opens it.
Look for the robot icon in the menu bar, and turn on **Launch at login** in
Settings if you want it to start automatically.

### Updating

From your cloned `Headroom` folder:

```sh
git pull && bash Scripts/install.sh
```

### Uninstalling

Quit Headroom from the menu bar popover and move `/Applications/Headroom.app` to
the Trash.

## Providers

Headroom only shows sections for tools it finds installed on your Mac
(`~/.local/bin`, `~/.claude/local`, Homebrew, `/usr/local/bin`,
`~/.antigravity/bin`, `~/.npm-global/bin`, `/Applications/Codex.app`, or
anywhere on `PATH`). Once a provider is installed and signed in, refresh
(`⌘R`) or wait for the next 5-minute poll for its section to appear.

### Claude

Requires the [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code/overview)
(`claude`).

1. Install Claude Code so `claude` is available on your `PATH` (or in
   `~/.local/bin` / `~/.claude/local`).
2. Sign in by running `claude` (or `claude auth login`).

Headroom reads the OAuth credentials `claude` stores in the macOS Keychain (or
`~/.claude/.credentials.json`) and queries Anthropic's OAuth usage endpoint.

### Antigravity

Requires the Antigravity CLI (`agy`).

1. Install the Antigravity CLI so `agy` is available on your `PATH` (or in
   `~/.local/bin` / `~/.antigravity/bin`).
2. Sign in by running `agy`.

Headroom runs `agy usage --json` to read your usage limits.

### Codex

Requires the Codex CLI (`codex`) or the Codex desktop app (`Codex.app`).

1. Install `codex` (or `Codex.app`).
2. Sign in by running `codex login` (or signing in to the Codex app).

Headroom reads `~/.codex/auth.json` (respecting `CODEX_HOME` and
`chatgpt_base_url` in `config.toml`) and queries ChatGPT's `wham/usage`
endpoint, falling back to `codex app-server` JSON-RPC when credentials are
missing or need refresh.

## Where the numbers come from

Neither Claude, Antigravity nor Codex has an official public usage API as far as we
know, so all providers rely on unofficial routes that can break. Parts are
adapted from [CodexBar](https://github.com/steipete/CodexBar) (MIT license;
see [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) and the notices in the source
files).

Usage is refreshed every five minutes.

For the hover detail, a provider also sets each limit's `window` (its length,
for the pace lines) and `reset` (resets left to spend), and implements
`useReset(on:)`.

- **Claude resets:** the usage response lists the limit resets the account
  holds. A weekly reset shows on Weekly, a Fable reset on Fable · Weekly, a
  5-hour reset on 5-hour. "Use" and then "Confirm" sends the same claim request
  as `/limit-reset` in the Claude Code CLI. This spends a real reset and cannot
  be undone.
- **Antigravity and Codex:** have no spendable resets.

## Credentials and network access

Headroom runs without the macOS App Sandbox so it can invoke the local `claude`,
`agy` and `codex` CLIs and read the credentials that `claude` and `codex` store. Everything it
reads and sends is open to inspection in `Sources/Headroom/Providers/`:

- **Claude credentials:** read from the macOS Keychain via
  `/usr/bin/security find-generic-password` (service `Claude Code-credentials`,
  or the `CLAUDE_CONFIG_DIR`-scoped variant) with a fallback to
  `~/.claude/.credentials.json`. When spending a limit reset, it also reads
  `oauthAccount.organizationUuid` from those credentials or `~/.claude.json`.
  Headroom never uses or rotates Claude's refresh token directly; if the access
  token has expired, it runs `claude auth status --json` so the CLI handles
  refreshing, then re-reads the token.
- **Claude network requests:** the OAuth bearer token is sent only over HTTPS
  to `https://api.anthropic.com` (`GET /api/oauth/usage` to read limits, and
  `POST /api/organizations/<org>/reset_rate_limits` only after you click
  **Use** and **Confirm** on a reset). Requests use an ephemeral `URLSession`
  with disk caching disabled, and tokens are never written to logs or disk.
- **Antigravity:** Headroom does not read Antigravity credentials directly; it
  only runs `agy usage --json` and parses stdout.
- **Codex credentials and network requests:** active only when the `codex` CLI
  or `Codex.app` is installed. Reads `~/.codex/auth.json` (or
  `$CODEX_HOME/auth.json`, with `~/.config/codex/auth.json` fallback) and sends
  the bearer token over HTTPS to `https://chatgpt.com/backend-api/wham/usage`
  (or the `chatgpt_base_url` configured in `config.toml`; PAT tokens also query
  `https://auth.openai.com/api/accounts/v1/user-auth-credential/whoami`).
  Headroom never rotates Codex's refresh token directly; when credentials are
  missing or need refresh, it falls back to `codex -s read-only -a never
  app-server` (`account/rateLimits/read`). Requests use an ephemeral
  `URLSession` with caching and cookies disabled.
- **No telemetry:** Headroom makes no other network requests and collects no
  analytics. Settings and notification state are stored locally in
  `UserDefaults`.

## Development

Requires macOS 14 or later and Xcode 15 or later (or its command line tools).

```sh
swift run                         # quick run from the terminal
HEADROOM_SAMPLE_DATA=1 swift run  # run with placeholder data
swift test                        # run unit tests
bash Scripts/package_app.sh       # build dist/Headroom.app
```

You can also open `Package.swift` in Xcode and press Run.

- "Launch at login" and limit notifications only work from the packaged `Headroom.app`.
- With `HEADROOM_SAMPLE_DATA=1`, the popover shows placeholder numbers, the
  footer says "Sample data", and **Use** only changes those numbers without
  touching any real account.

### Running development builds alongside the installed app

Builds from several checkouts (git worktrees) can run side by side. A build
run from a checkout keeps its own settings, has an orange menu bar icon and
shows its branch in the popover footer, and `swift run` only replaces the
previous instance from the same checkout. An app packaged in the main checkout
is the real one: normal icon, no branch line, normal settings.

`Scripts/install.sh` builds committed local `main` in a separate cache
directory (reusing `.build` for fast incremental rebuilds), replaces
`/Applications/Headroom.app`, and restarts only the installed copy. Uncommitted
changes, feature branches and linked worktrees do not affect it, and it never
fetches from a remote. Pass `--force` to rebuild the same commit, or a ref
(e.g. `HEAD`) to install another revision.

### Project layout

| Path | What it holds |
| --- | --- |
| `Sources/Headroom/HeadroomApp.swift` | App entry point, `MenuBarExtra`, Settings scene |
| `Sources/Headroom/PopoverView.swift` | The popover: sections, footer, menu rows |
| `Sources/Headroom/LimitRow.swift` | One limit row and the capsule bar |
| `Sources/Headroom/LimitDetail.swift` | The hover detail of a row: pace, reset time, "Use" a reset |
| `Sources/Headroom/Pace.swift` | Where a limit is heading at its current rate |
| `Sources/Headroom/MenuBarIcon.swift` | The robot menu bar glyph |
| `Sources/Headroom/ProviderLogo.swift` | The Claude, Antigravity and Codex logos, drawn from vector paths |
| `Sources/Headroom/Models.swift` | `Subscription`, `Limit` and `LimitReset` |
| `Sources/Headroom/UsageStore.swift` | Observable store, refreshes every 5 minutes |
| `Sources/Headroom/LimitNotifier.swift` | macOS notifications at 90% used when the reset isn't soon |
| `Sources/Headroom/UsageProvider.swift` | Data source protocol and the placeholder provider |
| `Sources/Headroom/Providers/` | The live Claude, Antigravity and Codex providers and their shared helpers |
| `Tests/HeadroomTests/` | Unit tests (`swift test`) |
| `Sources/Headroom/DevInstance.swift` | Tells development builds from different checkouts apart |
| `Sources/Headroom/SettingsView.swift` | Used/left switch, notifications, launch at login |
| `Resources/Info.plist` | Bundle metadata (`LSUIElement`, bundle id, `AppIcon`) |
| `Resources/AppIcon.icns` | Fallback macOS app icon |
| `Resources/Assets.car` | Compiled asset catalog holding the app icon |
| `Scripts/package_app.sh` | Builds `dist/Headroom.app` |
| `Scripts/install.sh` | Builds local `main`, installs `/Applications/Headroom.app`, and relaunches it |
| `docs/DESIGN.md` | The design spec with exact sizes |
| `docs/reference/` | Design renders |

### Design

The spec is in [docs/DESIGN.md](docs/DESIGN.md). The design renders:

| Image | What it is |
| --- | --- |
| [design-dark.png](docs/reference/design-dark.png) | The target design, dark |
| [design-light.png](docs/reference/design-light.png) | The target design, light |

## License

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
