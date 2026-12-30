---
name: UVLS Edge Gauge
description: Operator control surface for the Orange Pi gauge reader, built as a single Material Design 3 teal/cyan page.
colors:
  primary: "#006874"
  on-primary: "#ffffff"
  primary-container: "#97f0ff"
  on-primary-container: "#001f24"
  secondary: "#4a6267"
  on-secondary: "#ffffff"
  secondary-container: "#cde7ec"
  on-secondary-container: "#051f23"
  tertiary: "#525e7d"
  on-tertiary: "#ffffff"
  tertiary-container: "#dae2ff"
  on-tertiary-container: "#0e1b37"
  error: "#ba1a1a"
  on-error: "#ffffff"
  error-container: "#ffdad6"
  on-error-container: "#410002"
  surface: "#f5fafb"
  on-surface: "#171d1e"
  surface-variant: "#dbe4e6"
  on-surface-variant: "#3f4849"
  outline: "#6f797a"
  outline-variant: "#bfc8ca"
  surface-1: "#edf6f8"
  surface-2: "#e5f2f4"
  surface-3: "#ddeef1"
  surface-4: "#daedf0"
  surface-5: "#d5eaee"
  scrim: "rgba(0,0,0,0.32)"
  success: "#1a7f4b"
  warning: "#a15c00"
  feed-surface: "#e8f4f6"
  slider-accent: "#14b8a6"
  toast-surface: "#2d3738"
  toast-on-surface: "#e0f2f4"
typography:
  brand:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "1.05rem"
    fontWeight: 400
    lineHeight: 1.35
  page-title:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "1.45rem"
    fontWeight: 600
    lineHeight: 1.35
  card-title:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "0.75rem"
    fontWeight: 500
    letterSpacing: "0.08em"
  section-title:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "0.75rem"
    fontWeight: 600
    letterSpacing: "0.06em"
  body:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.35
  body-compact:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "0.8125rem"
    fontWeight: 400
  label:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "0.75rem"
    fontWeight: 500
  button:
    fontFamily: "Roboto, system-ui, sans-serif"
    fontSize: "0.875rem"
    fontWeight: 500
    letterSpacing: "0.00625em"
  mono:
    fontFamily: "Roboto Mono, monospace"
    fontSize: "0.75rem"
    fontWeight: 400
    lineHeight: 1.6
rounded:
  xs: "4px"
  sm: "8px"
  md: "12px"
  pill: "20px"
  full: "50%"
spacing:
  xxs: "2px"
  xs: "4px"
  sm: "6px"
  md: "8px"
  lg: "10px"
  xl: "12px"
  2xl: "14px"
  3xl: "16px"
  4xl: "20px"
  5xl: "24px"
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    typography: "{typography.button}"
    rounded: "{rounded.pill}"
    padding: "0 14px"
    height: "34px"
  button-tonal:
    backgroundColor: "{colors.secondary-container}"
    textColor: "{colors.on-secondary-container}"
    typography: "{typography.button}"
    rounded: "{rounded.pill}"
    padding: "0 14px"
    height: "34px"
  button-outlined:
    backgroundColor: "transparent"
    textColor: "{colors.primary}"
    typography: "{typography.button}"
    rounded: "{rounded.pill}"
    padding: "0 14px"
    height: "34px"
  button-small:
    rounded: "16px"
    padding: "0 11px"
    height: "29px"
  button-extra-small:
    rounded: "14px"
    padding: "0 9px"
    height: "26px"
  card:
    backgroundColor: "{colors.surface-1}"
    textColor: "{colors.on-surface}"
    rounded: "{rounded.sm}"
    padding: "10px"
  input:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.on-surface}"
    typography: "{typography.body-compact}"
    rounded: "{rounded.xs}"
    padding: "6px 8px"
  feed-tab-active:
    backgroundColor: "{colors.secondary-container}"
    textColor: "{colors.on-secondary-container}"
    typography: "{typography.body-compact}"
    rounded: "{rounded.pill}"
    padding: "6px 16px"
  feed-hud:
    backgroundColor: "rgba(245,250,251,.92)"
    textColor: "{colors.on-surface-variant}"
    rounded: "{rounded.sm}"
    padding: "6px 9px"
    width: "148px"
  feed-placeholder:
    backgroundColor: "{colors.feed-surface}"
    textColor: "{colors.on-surface-variant}"
  toast:
    backgroundColor: "{colors.toast-surface}"
    textColor: "{colors.toast-on-surface}"
    rounded: "{rounded.xs}"
    padding: "12px 24px"
