---
version: "alpha"
name: "Coral"
description: "warm grey paper and a felt desk, cotton stationery lit from the left, system Latin-first CJK sans throughout with monospace code figures, letterpress card controls, vermilion-coral pressed into the stock for focus and settled links"
colors:
  canvas: "oklch(97% 0.006 55)"
  surface: "oklch(94.5% 0.007 55)"
  surface-strong: "oklch(91.5% 0.009 55)"
  ink: "oklch(21% 0.012 38)"
  ink-muted: "oklch(29% 0.013 40)"
  muted: "oklch(47% 0.013 45)"
  rule: "oklch(87% 0.009 55)"
  primary: "oklch(74% 0.125 30)"
  on-primary: "oklch(21% 0.012 38)"
  focus: "oklch(52% 0.165 29)"
typography:
  display:
    fontFamily: "-apple-system, BlinkMacSystemFont, \"Segoe UI\", \"Helvetica Neue\", Helvetica, Arial, \"PingFang SC\", \"Hiragino Sans GB\", \"Microsoft YaHei UI\", \"Microsoft YaHei\", \"Noto Sans CJK SC\", \"Noto Sans SC\", \"Source Han Sans CN\", sans-serif"
    fontWeight: 600
    letterSpacing: "-0.025em"
  body:
    fontFamily: "var(--font-display)"
  outlier:
    fontFamily: "\"SF Mono\", ui-monospace, Menlo, Consolas, \"Liberation Mono\", monospace"
rounded:
  card: "16px"
  stock: "8px"
  frame: "24px"
  pill: "999px"
elevation:
  card: "0 1px 2px oklch(20% 0.01 35 / 0.05)"
rule:
  hair: "1px"
x-theme:
  genre: "modern-minimal"
  paper:
    band: "light"
    L: 97
    hue: 55
  display:
    class: "grotesk-sans"
    face: "-apple-system"
  accent:
    band: "warm"
    hue: 29
  posture: "restrained"
  photo: "natural"
  material: "warm grey paper and a felt desk, cotton stationery lit from the left, Latin-first CJK system sans throughout with monospace code figures, letterpress card controls, vermilion-coral pressed into the stock for focus and link hover"
  pictured: "Desk hero, Ruled reading ledger, Multi-source stationery sheets, Sumi ink board"
  keywords: ["reader", "manga", "comic", "local-first", "e-ink", "webdav", "smb", "komga", "warm", "paper", "ink", "calm"]
  tokens:
    color-rule-2: "oklch(81% 0.011 55)"
    color-code-bg: "oklch(92.5% 0.008 55)"
    color-paper-bar: "oklch(97% 0.006 55 / 0.86)"
    color-accent-2: "oklch(52% 0.165 29)"
    color-cotton: "oklch(98.8% 0.0045 80)"
    color-desk: "oklch(94.3% 0.008 64)"
    color-print: "oklch(23% 0.012 38)"
    color-board: "oklch(21.5% 0.011 40)"
    color-board-surface: "oklch(26% 0.011 40)"
    color-board-type: "oklch(96.5% 0.006 70)"
    color-board-muted: "oklch(76% 0.01 60)"
    color-board-rule: "oklch(34% 0.011 42)"
    color-board-focus: "oklch(78% 0.115 30)"
    color-paid: "oklch(52% 0.165 29)"
    shade: "32% 0.03 50"
    lit: "100% 0.005 80"
    deep: "7% 0.01 40"
    radius-xs: "4px"
    radius-stock: "8px"
    radius-panel: "16px"
    radius-frame: "24px"
    edge-stock: "inset 0 1px 0 oklch(var(--lit) / 0.9), inset 0 -1px 0 oklch(var(--shade) / 0.07), 0 0 0 0.5px oklch(var(--shade) / 0.22), 0 1px 0 oklch(var(--shade) / 0.12)"
    cast-stock: "6px 5px 10px -6px oklch(var(--shade) / 0.3)"
    cast-stock-lift: "12px 10px 18px -8px oklch(var(--shade) / 0.3)"
    texture-opacity: "0.06"
