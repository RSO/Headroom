# Headroom design spec

The target is `reference/design-dark.png` (and `reference/design-light.png`).
Those two images were rendered from the design mockup with a fallback font; in
the real app the text is San Francisco, so letter shapes differ slightly.
Everything else (layout, spacing, sizes, hierarchy) should match.
The renders predate the provider logos in front of the section titles.

## Reference images

| File | What it is | Use it for |
| --- | --- | --- |
| `reference/design-dark.png` | The Headroom design, dark appearance | **The target.** Match this. |
| `reference/design-light.png` | The Headroom design, light appearance | **The target** in light mode. |
| `reference/01-codexbar-too-busy.png` | CodexBar's popover | What to avoid: tabs, spend, tokens, charts, reserve/deficit text. |
| `reference/02-claude-usage-page.png` | Claude's own usage page | Liked for its cleanliness. Source of the Claude limits. |
| `reference/03-antigravity-usage-page.png` | Antigravity's usage page | Source of the Antigravity limits. |
| `reference/04-omarchy-menu.png` | Omarchy's agents menu | Liked for simplicity: label, bar, time, nothing else. |

Note: `01-codexbar-too-busy.png` shows a personal email address. Remove or
crop it before making this repository public.

## Principles

1. One bar per limit, grouped by subscription. Nothing else in the body,
   apart from each provider's logo in front of its section title.
2. No spend, token counts, charts, tabs, plan names or account names.
3. Follow macOS conventions: system font, system colors, automatic light and
   dark, a standard Settings… / Quit footer with the usual shortcuts.
4. Two subscriptions for now: Claude and Antigravity.

## Content

| Section | Limit rows |
| --- | --- |
| Claude | Weekly; Fable · Weekly |
| Antigravity | Gemini · 5-hour; Gemini · Weekly; Claude & GPT · 5-hour; Claude & GPT · Weekly |

Each row shows:

- the limit name (left) and `Resets in 2d 16h` (right). A limit whose window
  has not started shows `Unused` instead.
- a bar and `9% used` (or `91% left` when the "Bars show" setting is "Left").

All reset times are countdowns (`2d 16h`, `2h 30m`, `12m`), never a mix of
dates and durations.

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
- Footer status line, 24 high: `Updated 2 minutes ago` (11 secondary) with a
  22 × 22 refresh button (`arrow.clockwise`) on the right.
- Inset hairline divider (9 inset, 5 above and below).
- `Settings…` with `⌘,` and `Quit Headroom` with `⌘Q`: menu-style rows,
  24 high, 9 horizontal padding, 6 corner radius, accent highlight on hover.

## Color

- Text: `primary` and `secondary` system label colors.
- Bar track: `quaternary` fill.
- Bar fill: the system accent color. From 75% used it is system orange, from
  90% used system red. The percentage text always carries the same
  information, so color is never the only signal.
- Provider logos: each provider's own mark in its own colors (Claude's spark
  in `#D97757`, Antigravity's arch with its color blend), the same in light
  and dark. They are the only non-system colors in the popover.
- Background: the menu bar window's own material. Do not paint a custom one.

## Menu bar icon

A minimal happy robot head resembling Omarchy's Agents icon (domed head, side
ears, top antenna, happy `^ ^` chevron eyes), drawn in an 18 × 18 template
image so macOS tints it automatically for every menu bar state.