---

# Design System: UVLS Edge Gauge

## Overview

**Creative North Star: "The Instrument Panel"**

The edge web page is the control panel of an on-device computer-vision gauge reader. A maintainer opens it to see the gauge and tune the device in the same glance: the live camera sits on the left, the settings sit beside it, and the state of the stream is always legible. The visual language is Material Design 3, taken literally: tonal teal and cyan surfaces, pill buttons, filled cards, outlined fields, and compact accordions. Nothing is decorative; every color and elevation step means something about the state of the edge device.

The primary audience is the edge administrator on a desktop browser, so the desktop composition gets the sticky camera pane and automatic Edge Cam start, while phones and tablets get a calm single-column fallback with no unsolicited camera bandwidth. The palette stays light and low-chroma so the live annotated image, the red error state, and the green success state all read against it. The page is one HTML file (`edge/app/static/index.html`), so every rule here describes inline CSS with Material Design 3 custom properties.

**Key Characteristics:**
- Material Design 3 light scheme with a teal/cyan primary palette (`--md-primary: #006874`, `--md-primary-container: #97f0ff`) and `--md-surface: #f5fafb`.
- Roboto for everything and Roboto Mono for machine output; 14px base body with a compact 1.35 line height.
- Desktop two-pane workspace at `>= 961px` (camera left 3/5, settings right 2/5, sticky camera pane); single column below `961px` with settings first.
- Tonal elevation: filled surface cards, a frosted HUD, and three shadows (`--elev-1` through `--elev-3`).
- Pill buttons, 4px outlined inputs, 36px compact accordion rows, segmented feed tabs, and explicit stream placeholder states.
- Accessibility is part of the surface: a permanent `.sr-only` live region (`#feed-live-status`), a 2px teal focus-visible ring, WCAG AA placeholder text, and `prefers-reduced-motion` support.

## Colors

A Material Design 3 light palette built around a deep teal primary and a bright cyan primary container, with neutral blue-grey surfaces that keep the live camera image dominant.

### Primary
- **Deep Teal Primary** (`#006874`, `--md-primary` at `index.html:13`): primary buttons, active links, card titles, section summary text, the active focus ring (`2px solid var(--md-primary)` at `index.html:937`), and the brand mark.
- **Primary Container Cyan** (`#97f0ff`, `--md-primary-container`, `index.html:15`): tonal highlight container paired with `--md-on-primary-container: #001f24`.
- **On-Primary White** (`#ffffff`, `--md-on-primary`, `index.html:14`): text and the `G` mark on primary fills.

### Secondary
- **Slate Teal Secondary** (`#4a6267`, `--md-secondary`, `index.html:17`): secondary accents.
- **Secondary Container** (`#cde7ec`, `--md-secondary-container`, `index.html:19`): active feed tab, active interval chip, and tonal button fill, paired with `--md-on-secondary-container: #051f23`.
- **Tertiary Slate Blue** (`#525e7d`, `--md-tertiary`, `index.html:21`) and **Tertiary Container** (`#dae2ff`, `--md-tertiary-container`, `index.html:23`): reserved MD3 roles, used sparingly.

### Neutral
- **Surface** (`#f5fafb`, `--md-surface`, `index.html:29`): page background and focused input fill.
- **Surface 1** (`#edf6f8`, `--md-surface-1`, `index.html:35`): app header, cards, feed card, and overview items.
- **Surface 2** (`#e5f2f4`, `--md-surface-2`, `index.html:36`): feed header band.
- **Surface Variant** (`#dbe4e6`, `--md-surface-variant`, `index.html:31`): status badge and placeholder icon circle.
- **On Surface** (`#171d1e`, `--md-on-surface`, `index.html:30`) and **On Surface Variant** (`#3f4849`, `--md-on-surface-variant`, `index.html:32`): text and secondary text.
- **Outline** (`#6f797a`, `--md-outline`, `index.html:33`) and **Outline Variant** (`#bfc8ca`, `--md-outline-variant`, `index.html:34`): input borders, dividers, and hairlines.
- **Feed Surface** (`#e8f4f6`): the `.feed-body` and `.feed-placeholder` backdrop (`index.html:474`, `index.html:553`).