---
<!-- design-atlas: entry=theme:coral; source=https://github.com/Nutlope/hallmark@8f6969f; license=MIT -->
<!-- customized: replaced external web fonts with Latin-first CJK system font stack to preserve zero third-party requests invariant (site/README.md); darkened --color-accent-2 / --color-focus to oklch(52% 0.165 29) for WCAG AA 5.2:1 contrast on cotton paper and alignment with Yomu's vermilion book-seal icon; added 4-step type scale, 4px spacing scale, concentric nested radii (24/16/8/4), 0.5px HiDPI hairline rule, dark ink board tokens, and inline data-URI paper grain within texture budget -->

## Overview

Yomu's static website pairs `theme:coral`'s warm cotton paper, sumi ink, and tactile letterpress controls with the visual identity of Yomu's app icon (textured warm paper, deep ink book, vermilion seal). UI chrome stays strictly in warm paper and ink neutrals so full-color manga covers and ink page-curl screenshots hold visual priority.

## Colors

All colors live in `site/assets/css/tokens.css` as OKLCH custom properties. Component styles in `site/assets/css/site.css` never write color literals.

- **Paper grounds:** `--color-paper` (`oklch(97% 0.006 55)`), `--color-paper-2` (`oklch(94.5% 0.007 55)`), `--color-paper-3` (`oklch(91.5% 0.009 55)`), `--color-desk` (`oklch(94.3% 0.008 64)`), `--color-cotton` (`oklch(98.8% 0.0045 80)`).
- **Sumi ink text:** `--color-ink` (`oklch(21% 0.012 38)`), `--color-ink-2` (`oklch(29% 0.013 40)`), `--color-print` (`oklch(23% 0.012 38)`), `--color-muted` (`oklch(47% 0.013 45)` — > 5.5:1 on paper and > 5.1:1 on paper-2).
- **Hairline rules:** `--color-rule` (`oklch(87% 0.009 55)`), `--color-rule-2` (`oklch(81% 0.011 55)`).
- **Vermilion-coral seal accent:** `--color-accent-2` / `--color-focus` / `--color-paid` (`oklch(52% 0.165 29)` — > 5.1:1 on cotton/paper, reserved for focus rings, link hover underlines, and subtle seal markers).
- **Sumi ink board (one dark contrast band per page):** `--color-board` (`oklch(21.5% 0.011 40)`), `--color-board-surface` (`oklch(26% 0.011 40)`), `--color-board-type` (`oklch(96.5% 0.006 70)` — > 15:1), `--color-board-muted` (`oklch(76% 0.01 60)` — > 7.5:1), `--color-board-rule` (`oklch(34% 0.011 42)`), `--color-board-focus` (`oklch(78% 0.115 30)`).

## Typography

Four deliberate sizes (all ≥ 14px), differentiated by weight, ink tone, and whitespace:

- **Display (`--text-display`):** `clamp(1.875rem, 3.6vw, 2.875rem)`, weight 600, tracking `-0.025em`, line-height `1.14` (ZH) / `1.08` (EN).
- **Section heading (`--text-lg`):** `clamp(1.375rem, 2.2vw, 1.75rem)`, weight 600, tracking `-0.02em`, line-height `1.22`.
- **Body & subheading (`--text-base`):** `1rem` (16px). Body copy at weight 400 in `--color-ink-2`, line-height `1.65`; subheadings (`h3`) at weight 600 in `--color-ink`, line-height `1.35`.
- **Small / metadata (`--text-sm`):** `0.875rem` (14px), weight 400–500, sentence case, zero uppercase tracking.
- **Code & tabular specs (`--font-outlier`):** Monospace reserved strictly for `<code>`, ABI tokens, and release checksum/version specs — never decorative labels.

## Layout & Spacing

4px spacing grid (`--space-1: 4px` through `--space-10: 96px`), container width `--shell: 1120px`, alternating section separators:

