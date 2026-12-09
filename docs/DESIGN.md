# Headroom design spec

The target is `reference/design-dark.png` (and `reference/design-light.png`).
Those two images were rendered from the design mockup with a fallback font; in
the real app the text is San Francisco, so letter shapes differ slightly.
Everything else (layout, spacing, sizes, hierarchy) should match.
The renders predate the provider logos in front of the section titles and
hiding unused limits.

## Reference images

| File | What it is | Use it for |
| --- | --- | --- |
| `reference/design-dark.png` | The Headroom design, dark appearance | **The target.** Match this. |
| `reference/design-light.png` | The Headroom design, light appearance | **The target** in light mode. |

## Principles

1. One bar per limit, grouped by subscription. Nothing else in the body,
   apart from each provider's logo in front of its section title.
   More about one limit appears only when the pointer rests on its row.
2. No spend, token counts, charts, tabs, plan names or account names.
3. Follow macOS conventions: system font, system colors, automatic light and
   dark, a standard Settings… / Quit footer with the usual shortcuts.
4. Three subscriptions for now: Claude, Antigravity and Codex (shown only
   when the Codex CLI or Codex desktop app is installed).

## Content

| Section | Limit rows |
| --- | --- |
| Claude | Weekly; Fable · Weekly |
| Antigravity | Gemini · 5-hour; Gemini · Weekly; Claude & GPT · 5-hour; Claude & GPT · Weekly |
| Codex | 5-hour; Weekly (plus model-scoped limits such as Spark · 5-hour / Spark · Weekly when present) |

A section is only shown when its CLI (`claude` or `agy`) is installed. Only
limits with usage are shown; unused limits (`0% used`) are hidden, and a
section with no used limits is omitted. When no subscription has usage yet, the
body shows `No usage yet`. When no supported CLI is installed, the body shows
`No supported CLIs found.` with a link to the setup guide.

Each row shows:

- the limit name (left) and `Resets in 2d 16h` (right).
- a bar and `9% used` (or `91% left` when the "Bars show" setting is "Left").

All reset times in the rows are countdowns (`2d 16h`, `2h 30m`, `12m`), never
a mix of dates and durations.

## Hover detail

Resting the pointer on a limit row opens a standard popover beside the window,
with its arrow on that row. The row gets a faint highlight the moment the
pointer enters it, like a menu item whose submenu is about to open, and keeps
it while the detail is open.
An unused limit without resets has no detail.

| Line | Example | Meaning |
| --- | --- | --- |
| Resets | `Saturday 09:00`, `Today 19:30` | The reset as a clock time; the row already has the countdown. |
| Even pace | `62% used by now` | Where steady use over the whole window would be now. |
| At this pace | `24% used at reset` | Where the average rate so far leads. |
| | `Runs out in 3d 1h` (orange), `2d 22h before the reset` below it | The same, when that rate passes 100% before the reset. |
| | `Too early to tell` | In the first 2% of the window. |
| | `Limit reached` | At 100% used. |

Percentages follow the "Bars show" setting (`38% left by now`). The two pace
lines need the length of the limit window; without it only `Resets` shows.

Below a hairline, when the limit has resets to spend:
`1 reset left · expires in 1d 6h` and a small `Use` button. `Use` turns the line
into `Clear this limit now?` with a prominent `Confirm` button, because a spent
reset does not come back. `Use` is disabled on a limit that is not used. After
the reset the detail closes. If the reset fails, the footer status line says
why and the detail stays open.

Several resets of one kind are counted together; the expiry is that of the one
`Use` spends next. For Claude, a weekly reset shows on Weekly, a Fable reset on
Fable · Weekly and a 5-hour reset on 5-hour.

Timing: the highlight is immediate. The detail opens after the pointer rests
0.35 s on a row, and switches or closes 0.25 s after the pointer leaves, so
the pointer can cross from the row to the detail and sweeping over the list
does not flash details. The detail has no loading state: its numbers are
already in memory, the wait is only there to tell resting from passing.

Text is 12 regular, labels secondary; the reset line is 11 secondary. 12
padding, 6 between lines, 14 between label and value.

## Layout (points)

Popover, 300 wide, height from content:

- Body padding: 14 top, 14 sides, 12 bottom.
- Between sections: 12, a hairline divider, 12.
- Section title: 13 semibold, with the provider's logo (14 × 14) in front
  and a 6 gap between them. 10 below it.
- Row: name 13 regular; reset text 11 secondary, tabular digits. 6 below.
- Bar line: 14 high. Bar is a 6 high capsule that fills the width; 8 gap;
  value label 62 wide, right-aligned, 11 secondary, tabular digits.
- Between rows: 12.
- Full-width hairline divider, then the footer with 5 padding all round.
- Development builds only: a line, 24 high, with a branch glyph
  (`arrow.triangle.branch`) and the branch name (11 secondary) above the
  status line. The released app does not have it.
- Footer status line: menu-style refresh row, 24 high, 9 horizontal padding,
  6 corner radius, faint neutral highlight on hover (matching limit rows);
  `Updated 2 minutes ago` (11 secondary) on the left and a refresh glyph
  (`arrow.clockwise`) on the right.
- Inset hairline divider (9 inset, 5 above and below).
- `Settings…` with `⌘,` and `Quit Headroom` with `⌘Q`: menu-style rows,
  24 high, 9 horizontal padding, 6 corner radius, faint neutral highlight on
  hover (matching limit rows).

## Color

- Text: `primary` and `secondary` system label colors.
- Bar track: `quaternary` fill.
- Bar fill: the system accent color. From 75% used it is system orange, from
  90% used system red. The percentage text always carries the same
  information, so color is never the only signal.
- Provider logos: each provider's own mark in its own colors (Claude's spark
  in `#D97757`, Antigravity's arch with its color blend, OpenAI's blossom in
  the system label color for Codex). The colored marks are the only non-system
  colors in the popover.
- Background: the menu bar window's own material. Do not paint a custom one.

## Menu bar icon

A minimal happy robot head resembling Omarchy's Agents icon (domed head, side
ears, top antenna, happy `^ ^` chevron eyes), drawn in an 18 × 18 template
image so macOS tints it automatically for every menu bar state.

Development builds only: the same glyph in system orange instead of a
template image, so a build from a checkout is easy to tell from the released
app next to it in the menu bar.

## App icon

The same happy robot head in white centered on a dark graphite macOS squircle
(824 × 824 continuous rounded square on a 1024 × 1024 canvas with a subtle
inner rim and drop shadow), stored in `Resources/AppIcon.icns` and
`Resources/Assets.car`.