### Status
- **Error Red** (`#ba1a1a`, `--md-error`, `index.html:25`): error titles, offline status, and the scoped error placeholder title (`index.html:543`).
- **Success Green** (`#1a7f4b`, `--md-success`, `index.html:41`): online status dot and success text.
- **Warning Amber** (`#a15c00`): pending overview values and the dirty save state.
- **Slider Teal Accent** (`#14b8a6`): the range slider thumb (`index.html:754`, `index.html:763`) and its focus halo.
- **Toast Surface** (`#2d3738`) on **Toast Text** (`#e0f2f4`): the bottom snackbar (`index.html:688-689`).

### Named Rules
**The Teal Means Action Rule.** Primary teal (`#006874`) marks primary actions, active section titles, advanced summary text, and the 2px focus ring. Cyan (`#97f0ff`) is a container highlight, never a large page background.

**The Full-Opacity Feed Text Rule.** The stream placeholder subtitle uses full `var(--md-on-surface-variant)` (`#3f4849`) on `#e8f4f6` (about 8.1:1, WCAG AA). Never reduce its opacity; the old `opacity: .6` failed at 3.0:1.

## Typography

**Display / Body / Label-Mono Fonts:** Roboto (`Roboto, system-ui, sans-serif`, weights 300/400/500/700) and Roboto Mono (`Roboto Mono, monospace`, weights 400/500), loaded from Google Fonts in `index.html:9`. The type is functional and dense: uppercase 0.75rem labels for section identity, 14px Roboto for body copy, and Roboto Mono for the raw detection result block.

### Hierarchy
- **Brand** (400, `1.375rem` base, overridden to `1.05rem` by the compact block at `index.html:858`): the `Edge Gauge` wordmark next to the 28px `G` mark.
- **Page title** (600, `1.45rem`, `index.html:249`): the `Gauge Reader` heading.
- **Card title** (500, `0.75rem`, uppercase, `letter-spacing: .08em`, `--md-primary`, `index.html:316-323`): static card headings.
- **Section title** (600, `0.75rem`, uppercase, `letter-spacing: .06em`, `--md-primary`, `index.html:902`): compact accordion summaries inside Advanced settings.
- **Body** (400, `14px`, `line-height: 1.35`): base body text (`index.html:55-61`, compact line height at `index.html:813`).
- **Compact body** (400, `0.8125rem`): input/select text (`index.html:891`), slider values, placeholder subtitle (`index.html:570-573`).
- **Label** (500, `0.75rem`, `--md-on-surface-variant`): form labels (`index.html:341-346`) and HUD labels.
- **Button** (500, `0.875rem`, `letter-spacing: .00625em`, `index.html:157-160`): pill buttons and toolbar controls.
- **Mono** (400, `0.75rem`, `line-height: 1.6`): `#result-data` detection JSON (`index.html:668-679`).

## Layout

The page is a single centered workspace capped at `1920px` (`index.html:865-873`).