1. Felt desk hero (`--color-desk` with left daylight gradient and inline SVG paper grain at `--texture-opacity: 0.06`), asymmetric 2-column grid with real app screenshot in a cotton print mount.
2. Reading showcase on `--color-paper` separated by hairline rule: real page-curl screenshot beside a hairline-ruled specification ledger.
3. Multi-source library section on `--color-paper-2` tonal band: four cotton stationery sheets (`--color-cotton`, `--edge-stock`, `--cast-stock`).
4. Single sumi ink board band (`--color-board`) for engineering craft (tablet/E-Ink, storage governance, redacted diagnostics, clean store builds).
5. Install & ABI guide on `--color-paper`: step list beside a cotton stationery spec panel.

## Elevation, Depth & Shapes

- One daylight direction from the top-left (`--edge-stock`, `--cast-stock`, `--cast-stock-lift`).
- Concentric nested corners (`r = R - p`) on the 4px grid: screenshot print mount `24px` with `8px` padding → inner screenshot `16px`; stationery panel `16px` with `24px` padding → inner controls `8px`; progressive enhancement via `@supports (corner-shape: superellipse(1.25))`.
- Hairlines: `1px` default, `0.5px` on `@media (min-resolution: 2dppx)`.
- Real app screenshots only — no drawn phone bezels or simulated UI chrome.

## Components

- **Letterpress card buttons (`.btn`):** `8px` radius, `min-height: 48px`, `white-space: nowrap`. Primary `.btn--ink` (`--color-board` fill, `--color-board-type` text), secondary `.btn--card` (`--color-cotton` fill, `--edge-stock` + `--cast-stock`). Hover lifts `1px`; `:active` presses `1px` down; `:focus-visible` shows an immediate `2px` `--color-focus` outline (`--color-board-focus` on dark board).
- **Cotton stationery sheet (`.sheet`):** `16px` radius, `--color-cotton` surface, `--edge-stock` hairline edge, `--cast-stock` resting shadow. Non-interactive cards have no hover lift.
- **Monochrome inline icons:** Single set, `viewBox="0 0 24 24"`, `20×20`, `stroke-width="1.5"`, `stroke="currentColor"`, `fill="none"`, `aria-hidden="true"`.

## Motion

- Minimal state-only transitions on explicit properties (`transform`, `background-color`, `border-color`, `color`, `box-shadow`, `text-decoration-color`) over `180ms` `cubic-bezier(0.22, 1, 0.36, 1)`.
- Immediate `:focus-visible` indicator (zero outline transition).
- `@media (prefers-reduced-motion: reduce)` disables all transitions and smooth scrolling.

## Do's and Don'ts

### Do

- Keep chrome warm monochrome (paper + sumi ink) so colorful manga covers stand out.
- Use root-absolute URLs (`/assets/...`, `/en/`) everywhere so `404.html` renders cleanly at any path depth.
- Keep zero JavaScript and zero third-party network requests.

### Don't

- Never add purple/blue gradients, gradient text, glowing orbs, colored left-border stripes, eyebrow pills, or middle-dot (`·`) separators.
- Never load external fonts, scripts, or analytics.
- Never write raw color or font literals outside `site/assets/css/tokens.css`.
- Never draw fake phone frames around screenshots.

## Known Gaps

- **Zero third-party font constraint:** `theme:coral` upstream loads `General Sans` (Fontshare) and `Geist Mono` (Google Fonts). Because `site/` enforces zero third-party requests (`site/README.md`, `AGENTS.md`), typography uses a Latin-first CJK system sans stack (`-apple-system`, `"Segoe UI"`, `"PingFang SC"`, `"Microsoft YaHei UI"`, `"Noto Sans CJK SC"`) and OS monospace (`"SF Mono"`, `ui-monospace`, `Consolas`).
- **No external texture files:** Paper grain uses a single inline data-URI SVG fractalNoise filter at `--texture-opacity: 0.06` only on the hero desk surface, staying within the texture budget and zero-extra-request invariant.
- **Static site only:** There are no interactive forms or dynamic client scripts; disabled button styles are kept in `site.css` for completeness while `radius-input` and `press-groove` are omitted until forms exist.
- **English-locale screenshots:** The repository currently provides Chinese-locale app screenshots (`docs/assets/screenshots/library.png`, `reader_curl.png`), so `/en/` shares those real captures until dedicated English-locale captures are added to `docs/assets/screenshots/`.