- **Desktop two-pane (`>= 961px`)**: `.main-grid` is `display: grid; grid-template-columns: minmax(0, 3fr) minmax(360px, 2fr); gap: 12px; align-items: start; padding: 12px 16px 20px; max-width: 1920px; margin: 0 auto;` (`index.html:865-873`). The camera `.feed-col` is `grid-column: 1; order: 1` and the `.config-col` settings pane is `grid-column: 2; order: 2` (`index.html:874-875`). At `>= 961px` `.feed-col` is `position: sticky; top: 104px; align-self: start; max-height: calc(100vh - 116px); overflow-y: auto; padding-right: 2px; scrollbar-width: thin;` while `.config-col` is `position: static; height: auto; overflow: visible; padding: 0;` (`index.html:876-879`).
- **Mobile and tablet (`<= 960px`)**: `.main-grid` is `display: flex; flex-direction: column; align-items: stretch;`, `.config-col` is `order: 1`, and `.feed-col` is `order: 2; position: static; max-height: none; overflow: visible; padding-right: 0;` (`index.html:880-884`).
- **Feed body heights** (appended at the end of `<style>` so source order wins, `index.html:934-936`): base `min-height: 260px; max-height: calc(100vh - 150px)`, `<= 640px` `min-height: 210px; max-height: 58vh`, `>= 961px` `min-height: 320px; max-height: calc(100vh - 270px)`.
- **Basic Settings stack**: `.basic-workflow` is `display: flex; flex-direction: column; gap: 8px;` (`index.html:815`). `buildSettingsLayout()` (`index.html:3282`) orders the cards Camera, Camera Controls (V4L2), Monitoring point, Gauge range, Automatic readings (`basic.append(...)` at `index.html:3391`), then appends `#advanced-settings` to `.config-col` (`index.html:3406`). Advanced cards are compact accordions closed by default (`initCompactSections()` at `index.html:3438`).
- **Header**: sticky at `top: 0`, `height: 48px`, `z-index: 100`, `padding: 0 12px` (`index.html:65-77`, compact override at `index.html:855`).
- **Spacing rhythm**: 2, 4, 6, 8, 10, 12, 14, 16, 20 and 24px; cards use 10px padding in the compact block, `.field-row` uses `gap: 7px; margin-bottom: 6px`, and `.main-grid` uses `gap: 12px`.

### Breakpoints (all observed in inline CSS)

| Breakpoint | Lines | Effective behavior |
|---|---|---|
| `min-width: 961px` | `277`, `876`, `936` | Desktop two-pane grid; `.feed-col` sticky (`top: 104px`, `max-height: calc(100vh - 116px)`); `.config-col` static; `.feed-body` min 320px / max `calc(100vh - 270px)`. JS uses the same query in `isDesktopViewport()` (`index.html:1631`) and the breakpoint listener (`index.html:3528-3529`). |
| `max-width: 1200px` | `296` | Legacy `.main-grid { grid-template-columns: 340px 1fr; }` and static `.workflow-col`; the later `.main-grid` rule at `865` and the `960px` rule at `880` win for the rendered layout. |
| `max-width: 960px` | `301`, `880` | Legacy single-column grid; compact override switches `.main-grid` to a flex column with settings first and feed second. No auto-start. |
| `max-width: 760px` | `849` | Overview strip becomes 2 columns; Advanced content and its columns become 1 column. |
| `max-width: 700px` | `617` | Detection result layout becomes 1 column. |
| `max-width: 640px` | `711`, `912`, `935` | Header 44px; toolbar and main grid padding shrink; feed tabs and selects compress; `.field-row` returns to 2 columns; `.feed-body` min 210px / max 58vh. |
| `max-width: 500px` | `337` | `.field-row` and `.field-row.three` collapse to 1 column. |
| `max-width: 380px` | `929` | Field rows 1 column, version tag hidden, extra stream selects hidden. |

### Named Rules
**The 961 Breakpoint Rule.** Desktop composition and automatic Edge Cam start begin at exactly `961px`: camera left `minmax(0, 3fr)`, settings right `minmax(360px, 2fr)`. Below `961px` the page is one column, settings first, and the camera never auto-starts.

**The Sticky Gauge Rule.** On desktop the camera pane is sticky (`top: 104px`) and the settings pane scrolls, because monitoring and tuning are one loop.

## Elevation & Depth

Material Design 3 tonal layering first, shadows second. The page background is `--md-surface` (`#f5fafb`); the header, cards, feed card and overview items sit on `--md-surface-1` (`#edf6f8`); the feed header band uses `--md-surface-2` (`#e5f2f4`). Deeper tonal steps (`--md-surface-3` to `--md-surface-5`) exist for MD3 state overlays. There is no dark mode.

### Shadow Vocabulary
- **Elevation 1** (`--elev-1: 0 1px 2px rgba(0,0,0,.12), 0 1px 3px 1px rgba(0,0,0,.08);` `index.html:47`): app header (`index.html:76`), primary buttons (`index.html:198`), feed card (`index.html:421`), base cards (`index.html:311`).
- **Compact card shadow** (`box-shadow: 0 1px 2px rgba(0,0,0,.1);` `index.html:886`): overrides base `.card` elevation in the compact block.
- **Elevation 2** (`--elev-2: 0 1px 2px rgba(0,0,0,.12), 0 2px 6px 2px rgba(0,0,0,.08);` `index.html:48`): `.btn-primary:hover` (`index.html:201`), HUD overlay (`index.html:511`), calibration instruction pill (`index.html:591`).
- **Elevation 3** (`--elev-3: 0 4px 8px 3px rgba(0,0,0,.10), 0 1px 3px rgba(0,0,0,.12);` `index.html:49`): the toast snackbar (`index.html:698`).
- **Frosted overlays**: HUD and calibration pill use `background: rgba(245,250,251,.92); backdrop-filter: blur(8px);` (`index.html:505-506`, `index.html:581-582`).

### Named Rules
**The Tonal Surface Rule.** Depth comes from MD3 tonal surfaces plus the three `--elev-*` shadows. Do not invent new shadow tiers or a dark theme; extend the surface scale instead.

## Shapes

- **Pill everything interactive**: `.btn` is `border-radius: 20px` (`index.html:173`), `.btn-sm` is `16px` (`index.html:221`), `.btn-xs` is `14px` (`index.html:228`), `.feed-tabs` is a 20px pill container with a 1px `--md-outline` border (`index.html:434-439`). The brand mark and status dots are circles (`50%`).
- **Cards**: base `.card` and `.feed-card` are `12px` (`index.html:309`, `index.html:419`); the compact block reduces both to `8px` (`index.html:886-887`), and the HUD to `8px` (`index.html:896`).
- **Fields**: 4px radius on `input`, `select`, `.form-select`, and the toast (`index.html:362`, `index.html:633`, `index.html:697`).
- **Borders and dividers**: 1px `--md-outline` on inputs and outlined buttons, 1px `--md-outline-variant` on the header, toolbar, feed header, HUD divider, and card separators. Focused inputs switch to a 2px `--md-primary` border (`index.html:386-391`).
- **Clipping**: `.feed-card` and `.feed-body` use `overflow: hidden`; `.compact-section` uses `overflow: clip`; `.btn` clips its `::after` state overlay with `border-radius: inherit`.

## Components

### Buttons
Character: flat MD3 pills with a state overlay, never a raised square.
- **Shape/colors**: `.btn` is height 34px, padding `0 14px`, `border-radius: 20px`, transparent background, 1px `--md-outline` border, `--md-primary` text (`index.html:157-178`, compact height at `index.html:862`). Variants: `.btn-primary` (filled `--md-primary`, white text, `--elev-1`, hover `--elev-2`), `.btn-tonal` (`--md-secondary-container` background, `--md-on-secondary-container` text), `.btn-outlined` (transparent with `--md-primary` border), `.btn.active` (tonal fill), `.btn:disabled` (`opacity: .38`, `cursor: not-allowed`).
- **Sizes**: `.btn-sm` 29px / `0 11px` / 16px radius; `.btn-xs` 26px / `0 9px` / 14px radius (`index.html:863-864`).
- **States**: `:hover::after` and `:active::after` overlay `currentColor` at `.08` and `.12` opacity (`index.html:191-192`); `:focus-visible` gets `outline: 2px solid var(--md-primary); outline-offset: 2px` (`index.html:937`).

### Cards
Character: filled tonal panels, not outlined boxes.
- **Shape/colors**: `.card` on `--md-surface-1`, compact `padding: 10px`, `border-radius: 8px`, `box-shadow: 0 1px 2px rgba(0,0,0,.1)` (`index.html:307-312`, `index.html:886`). `.card + .card` uses `margin-top: 6px`. `.card-title` is 0.75rem uppercase `--md-primary` with `margin-bottom: 8px`.
- **Variants**: `.feed-card` (`index.html:417-422`), `.result-card` (`index.html:606-609`), `.compact-section` (`details` accordion card, `index.html:901-909`), `.advanced-settings` (`details` wrapper, `index.html:837-848`).

### Inputs and selects
Character: MD3 outlined text fields on the page surface.
- **Shape/colors**: `input, select` use `--md-surface` background, 1px `--md-outline` border, `border-radius: 4px`, compact `padding: 6px 8px; font-size: .8125rem` (`index.html:356-366`, `index.html:891`). Hover border is `--md-on-surface`; focus is `border-color: var(--md-primary); border-width: 2px; padding: 5px 7px;` (`index.html:386-391`, `index.html:892`). Selects carry an inline SVG chevron (`index.html:393-399`).
- **Range sliders**: 4px track, 16px `#14b8a6` thumb, hover scale `1.2`, focus track `rgba(20,184,166,0.2)` and 3px halo `rgba(20,184,166,0.3)` (`index.html:736-775`). Value labels are `font-variant-numeric: tabular-nums`.
- **Camera controls**: each of brightness, contrast, gain and exposure absolute has a slider, a hidden numeric field, an `Actual:` readback, and a `Leave unchanged` link button (`.camera-leave`, `index.html:785-795`). Unsupported or applying controls are disabled at `opacity: .45`. `#camera-controls-status[data-error="true"]` uses `--md-error` (`index.html:784`).

### Feed tabs and stream header
Character: a segmented pill switch between Edge Cam and Client Cam.
- **Shape/colors**: `.feed-tabs` is a 20px pill with 1px `--md-outline`; `.feed-tab` is `.8125rem` / 500 with `padding: 6px 16px`, hover `rgba(0,104,116,.08)`, active `--md-secondary-container` fill with `--md-on-secondary-container` text (`index.html:434-463`). At `<= 640px` tabs shrink to `padding: 5px 9px; font-size: .75rem` (`index.html:921-922`).
- The feed header also holds the stream mode, FPS and quality selects, Start/Stop (`#btn-stream`), Detect and One-shot buttons (`index.html:1520-1554`).

### HUD overlay
Character: a frosted instrument readout pinned to the top-left of the video.
- **Shape/colors**: `.feed-hud` is `rgba(245,250,251,.92)` with `backdrop-filter: blur(8px)`, `border-radius: 8px` (compact), `padding: 6px 9px`, `min-width: 148px`, `box-shadow: var(--elev-2)`, `pointer-events: none` (`index.html:501-512`, compact at `index.html:896-897`). Rows show Value, Angle, Center, Confidence, a divider, and Status (`#hud-value` in `.accent` uses `--md-primary` bold `.9375rem`).

### Stream placeholder states
Character: an explicit state machine, never a blank box.
- `#feed-placeholder` (`index.html:1575-1579`) has `data-state` (`idle`, `loading`, `error`; hidden when `live`) and no `role` or `aria-live`. Background `#e8f4f6`, centered column, icon circle 64px `--md-surface-variant` at `opacity: .5`, title, and `.sub` subtitle at full `--md-on-surface-variant` (`index.html:547-573`).
- Exact copy set by `setFeedPlaceholder()` (`index.html:1635`): idle `No Camera Feed` / `Select source and press Start`; loading `Connecting to Edge camera…` / `Waiting for the first frame`; request error `Edge camera unavailable` / `Check the camera and press Start to retry`; 12 s timeout error `Edge camera unavailable` / `No frame received - press Start to retry`; client idle `Client Camera` / `Press Start to allow camera access`; live `Edge camera live` with empty subtitle (placeholder hidden).
- Error title color is scoped: `.feed-placeholder[data-state="error"] #feed-placeholder-title { color: var(--md-error); }` (`index.html:543-545`).
- `#feed-live-status` is a permanent `.sr-only` live region (`role="status" aria-live="polite"`, `index.html:1580`) that receives the announced title; `.sr-only` is defined at `index.html:938`.

### Compact accordions
Character: dense, uppercase, one-line category rows with a rotating chevron.
- `.compact-section > summary` is `min-height: 36px; padding: 5px 10px; padding-right: 62px; gap: 7px; color: var(--md-primary); font-size: .75rem; font-weight: 600; text-transform: uppercase; letter-spacing: .06em` (`index.html:902`). The `›` marker rotates 90deg on `[open]` with `transition: transform .12s` (`index.html:906-907`). `.section-category` is right-aligned `0.65rem` `--md-on-surface-variant`.
- `.advanced-settings > summary` is `padding: 14px 16px`, `--md-primary`, 600, with a `0.78rem` 400 descriptor in `--md-on-surface-variant` and a `›` rotating over `.15s` (`index.html:838-842`).

### Status badge and overview strip
- `.status-badge`: `--md-surface-variant` background, `--md-on-surface-variant` text, `0.75rem` 500, `padding: 3px 8px`, `border-radius: 16px`, with an 8px status dot (online `#1a7f4b`, offline `--md-error`) (`index.html:112-135`, compact `index.html:860`).
- `.overview-strip`: 4-column grid with 1px `--md-outline-variant` gaps, 12px radius, items on `--md-surface-1`; 2 columns at `<= 760px` (`index.html:251-265`, `index.html:849-852`).

### Toast
- `.toast`: fixed bottom `24px`, centered, `padding: 12px 24px`, `#2d3738` background, `#e0f2f4` text, 4px radius, `max-width: 480px`, `min-width: 280px`, `box-shadow: var(--elev-3)`, `transition: transform .25s cubic-bezier(.2,0,0,1), opacity .25s` (`index.html:682-707`). `.toast.show` sets `display: block`, `translateY(0)`, `opacity: 1`.

### Named Rules
**The Single Live Region Rule.** Stream state changes are announced only through the permanent `.sr-only` `#feed-live-status` (`role="status" aria-live="polite"`). `#feed-placeholder` never carries `aria-live` or `role`.

**The Instrument Focus Rule.** Every interactive control shows `outline: 2px solid var(--md-primary); outline-offset: 2px` on `:focus-visible` (`index.html:937`); never remove it without a replacement.

## Do's and Don'ts

### Do:
- **Do** use `var(--md-primary)` (`#006874`) for primary actions, active titles, advanced summaries, and focus rings.
- **Do** keep the `961px` breakpoint for both the two-pane layout (`minmax(0, 3fr) minmax(360px, 2fr)`) and the desktop-only Edge Cam auto-start.
- **Do** keep the camera pane sticky on desktop (`top: 104px`, `max-height: calc(100vh - 116px)`) and keep the camera controls inside Basic Settings in the order Camera, Camera Controls (V4L2), Monitoring point, Gauge range, Automatic readings.
- **Do** use the exact placeholder copy from `setFeedPlaceholder()` and announce state changes through the permanent `#feed-live-status` live region.
- **Do** scope error styling to `.feed-placeholder[data-state="error"] #feed-placeholder-title` and use `var(--md-error)`.
- **Do** keep the 2px `var(--md-primary)` focus-visible ring, the AA placeholder contrast (full `var(--md-on-surface-variant)` on `#e8f4f6`), and the `prefers-reduced-motion` rule.
- **Do** keep `SLIDER_RANGES` in sync with `getFormValues()` and `refreshSliders()`, and keep `edge/tests/test_edge_ui_layout.py` green.

### Don't:
- **Don't** introduce a framework, bundler, build step, or new CDN dependency; the edge UI stays one HTML file with Material Design 3 tokens and Roboto.
- **Don't** use a bare `[data-state="error"]` selector; it also matches `.overview-value`.
- **Don't** reduce `.feed-placeholder .sub` opacity or drop placeholder text below 4.5:1 contrast.
- **Don't** auto-start Edge Cam below `961px`, prompt for Client Cam permission on page load, or retry automatically after a request error or a manual Stop.
- **Don't** move Camera Controls into Advanced settings or remove the sticky camera pane on desktop.
- **Don't** add `aria-live` or `role` to `#feed-placeholder`; `#feed-live-status` is the single live region.
- **Don't** commit `runtime/config.json`, `.env`, or any generated secret.
