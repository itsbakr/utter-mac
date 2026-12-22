# Yapnip design system

This is the visual and interaction reference for the Yapnip Hub: the main window with Home, Insights, History and Notetaker, then the Library (Dictionary, Snippets, Styles, Scratchpad), then Settings. It also covers the windows and panels that share its look: the Scratchpad note editor, the dictation pill and the resting bar (sections 8.18 to 8.20), and the Notetaker's meeting cards, meeting pill and meeting window (sections 8.22 to 8.24). The pill's behaviour stays in SPEC 10.1; this file sets how it looks. Window behaviour, settings storage and data sources are in [SPEC.md](SPEC.md) and [FEATURES.md](FEATURES.md); this file covers how the Hub looks, moves and reads.

Every value below is a token. Views use tokens, never raw numbers or hex values.

## 1. Principles

1. **The icon is the brand.** The app icon's violet plate and its white-to-peach voice bars appear as a full surface on two heroes, where the bars draw real data: Home (words by hour) and Notetaker (the live You and Them levels while notes run, 10.16). The Notetaker hero is a recorded exception: the plate was reserved for the Today hero, and Notetaker takes it because its bars carry live data and the page is where notes start. Elsewhere the plate shrinks to a mark that always means "spoken": the talk card, spoken-trigger chips, the heard-as voice pill, the Command Mode pill and the resting bar's microphone. Everything else is warm paper and tactile cards, so the plate stays the focal point.
2. **Depth, warmth, hierarchy. No plain boxes.** Every card is top-lit (an inner highlight on its top edge), lifted by a contact shadow and an ambient shadow, opens with a tinted icon tile, and carries a figure, a chart, an illustration or real controls. A card that is only a label and a value list is not finished.
3. **Native structure, crafted surfaces.** The shell is a `NavigationSplitView` with a real toolbar row, `.searchable` bound to Command-F on every page, `List(selection:)`, `Table`, Swift Charts, `Form` and `ContentUnavailableView`. Custom drawing is for brand surfaces, cards and charts.
4. **Honest numbers.** A figure has one definition and one value everywhere it appears (section 13). History and Insights use the local calendar day. Daily quota counters use UTC and the app shows the local reset time.
5. **Plain English.** Units are spelled out ("130 words", "9.8K of 200K", "1m 12s"), never "w", "tok" or "11d". Times follow the system 12 or 24 hour setting.
6. **Both appearances are designed.** Light is warm paper; dark is plum ink with its own chosen values, not an inversion of light.

## 2. Colour tokens

### 2.1 Brand (both appearances)

| Token | Hex | Use |
|---|---|---|
| `plateTop` | `#8A72FA` | Plate gradient start (light) |
| `plateMid` | `#5A3EDB` | Plate gradient middle (light) |
| `plateBase` | `#2A1A86` | Plate gradient end (light) |
| `peach` | `#FFAE94` | Voice bars, warm marks on the plate |
| `peachLight` | `#FFE9E1` | Hero figure gradient end |
| `ink` | `#16122E` | Brand ink |
| `lilac` | `#B9A8FF` | Canvas glow, pill voice bars |
| `buttonTop` / `buttonBase` | `#8C75FF` / `#5F43E2` | Prominent button, selected scope chip, switch on |
| `voiceBar` | `#FFFDFB` to `#FFE2D6` to `#FFAE94` | Voice bars, top to bottom |

The plate gradient runs top-left to bottom-right: light `#8A72FA` (0), `#5A3EDB` (0.45), `#2A1A86` (1); dark `#7A62F0`, `#4F34CF`, `#24166F`. Two radial blooms sit on top: white at 22% (dark 14%) from the top-left, peach at 30% from the bottom.

### 2.2 Surfaces and text

"brown" below is `#6B4A2B` and "umber" is `#6A4426`: light-mode strokes and shadows are warm, never grey.

| Token | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#FAF6F0` | `#1A1620` | Window background behind cards |
| `canvasGlowWarm` | `#FFAE94` at 18% | `#FFAE94` at 7% | Radial glow, top right |
| `canvasGlow` | `#B9A8FF` at 16% | `#B9A8FF` at 8% | Radial glow, bottom left |
| `sidebarTop` / `sidebarBottom` | `#F2EBE1` / `#EDE5D9` | `#231E2B` / `#1E1A25` | Sidebar panel, one step off the canvas |
| `cardTop` / `card` | `#FFFFFF` / `#FFFDFA` | `#27222F` / `#221E29` | Card fill, top to bottom |
| `highlight` | white | white 9% | Inner top-edge highlight on cards, buttons, keycaps |
| `inset` | `#F6F1EA` | `#2D2836` | Wells: metric strips, players, heard-as capsules |
| `insetStroke` | brown 7% | white 6% | Well stroke |
| `control` | `#FFFFFF` | `#332D3C` | Bordered controls, scope chips, search field |
| `hairline` | brown 10% | white 7.5% | Card and control strokes, dividers, gridlines |
| `track` | `#F1EBE3` | `#332D3C` | Empty part of meters and bars (never darker than the card) |
| `selection` | `#FFFFFF` | `#2E2838` | Selected sidebar row and pane item |
| `text` | `#16122E` | `#F6F1EB` | Primary text and figures |
| `text2` | `#5A5366` | `#B8AFC3` | Secondary text, previews |
| `text3` | `#696274` | `#9A91A7` | Meta, captions, axis labels |

### 2.3 Accent and status

| Token | Light | Dark | Use |
|---|---|---|---|
| `accent` | `#6A50E8` | `#9C88FF` | Marks, focus, selection stroke |
| `accentStrong` | `#5536D6` | `#C2B4FF` | Links and accent text |
| `accentWash` | `#7F66F5` 12% | `#7F66F5` 20% | Selected rows, accent chips and tags |
| `peachMark` | `#F58A68` | `#FF9F84` | The one warm mark: best day, today, time saved, value knob |
| `peachText` / `peachWash` | `#B9482A` / `#F58A68` 14% | `#FFB9A2` / `#F58A68` 20% | Peach chips, the "Yapnip noticed" eyebrow |
| `good` / `goodText` / `goodWash` | `#2FB57F` / `#16774F` / 13% | `#3FCB93` / `#7EE0B6` / 20% | Ready, Healthy, Inserted, Connected, quota meters |
| `warn` / `warnText` / `warnWash` | `#EBA53A` / `#95600C` / 15% | `#F2B23A` / `#FFD58A` / 20% | Fallback, model usage at 90% or more |
| `danger` / `dangerWash` | `#C4352B` / `#E5484D` 10% | `#FF8F84` / `#E5484D` 18% | Destructive buttons only (Delete…), 5.3:1 and 5.8:1 on their surfaces |

Status colours always ship with an icon and a word ("Inserted", "Healthy", "Fallback"), never colour alone.

### 2.4 Data series

| Token | Light | Dark | Meaning everywhere |
|---|---|---|---|
| `seriesWhisper` | `#6A50F0` | `#8D78FF` | Whisper, and the default single series |
| `seriesCleanup` | `#E4643F` | `#E2775A` | Cleanup, and the "waits on cleanup" story |
| `seriesOther` | `#ADA4B4` | `#716979` | Every other stage (finalize, encode, rules, guard, insert); de-emphasis grey |
| `seriesDictionary` | `#14A37A` | `#27AE7E` | Dictionary fixes |

A colour keeps one meaning across screens: Whisper is violet on Insights and in the History waterfall, Cleanup is coral in both, and every other stage is grey in both. In the order coral, violet, green the three series pass adjacent colour-vision-deficiency separation (delta E 22 or more) and 3:1 contrast against the card in both appearances. The grey is de-emphasis by design and is always named in a legend.

### 2.5 Heatmap ramp (sequential, one hue)

| Step | Light | Dark | Words that day |
|---|---|---|---|
| 0 | `#F3EEE6` | `#302A39` | None |
| 1 | `#B4A2FF` | `#5A4AB0` | 1 to 100 |
| 2 | `#9D87FF` | `#6A57D8` | 101 to 300 |
| 3 | `#7C60F4` | `#806BF5` | 301 to 600 |
| 4 | `#5A3DDF` | `#A391FF` | 601 to 1,000 |
| 5 | `#3A22B0` | `#D2C8FF` | Over 1,000 |

Light runs light to dark; dark runs dark to light, so "more" is always the step furthest from the surface. Steps 1 to 5 are monotone in lightness with visible gaps, and step 1 clears 2:1 against the card. Peach is never a ramp step; the best day is an annotation (section 9.7).

### 2.6 Diff text

| Token | Light | Dark | Style |
|---|---|---|---|
| pane fill | `#FFFEFC` | `#1E1A24` | The diff pane |
| `diffRemoved` | `#B4482A` | `#FF9F84` | 90% opacity, solid strikethrough at 80% |
| `diffAdded` | `#5B3FE2` | `#A99AFF` | Medium weight, solid underline at 55% |
| `diffDictionary` | `#0F7F5B` | `#4FD6A0` | Semibold, dotted underline |

No background washes. Each kind differs in colour and in line style, so the diff never relies on colour alone. All three are above 4.9:1 on the pane.

### 2.7 Icon tile gradients (top to bottom)

| Tile | Top | Bottom | Used for |
|---|---|---|---|
| violet | `#9C87FF` | `#6247E6` | Home, Speaking pace, Clean again, Shortcuts, Dev and AI |
| coral | `#FFBDA4` | `#F27E5B` | Insights, Streak, cleanup rows, the Settings > Notetaker pane, Started by mistake? |
| blue | `#74BCFF` | `#3A82E6` | History, Where your words go, Models, Takes today |
| mint | `#62D9A8` | `#23A574` | Dictionary, Fixes made, Groq plan, Time saved |
| amber | `#FFD27A` | `#EDA02C` | Snippets, Key up to text, the API key |
| rose | `#FF97BA` | `#E35A8D` | Styles, Words dictated, sounds |
| teal | `#74D9E6` | `#2397B4` | Scratchpad, Recents, the note rows, Delete all notes |
| indigo | `#8FA2FF` | `#4A5BDB` | Privacy, Code and terminal, Notetaker (its sidebar row, Meetings, the setup checklist, the Notetaker mark on cards), Start or stop notes |
| slate | `#B3ACBE` | `#7D748A` | Settings, General, This Mac, empty categories |

Every Library page owns one tile and uses it for its sidebar row, its hero eyebrow and its list header: Dictionary mint, Snippets amber, Styles rose, Scratchpad teal. Notetaker owns indigo for its sidebar row, its Meetings header and the mark on its cards; its hero is the plate, so its eyebrow symbol is peach. Its Settings pane item is coral.

### 2.8 Pill ink (both appearances)

The pill and the resting bar float over other apps, so they use one ink in both appearances, like the app icon.

| Token | Value | Use |
|---|---|---|
| `pillInkTop` / `pillInkBase` | `#29223F` / `#17132A` | Capsule fill, top to bottom |
| `pillStroke` | `#A897FF` at 35% (dark 45%) | Capsule edge; amber `#FFC560` at 55% on problem notices |
| `pillText` / `pillText2` | white 94% / white 66% | Labels (14.8:1), secondary labels and timers (7.9:1) |
| `pillGood` / `pillWarn` / `pillInfo` | `#5BD9A4` / `#FFC560` / `#C2B4FF` | Notice symbols: done, problem, neutral (all above 8.9:1) |
| `pillCommand` | `#8A72FA` to `#4A2FD0`, white 30% edge | Command Mode capsule; secondary text white 92% (4.8:1) |
| `pillStop` | `#FFC6B3` to `#FFAE94`, `#241B3C` square | The stop button, the one warm control in the pill |

### 2.9 Desktop wallpaper (previews only)

Previews that show the pill over a desktop use a wallpaper one step lighter than the canvas, so the ink pill still separates: light `#DCD3FF`, `#F3E9F6`, `#FFE1D4`; dark `#3A3163`, `#272038`, `#3D2934`, top-left to bottom-right, with a window of text lines on it.

## 3. Typography

SF Pro for text, SF Rounded for display figures, titles and keycaps, `.monospacedDigit()` on every number. SF Mono only for a masked API key. Every role uses the default size of a macOS text style, set as a fixed SF Pro size: on macOS the text style fonts add about 2 pt of leading per line, which the dense rows and stat tiles do not have.

| Role | Text style | Default size and weight | Use |
|---|---|---|---|
| Display XL | `.largeTitle`, scaled | 60 bold rounded | Today figure on the plate |
| Display L | `.largeTitle`, scaled | 34 to 40 bold rounded | Card hero figures (words, streak, latency) |
| Display M | `.title`, scaled | 28 to 32 bold rounded | Stat tiles, quota headroom |
| Title | `.title` | 24 bold rounded | Inline large toolbar title, greeting, empty-state headline |
| Title 2 | `.title2` | 17 bold rounded | History detail app name |
| Title 3 | `.title3` | 15 semibold to bold | Suggestion and tip headlines |
| Headline | `.headline` | 13 semibold | Card titles, row titles, table values |
| Body | `.body` | 13 regular | Recent take previews, settings rows |
| Reading | `.body` | 12.5 regular, line spacing 3.5 | Diff pane |
| Note title | `.title2`, scaled | 20 bold rounded | Note editor title |
| Note body | `.body`, scaled | 14 regular, line spacing 5 | Note editor text and its Polish diff |
| Callout | `.callout` | 12 regular, medium or semibold | Previews, descriptions, buttons |
| Subheadline | `.subheadline` | 11 regular or medium | Meta lines, legends, captions |
| Footnote | `.footnote` | 10 medium | Axis labels, tags, the smallest text |
| Eyebrow | `.footnote` | 10 semibold, uppercase, tracking 0.7 | Section labels |

Nothing is set below 10 pt.

## 4. Spacing and layout

**Scale:** 4, 8, 12, 16, 20, 24, 32. Card padding is 18 (14 to 16 for dense cards and stat tiles). Gaps between cards are 16; the Home hero row uses 12.

**Window:** default 1180 x 780, minimum 1040 x 700. Below 1100 wide the History list column narrows to 292, the Home right column to 300 and the Home hero row drops its third stat tile.

**Grid:**

- Sidebar column 244 wide including its 8 inset; content margins 28 leading, 24 trailing.
- Toolbar row: 12 top, 44 high, title block on the leading edge, controls trailing; content starts 14 below.
- Home: hero row 188 high (plate flexible, stat tiles 132 each), then Recent takes (flexible) beside a right column of 330 (Groq plan 244 high, then the tip).
- Insights: three rows (226, 226, then the rest of the window, at least 200); row 1 is three equal cards, row 2 splits flexible and 404 (290 below 1100 wide, where calendar cells drop to 25, the Fixes chip drops "of words" and the apps card drops "Share of words"). The third row grows past the window when its content needs it, and the page scrolls.
- History: list column 316, detail flexible; both fill the content height.
- Notetaker: the plate hero (188 high), or the setup card until setup is complete, above the meetings card (at least 150 high), beside a right column of 330 (300 below 1100 wide) with the Groq budget card and Up next. Search results take the whole left column. The page fills the window and the lists scroll inside their cards; the page itself scrolls only when the setup card and a 150 high list do not fit.
- Dictionary: suggestion card 156 high, then the word table (flexible) and a 292 side column.
- Settings: pane strip 68 high, then two form columns (flexible and 340 to 400; 300 to 340 below 1100 wide). Permissions is one summary card (80), a row of three permission cards (262) and a row of two info cards (144). Notetaker's right column is 400 (340 below 1100 wide), and the pane is taller than the default window, so it scrolls.
- Snippets: hero 184 high, then the snippet list full width.
- Styles: a 3 x 2 grid of style cards (192 high, 166 below 740 tall), then the rules card.
- Scratchpad: hero 196 high, then Recents (flexible) beside a 292 side column (On the resting bar 200 high, then Polish).
- Note editor: its own window, 720 x 520 by default, minimum 520 x 380; a 52 high toolbar row, then the note as one card inset 12 from the window edges, text inset 32.
- Meeting window: its own window, 760 x 680 by default, minimum 600 x 520; a 52 high toolbar row, then, inset 12 from the window edges, the title and meta line, one banner, the tabs and their card (flexible), the Ask bar and the footer. The answers sheet over the bottom of the tab card is at most 300 high and the skills menu at most 260.

**Resizing:** every page is a `ScrollView` whose cards reflow with `Grid` or `ViewThatFits`, pinned to the top. Lists show fewer rows rather than squeezing them, and a list cut by its card fades out (8.8); secondary text drops before primary text truncates. Form titles wrap rather than truncate. At the minimum window: the Snippets hero drops its import caption, Styles cards drop their app line and the rules card its footer, the Polish card drops its keys and then its sample, note rows drop their tags before the title.

## 5. Corner radii

| Token | Radius | Use |
|---|---|---|
| `window` | 16 | Window (system) |
| `plate` | 20 | Brand plate |
| `card` | 16 | Cards, stat tiles, form cards, starters |
| `sidebar` | 14 | Sidebar panel |
| `well` | 12 | Wells, diff pane, action tiles, talk card, settings pane items |
| `row` | 10 | Selected rows, sidebar selection |
| `button` | 8 | Buttons (7 when compact), icon buttons, pop-ups |
| `keycap` | 5 | Keycaps, tags |
| icon tile | 0.3 x size | Icon tiles |

All rounded rectangles use the continuous style. Chips, scope chips, meters, the search field, the pill and the resting bar are capsules.

## 6. Elevation and shadows

Values are SwiftUI `.shadow(color:radius:y:)`, in the order given.

| Level | Light | Dark | Edge |
|---|---|---|---|
| Card | umber 7.5%, r 16, y 8; then umber 7%, r 1.2, y 1 | black 42%, r 16, y 8; then black 35%, r 1.2, y 1 | `hairline` stroke, plus a 1 pt `highlight` stroke inset by 1 that fades out by 22% of the height |
| Plate | `#4A2FD0` 30%, r 22, y 12 | `#4A2FD0` 45%, r 22, y 12 | white 35% to 6% |
| Sidebar panel | umber 10%, r 12, y 5 | black 40%, r 12, y 5 | `hairline`, plus a white 90% (dark 7%) top highlight |
| Prominent button | `#4A2FD0` 32%, r 4, y 2 | 50% | white 45% inner highlight to the centre |
| Bordered control | umber 7%, r 1, y 1 | black 35% | `hairline`, `highlight` inner edge |
| Selected sidebar row | umber 9%, r 4, y 2; umber 6%, r 0.5, y 0.5 | black 35% and 30% | `selectionStroke` |
| Keycap | a solid base 1.5 pt below (`#D9CFC2`, dark `#16131B`) | same | brown 14% (dark white 8%), 0.75 pt |
| Icon tile | tile bottom colour 32%, r 2.5, y 1.5 | same | white 55% inner highlight to the centre |
| Pill and hovered bar | `#120E22` 30%, r 10, y 5; then black 22%, r 1, y 1 | `#120E22` 55%; black 45% | `pillStroke`, plus a white 14% (Command 30%) highlight to the centre |
| Resting bar | `#120E22` 25%, r 4, y 2 | 50% | `pillStroke` 0.75 pt (dark at 60%) |
| Spoken chip | `#4A2FD0` 28%, r 4, y 2 | same | white 25% |

Wells are recessed: `inset` fill with an `insetStroke`, no shadow. Under Increase Contrast, drop the ambient shadow and the inner highlight, raise strokes to brown 25% (dark white 25%) and remove the canvas glows.

## 7. Materials and vibrancy

- **Sidebar.** A `NavigationSplitView` sidebar whose panel takes the warm paper fill (`sidebarTop` to `sidebarBottom`) with its own edge and shadow, so it sits one step off the canvas like paper on paper. The floating panel shape and the traffic lights come from the system.
- **Toolbar.** The system toolbar with its scroll-edge effect; no drawn hairline.
- **Pill and resting bar.** `.ultraThinMaterial` forced to the dark scheme, under the pill ink (2.8) at 88%, so a hint of the window behind shows through while text keeps its contrast on any background. Liquid Glass is used only in the navigation layer, never for content.
- **Translucent fills on the plate** are plain white fills (14% to 16%), not glass effects.
- **Canvas glows** are two radial gradients on `canvas`: `canvasGlowWarm` from the top right to 560 pt and `canvasGlow` from the bottom left to 600 pt.
- **Reduce Transparency:** glows off and the pill draws its ink solid; everything else is already opaque.

## 8. Components

### 8.1 Icon tile

A rounded square with a tile gradient (2.7), a 1 pt white inner highlight from 55% at the top to nothing at the centre, a white SF Symbol at semibold weight with a 0.5 pt shadow, and the tile shadow (6). Sizes: 22 in the sidebar (glyph 11), 24 in card headers (glyph 12), 26 in form rows, action tiles and side cards (glyph 13), 28 on stat tiles, 32 in empty-state starters (glyph 15), 40 as the tip illustration. Use the same tile per concept everywhere (Dictionary is always mint).

### 8.2 Chips, tags and scope chips

- **Chip:** capsule, 20 high, 8 horizontal padding, 11 semibold text, optional 9 pt bold symbol. Tones: accent, peach, good, warn, neutral (ink 5.5%, dark white 7%). One coloured chip per card at most.
- **Tag:** inline row label, 16 high, corner 5, 10 medium text. "AI chat" (accent), "as spoken" (neutral), "No speech" (neutral), "Fallback" (warn with a triangle).
- **Scope chip:** a 26 high capsule above the History list (`.searchScopes` in the app): the selected scope uses the button gradient with white text, the others are `control` with an app icon or a symbol. At narrow widths the icons drop, then the last scope.

### 8.3 Keycaps and shortcut hints

- **Keycap:** a physical key: 20 high (16 compact), corner 5, a top-lit cap (white to `#F4EEE6`, dark `#413A4C` to `#332D3D`) on a solid base 1.5 pt below, SF Rounded 11 semibold. One cap per key: Control-Option-V is three caps.
- **Shortcut hint inside a button:** 10.5 medium text after the label, `text3` (white 72% on prominent buttons), for example "Copy ⌘C" and "Insert again ⌘↩".

### 8.4 Buttons and action tiles

- **Prominent:** radius 8, 28 high (26 compact), `buttonTop` to `buttonBase`, white 12 semibold label and symbol, inner highlight.
- **Bordered:** radius 8, white to `#FBF7F2` (dark `#36303F` to `#2D2835`), `hairline`, inner highlight, contact shadow.
- **Icon button:** 26 to 28, radius 7; used for overflow and narrow layouts.
- **Action tile:** a 44 high card with an icon tile, a title, a one-line subtitle and an optional shortcut hint (Clean again ⌘R, Add a word, Make snippet). At narrow widths the hint drops first, then the subtitle; the title never truncates.
- **Danger button:** the bordered button with its label in `danger` ("Delete…"); it always opens a confirmation that names what goes and what stays. Never prominent, never next to Copy.
- Destructive actions (Delete take) live in the overflow menu with Show in Finder and Export, never next to Copy.

### 8.5 Cards

| Kind | Fill | Use |
|---|---|---|
| Tactile | `cardTop` to `card`, highlight, two shadows | Almost everything |
| Warm | light `#FFF3EC` to `#F6EEFF`, dark `#2E2538` to `#2A2028`, a peach bloom top right | Tips, the "Yapnip noticed" suggestion |
| Plate | Brand plate (2.1) | The Today hero and the Notetaker hero (a recorded exception to the Today-only rule, 1.1) |
| Well | `inset` | Metric strips, players, insight captions |

**Card header:** icon tile 24, title in Headline, trailing slot for one chip, a link ("All history ›") or a quiet caption. Header height 24; content starts 10 to 16 below.

### 8.6 Sidebar

- Panel: inset 8 from the window edge, radius 14, warm paper fill, top-lit edge, soft shadow (6, 7).
- Brand row: app icon 40, "Yapnip" 15 bold, a status dot with "Ready" (green dot with a 3 pt halo).
- Rows: 34 high, icon tile 22, 13 medium label (semibold when selected), trailing badge in 11 medium `text3`, for example "4 today" and the dictionary size. Selection is a raised `selection` row with radius 10 and two shadows; it slides to the new row (11).
- The rows are buttons drawn on the raised selection, one view in the app and in renders, because a sidebar `List` would draw the system's accent capsule instead. VoiceOver reads each row as a button with its badge as the value and marks the selected one; once a click or Tab gives the rows focus, the up and down arrows move the selection and the selected row's edge turns `accent` at 60%.
- Sections: Home, Insights, History, Notetaker; eyebrow "Library": Dictionary, Snippets, Styles, Scratchpad; Settings pinned above the footer. Badges: History "4 today", Notetaker "2 transcribing" while meetings wait for their transcript, Dictionary its size (plus a suggestion count while Teach Yapnip has one, shown as "1 new · {total}"), Snippets and Scratchpad their counts, Styles none. A zero count shows no badge. While notes are taken, the Notetaker row adds the system red dot (7 pt) before its badge, and VoiceOver adds "Taking notes" to its value.
- **Talk card** (footer, `.safeAreaInset(edge: .bottom)`): a 34 pt plate square with voice bars, "Hold [⌥ right] to talk", "Release to paste"; a hairline; the microphone name and "Groq 4% used" with a 4 pt meter. It shows a warning state when a permission or the key is missing.

### 8.7 Toolbar row

`.navigationTitle` with `.toolbarTitleDisplayMode(.inlineLarge)` (Title, 24 bold rounded) and `.navigationSubtitle` (11 medium `text3`) on the leading edge; trailing toolbar items: the search field (Command-F or Command-K, `.searchable(placement: .toolbar)`), then the page's range picker or menu, then at most one prominent button. Home uses the greeting as its title ("Good afternoon, first name") and a context line as the subtitle ("Thursday, 12 March · your last take landed in Xcode 3 minutes ago").

### 8.8 List rows

- **Recent take (Home):** app icon 30; the take text first in Body (2 lines, then an ellipsis); a meta line in Subheadline `text3`: app · time · duration · words · latency, then tags. The selected row has `accentWash` at 75% with an accent stroke at 22% (dark 35%), radius 10; Copy, Insert again and Paste last apply to it from the card footer.
- **History row:** app icon 26; line 1 is the time (Callout semibold, never wraps) with tags and a trailing meta "1m 12s · 130 words · 0.94 s"; lines 2 and 3 are the preview in Callout `text2`. When tags leave too little room the duration drops first (`ViewThatFits`). Day sections: "Today 12 Mar" with "4 takes · 612 words" trailing.
- **Dictionary row:** 37 high table row: star, word (13 medium), heard-as variants as `inset` capsules (or "None"), uses (right aligned, semibold), last used, source with a coloured dot (Starter grey, Import blue, Fix in History green, Manual violet).
- Hairline separators are inset to the text column. The last visible row fades into the card (48 pt gradient) when the list continues.

### 8.9 Metric tiles

- **Stat tile (Home hero row):** a tactile card 132 wide: an icon tile 28 (with an optional peach chip such as "★ Best") on top, a 34 pt micro-viz below it, then the figure in Display M, a Headline label and a one-line caption. Micro-viz per tile: Time saved shows typing and talking minutes as two labelled bars on one scale; Streak shows the last seven days as violet dots with today ringed in peach; Takes today shows today's takes as bars by words with the first and last times, a one-word take still drawing a 3 pt stub.
- **Metric strip cell (History):** icon and label in Subheadline `text3`, value in 16 semibold rounded; cells separated by 30 pt hairlines inside a well. Pace shows "Too short" for takes under 10 s and "None" for Command Mode takes; "Key up to text" shortens to "Key up" when narrow.
- **Stat pair:** label column in `text3`, value in Subheadline semibold.

### 8.10 Meters

6 pt capsule (4 in the sidebar) on `track`, with a white 35% inner highlight on the fill. A non-zero value always draws at least a 10 pt rounded fill (never a dot). Quota meters use `good` and turn `warn` when any allowance on the model is at least 90% used. Share-of-words bars use `seriesWhisper`.

### 8.11 Controls

- **Segmented:** capsule track (brown 6%, dark white 5%), 24 high items; the selected item is a raised white capsule (dark `#3A3444`). Used for ranges ("7 days, 30 days, All time"), the diff view ("Changes, Cleaned, What you said") and dictionary filters.
- **Pane strip (Settings):** six 58 high items (General, Shortcuts, Models, Notetaker, Privacy, Permissions) with a 26 icon tile over an 11 pt label; the selected item is raised like the sidebar selection. Styles is its own Library page, not a pane.
- **Form card:** eyebrow above a tactile card of rows; each row has a 26 icon tile, a 13 medium title with an optional 11 pt description, and a trailing control (switch, pop-up, slider, keycaps). Rows are about 52 high with hairlines inset to the text.
- **Switch:** 34 x 20, on is the button gradient; **Pop-up:** 26 high, radius 7; **Slider:** 4 pt track, accent fill, 16 pt white knob.

### 8.12 Empty states

`ContentUnavailableView` with actions, in this order: an illustration on a lilac-to-peach radial glow (230 high), a Title headline, one or two sentences in Body `text2` (480 wide, centred), a prominent and a bordered button, and at the bottom an eyebrow with three starter cards (icon tile 32, Headline title, keycaps or a short detail). The same pattern serves History (first run), Snippets, Dictionary, Styles and empty search results (the illustration becomes a magnifying glass over ghost rows). Illustrations show the product: ghost take cards, the live pill and the trigger keycap. The Snippets starters are "meeting agenda", "quick follow up" and "print checklist". Each has a trailing round add button in `accentWash` that creates the snippet in one click. The Snippets illustration is a spoken-trigger chip with an arrow to a sheet of text.

### 8.13 Suggestion card ("Yapnip noticed")

A warm card at the top of Dictionary. Left: a 236 wide illustration showing what was heard (a struck word in a plate-coloured voice pill) turning into the word (a white card with the mint dictionary tile). Right: a peach eyebrow "Yapnip noticed" with a pager ("1 of 2"), a Title 3 headline, one or two sentences of evidence, a prominent "Add spelling" (or "Add word" when the term is new), a bordered "Dismiss", a "See the 3 takes" link that opens History at the newest example, and one neutral evidence chip on the right ("Cleanup fixed it 3 times"). Suggestions come from heard-as words that cleanup corrected repeatedly or that the user fixed in History. Accepting collapses the card into "Added. Applies from your next take." for 2 s; the pager moves to the next suggestion; with none left the card is not shown.

### 8.14 Tip card

A warm card: a peach "Tip" eyebrow with a page indicator, a Title 3 headline, one sentence, a 40 pt tilted icon tile with two sparkles, and a footer showing the tip in action (for a dictionary tip, a struck heard-as capsule, an arrow and the word) with a link to the page. When the card is short, the sentence and the picture drop and the headline stays.

### 8.15 Library hero card

The top of Snippets and Scratchpad, modelled on Wispr Flow's page heroes. A warm card (8.5), 18 padding: on the left a peach eyebrow with the page symbol, a Title headline that says what the page is for ("The stuff you shouldn't have to re-type", "For quick thoughts you want to come back to"), one Callout sentence in `text2`, then a prominent action and a bordered one (Add new and Import; Start new note ⌃⌥N and Open last note). On the right, 380 to 430 wide, an illustration panel (white 55%, dark white 4%, radius 16, white edge) that shows the page's object at work: trigger chips turning into text, or a checklist note with the listening pill and a Polish chip. Two sparkles, one peach and one accent. The headline wraps to two lines before the panel narrows; at the minimum window the caption beside the buttons drops.

### 8.16 Spoken chip and snippet row

- **Spoken chip:** what you say, drawn as a small voice pill on the plate: capsule 26 high (24 in rows), `plateTop` to `plateMid`, white 25% edge, 4 voice bars 11 high, 11.5 semibold white text. Used for snippet triggers in art and the heard-as illustration.
- **Snippet row (a `Table` row):** 42 high, single line. Columns: You say (200; the trigger as an `accentWash` capsule with a waveform glyph and `accentStrong` 12 semibold text), Yapnip types (flexible; the expansion in Callout `text2`, one line with a tail ellipsis, line breaks shown as a `text3` ↩, variables such as `{clipboard}` in SF Mono semibold `accentStrong`, then tags: "3 lines", "Clipboard", "Date"), Uses (52, right aligned, semibold; "None" in `text3`), Last used (96) (Today, Yesterday, the weekday within the week, then the weekday and date), and an overflow button that shows on hover and selection. Filters above the table: All, Used this week, With variables (the last seven local days, as everywhere in the Hub); sort menu "Most used".

### 8.17 Style card and rules table

- **Style card:** a tactile card per style in a 3 x 2 grid: header with the style's tile and name (and one chip: "Default" on Dev and AI, "No cleanup" on Raw); a one-line rule in Subheadline `text3`; a well with a two-line sample of what the style writes (SF Mono for Code and terminal) and a quote glyph; the apps that use it as a text line ("Messages, Discord and 4 more") over overlapping 22 pt app icons; the take count on the right ("57 takes", or "No takes yet" in `text3`). Tiles: Dev and AI violet, Code and terminal indigo, AI chat coral, Chat blue, Email amber, Raw mint.
- **Rules table (Your rules):** the user's overrides, checked before the built-in lists: app icon 26 with the app or site and its match kind ("App", "Site, in any browser"), a Style pop-up, an Insert by pop-up (Paste, Accessibility), an overflow button. Footer: "Add {app}" (the last app used) with one line on Command Mode in terminals. A card never lists an app that a rule moved elsewhere.

### 8.18 Note rows and the note editor

- **Note row (Scratchpad Recents):** a 30 x 36 paper sheet glyph tilted 3 degrees (white with a teal rule and three lines), title in Headline, tags (Polished in `accentWash` with sparkles, "4 to-dos", "Sent to Slack" in `goodWash`), the time trailing, then one line of preview in Callout `text2` and the word count in Subheadline `text3`. Selected rows use the Recent take selection (8.8). Tags drop before the title truncates.
- **Note editor window:** a normal titled window with a unified toolbar row 52 high: traffic lights; a dictation hint capsule in `accentWash` ("Hold [⌥ right] to dictate here"); then trailing the word count, an icon Copy button, a bordered "Insert into {app}" with the target app's icon (the last app before Yapnip), and the prominent Polish button. The note is one tactile card: title in Note title, a meta line ("Today at 3:12 PM · Saved on this Mac"), a hairline, the text in Note body, the insertion point in `accent`. A well at the bottom of the card states what Polish will do, in one line.
- **Polish review:** after Polish, a warm review bar 56 high sits above the note: coral tile, "Polished. Keep it?", the counts legend (9.11), Discard and a prominent "Keep polished ⌘↩". The note shows the change as an inline diff with a Changes, Polished, Original segmented control in its header, and a well at the bottom with the cost ("One cleanup call, 0.9 s and 612 tokens. Your original stays until you keep the polish."). The toolbar's Polish turns into a dimmed "Polished" until the user keeps or discards.

### 8.19 Pill

The pill uses the pill ink (2.8) in both appearances and sits 12 pt above the Dock on the active screen. Height 34, capsule, horizontal padding 14 to 16, elevation from section 6.

| State | Content |
|---|---|
| Listening | Nine level bars, 3 wide with 2.5 gaps, up to 18 high, in the white-to-peach `voiceBar` gradient; the newest level in the middle |
| Command Mode | `pillCommand` capsule: a wand, "Command" 12 semibold, the selection size ("212 characters"), seven bars |
| Hands-free (locked) | A lock glyph in `pillText2`, the bars, the elapsed time in 12 semibold monospaced digits, a peach stop button and a 12% white cancel button, both 22 round |
| Transcribing | A waveform glyph in `pillInfo` and "Transcribing" with a white-to-lilac sheen that moves left to right |
| Cleaning | Sparkles in `peach` and "Cleaning" with the same sheen |
| Notice | A symbol in `pillGood`, `pillWarn` or `pillInfo`, one line of 12 medium text, an optional Undo capsule (white 14%), and a chevron when a click opens something. Problems add the amber edge |

### 8.20 Resting bar

Off by default ("Show the Yapnip bar when idle" in Settings > General).

- **At rest:** a 40 x 8 capsule in pill ink at 78% opacity with a 14 x 2 white-to-peach line in its middle, the icon's bars in miniature, and the resting bar elevation. No timers or animation run while it rests.
- **Hovered:** it grows into a 34 high pill: a 24 pt plate disc with a white microphone, "Click to dictate" in 12 semibold, "or hold [⌥ right]" in `pillText2` with an on-plate keycap. With "Add to resting bar" on (Scratchpad), a hairline and a 22 round New note button follow. For 30 s after a cleaned insertion, an "Undo cleanup" capsule (peach 16% fill, peach 30% edge, `#FFC9B8` text) takes the place of the key hint.
- Inside Hub cards the hovered bar is shown in its compact form without the key hint, so it never overflows the preview.

### 8.21 Permission and data-flow cards

- **Permission card:** a 40 tile, a status chip (Allowed in good, Needed in warn with a triangle, Not needed neutral), the name in Title 3, why Yapnip needs it in Callout `text2`, then a well with live proof that it works (the input level as violet bars, the last text field read with its app icon, the trigger keycap last seen), and an "Open System Settings ↗" link. A summary card above says whether Yapnip has what it needs, with Check again.
- **Data-flow card (What leaves your Mac):** This Mac (slate tile) and Groq (amber tile) joined by a dashed accent line with two packets (audio, text), then five facts with round glyphs covering dictation, Polish, meeting audio and text, local call detection and what stays private. A link leads to Groq's data controls.

### 8.22 Meeting cards

Notetaker's cards (offers, consent, the end of a call and the other questions about notes) float over other apps one at a time, at the top right of the screen with the pointer, 12 pt below the menu bar and from the screen edge; the screen is chosen when the card appears. The panel is non-activating and borderless, floats at the status bar level on every Space and over full-screen apps, never becomes key or main, takes the first click, has `sharingType = .none`, and does not animate.

- **Card:** a tactile card (8.5), 360 wide, radius 16, padding 14, as tall as its content. The panel adds clear room for the shadow: 10 above, 18 at the sides, 26 below.
- **Mark:** on an offer, Call ended?, Back in {App} and a setup nudge that names an app, the call app's icon (34 in a 32 frame) with a 16 pt indigo Notetaker tile (`person.2.wave.2.fill`) at its bottom right, so the card never reads as the app's own. The others use a 32 tile: the indigo Notetaker tile for the consent card and a nudge without an app, amber `waveform` for Still taking notes?, coral `questionmark` for Started by mistake?, indigo `moon.zzz.fill` for the sleep card.
- **Text:** the title in Headline, the message in Callout `text2`. The consent card adds the consent message in a well (radius 10, padding 10 by 8) after a `quote.opening` glyph, up to 4 lines.
- **Buttons, prominent first:** the first button is the prominent one (compact), the second is bordered, and Discard is the danger button because it deletes the notes. A third action (Never offer for {App}, Undo) is a link in Subheadline semibold `accentStrong` with a 24 pt target, after the buttons when it fits, else on its own line. The prominent button always comes first, so Call ended? and Still taking notes? read Stop now, then Keep going: the first button is the one the countdown takes.
- **Countdown.** A 3 pt capsule along the bottom on `track`, filled in `accent` for the time left and grey (`text3` at 55%) while paused. Hover and dictation pause the countdown, and dictation hides the panel. VoiceOver announces visible cards, pauses offer countdowns and doubles the time on Call ended?, Back in {App} and Still taking notes?. The clock ticks every 100 ms while awake. The consent card closes 3 s after Copy message and has no bar.

| Card | Title | Message | Buttons, in order | Countdown, and what its end does |
|---|---|---|---|---|
| Offer | Take notes? | {App} is using your mic. Or, found with the mic off: You're in a call in {App} with your mic off. | **Take notes**, Not this call, Never offer for {App} | 12 s, then closes without an answer |
| Setup nudge | Yapnip can take notes in calls | Set up Notetaker once, then start notes from here. | **Set up**, Not now | 12 s, Not now |
| Consent | Notes are on | Let everyone know you're taking notes. | **Copy message** (then "Copied"), Got it, Undo (chord and voice starts) | None; closes 3 s after Copy |
| Call ended | Call ended? | Stopping notes in {n} s. For a call that began over 5 min into the notes: The call in {App} seems to be over. | **Stop now**, Keep going | 30 s, Stop now. Late calls wait for an answer |
| Call returned | Back in {App} | Same call, or a new one? | **Same call**, New note | 30 s, Same call |
| Silence | Still taking notes? | No one has spoken for {m} min. Stopping in {n} s. | **Stop now**, Keep going | 30 s, Stop now |
| Mistaken start | Started by mistake? | These notes have almost nothing in them. | **Keep**, Discard | 30 s, Keep |
| Sleep | Notes stopped when your Mac slept | {Title} is saved. Resume in the same note? Or, The call has ended. | **Resume**, Done. Done first if the call has ended | 60 s, Done |

Seconds round up. Call ended?, Back in {App} and Still taking notes? have first priority, followed by consent, offers, Started by mistake?, the sleep card and setup nudges.

### 8.23 Meeting pill

While notes run, the pill panel shows the meeting pill whenever no dictation take is on; a take shows the dictation pill (8.19) and the meeting pill comes back after it. Pill ink (2.8), a 34 high capsule, 13 leading and 14 trailing padding, the pill elevation (6).

- **Leading:** the system red dot, 8 pt with a white 30% ring; while paused, a pause glyph in `pillWarn`.
- **Timer:** the recorded time in 12 semibold monospaced digits, `pillText2` while paused; then a 1 pt white 14% divider, 14 high.
- **Meters:** two three-bar meters 12 high, unlit bars at 28%: You in dark `accent` (`#9C88FF`), Them in dark `peachMark` (`#FF9F84`), the track hues everywhere in Notetaker. With the mic muted, You's bars become `mic.slash.fill` in `pillText2`. When the call's audio arrives silent, Them's bars become `speaker.slash.fill` in `pillWarn` and the edge turns amber, as on problem notices.
- **Actions:** a click opens the meeting window. The context menu holds Pause (or Resume), Mute my mic (or Unmute my mic), a divider and Stop notes.
- **Help tag:** "Taking notes: violet is you, peach is the call. Click to open the notes", or "Yapnip can't hear the call. Click to open the notes" while the call's audio is silent.

### 8.24 Meeting window parts

- **Live status (toolbar, leading):** a 28 high capsule on the control fill: the system red dot (8 pt, white 35% ring), the recorded time in 12 semibold monospaced digits, a 1 pt hairline 14 high, then "You" in `accentStrong` and "Them" in `peachText`, each with a six-bar meter in `accent` or `peachMark`. Paused, a `warn` pause glyph and "Paused" in `warnText` take the dot's place. Only this capsule reads the live levels, so their 15 updates a second redraw nothing else.
- **Toolbar, trailing:** mic mute, Pause and Stop while recording. After Stop the leading side shows the length and the status chip, and the trailing side Copy (Copy all, Copy summary), Export and an overflow menu (Regenerate summary, Improve transcript to retry failed chunks, Show audio in Finder, Delete). Delete asks first: "Its notes, transcript, summary, answers and audio are deleted from this Mac."
- **Status chip:** Recording (`record.circle`, danger), Paused (warn), "Transcribing, 12 min left" (`waveform`, accent), Writing summary (`sparkles`, accent), Summary ready (good), "Transcript paused until 3:40 PM" (gauge, warn), Mic only (warn), Interrupted (triangle, warn), Couldn't finish (`xmark.octagon.fill`, danger). These two danger chips are the only `danger` outside destructive buttons (2.3); the Notetaker page's list keeps problems honey (10.16).
- **Banner:** the most urgent one only. A tinted strip, radius 12, at least 46 high: a 26 pt round symbol in the banner's tone, the title in Callout semibold, the detail in Subheadline `text2` (up to 2 lines), bordered compact buttons, and an × on banners that can be dismissed. The edge is the tone at 24% (dark 30%); neutral banners use `hairline`.
- **Speaker chip and lines:** each turn opens with its speaker chip (You in the accent hue, Them in peach; Them opens the rename prompt) and its time in monospaced digits. Marks sit where they fall: Dictated (`mic`, accent) "Dictated · 1:35 to 1:44", Paused, Resumed, Not recorded (warn), Call audio silent (warn), Mic muted. A failed part is a well (radius 10): "Couldn't transcribe 1:02 to 1:31." with Retry.
- **Citation chip:** the cited time, 20 high in a 24 pt target, right after the text it supports, so the source sits next to the claim. A click shows the transcript at that line, which scrolls to the centre and flashes `accentWash` for 1.6 s; its help tag is the quote the checks kept.
- **Enhanced notes:** the user's lines in `text` as typed (headings semibold), each followed by Yapnip's addition in `text2` with its citation chips; an addition whose line changed since is faded with a "Line changed" tag. "Topics you didn't note" follows under a peach eyebrow.
- **Action item:** a checkbox, the task, then owner and due chips, an "Unverified" warn tag when the quote did not check out, and the chip of the time it was said, on the same line when they fit. Items the latest summary left out stay, faded. The section header counts "2 of 4 done".
- **Ask bar:** a field on the control fill (radius 12, at least 42 high) with an accent sparkle, "Ask anything about this meeting", growing to 4 lines. After the field come the chips What did I miss? and Suggest questions and a "/" hint; as the window narrows the titled chips become icons, then the hint and the chips drop, and the field never moves.
- **Skills menu:** above the bar while the line starts with "/": a card (radius 12) up to 420 wide and 260 high of 42 high rows, each a violet tile 24, the skill's name in Headline, "/actions" in `accentStrong` and one line in Subheadline `text3`. The arrow keys move the highlight; Return or Tab picks.
- **Answers sheet:** a card over the bottom of the tab card, up to 300 high. The newest answer is open: the question or the skill's name with its slash tag, the answer in Markdown (13 regular, line spacing 3), a chip when needed ("Not covered in this meeting", neutral; "Sources could not be checked", warn), its citation chips, Copy and Insert. Earlier answers sit under a disclosure. While the answer is coming it reads "Reading the meeting…"; a failure reads "Couldn't get an answer. Try again in a moment." with Try again.


### 9.1 Rules

- Pick the form from the data's job. A single headline number is a figure, not a chart.
- A single series uses one hue and needs no legend; the title names it. Highlight one mark only when it carries the story (the "Over 90 s" latency bar in `seriesCleanup`, with a "waits on cleanup" key).
- Two or more series always have a legend, and every legend entry carries its value ("Whisper 0.35 s"). Text uses text tokens, never the series colour.
- Marks are thin: 4 pt rounded data ends anchored to the baseline, 2 pt gaps between segments, 2 pt lines, markers at least 8 pt with a 2 pt surface ring.
- Gridlines and axes are 1 pt hairlines, solid, recessive.
- Draw to true scale. A zero is a dot, a small value is a short bar; no minimum height may make a small value look like a larger one.
- Build every chart with Swift Charts, with `.accessibilityLabel` and `.accessibilityValue` per mark or an `AXChartDescriptorRepresentable`, and a hover tooltip per mark.

### 9.2 Words by hour (the plate)

The icon's voice bars carry today's words per hour, 9 AM to 6 PM: 11 pt capsules in the `voiceBar` gradient, heights to true scale up to 92 pt, a 5 pt white 28% dot for an hour with no words, the peak value labelled above its bar, and hour labels every third bar. Title "Words by hour" top right in `#D6CCFF`.

### 9.3 Speed gauge

A 180 degree arc, 12 pt line, `track` behind a gradient from `accent` to `peachMark` ending at the value, with a white-ringed peach knob. Minor ticks every 10 wpm and major ticks every 40 sit outside the arc. One reference marker, "Typing 40", is a notch across the track with its label outside the arc. The figure sits inside the arc; the only coloured element under it is a peach chip stating the ratio and its basis ("3.1× typing at 40 wpm"). No unsourced percentile claims and no talking-speed marker, because the pace includes pauses. Build as a custom `GaugeStyle` with real `Text` labels.

### 9.4 Bars (latency by take length)

`BarMark` per bucket (Under 15 s, 15 to 40 s, 40 to 90 s, Over 90 s), 26 wide, top corners 4, exact values above each bar, bucket labels below a hairline baseline. Bars are `seriesWhisper` at 72% (dark 80%) except the bucket that tells the story.

### 9.5 Segmented stage bar

One whole split into parts: 26 high, 4 pt corners per part, 2 pt gaps, no text inside; the legend below lists every part with its value. Stages: Whisper, Cleanup, Other.

### 9.6 Waterfall (History detail)

`BarMark(xStart:xEnd:y:)` with one row per stage in pipeline order (Finalize, Encode, Whisper, Rules, Cleanup, Guard, Insert), positioned from key up. Rows 13 high with 2 pt gaps; a 58 pt label column on the left and a right-aligned 58 pt millisecond column (Whisper and Cleanup in `text`, the rest in `text2`); quarter gridlines drawn once across all rows. Notes: Whisper "last of 3 chunks", Cleanup "qwen3 · 850 → 150 tokens". A note sits inside its bar when it fits, otherwise after it, otherwise before it; it never overlaps the millisecond column. Notes inside a bar are semibold: white on light-mode Whisper (5.2:1), `ink` on Cleanup and on dark-mode Whisper, where white would fall near 3.4:1. A skipped stage shows "skipped" in the column and its reason in the plot ("short and clean"). A 0 ms stage draws no bar.

### 9.7 Calendar heatmap (streak)

While history is shorter than five weeks, show a calendar of the weeks since day one (rows are weeks starting Monday, columns are weekdays) with 29 pt cells, radius 7 and the day number inside each cell (white on dark steps, ink on light steps). From five weeks on, switch to a 13-week contribution grid with the same ramp. Days before day one are near-empty fills with faded numbers, days still to come are outlined. Today has a 1.5 pt `text` ring; the best day has a small peach star badge; day one is named in the header ("Day one, 3 Mar"). Legend: "★ Best day" on the left, "Less" five steps "More" on the right, pinned to the card bottom.

In the 13-week grid, day one is ringed in peach, with a "Day one" pin over the empty days before it when there is room; weeks before the window are padded as days before day one. The star marks the best day of the chosen range, so it always agrees with the "Best day" figure.

### 9.8 Sparkline

One series, 2 pt line in `accent`, an 18% to 0% wash under it, the latest point as an 8 pt dot with a 2 pt card ring, and a footnote naming the span ("Daily median, last 14 days").

### 9.9 Proportion bar (Fixes made)

A thin 8 pt segmented capsule bar with 2 pt gaps, in the order fillers removed (`seriesCleanup`), restarts and rewording (`seriesWhisper`), dictionary fixes (`seriesDictionary`). A part of one still draws a 3 pt sliver, sized honestly against the rest. Rows below repeat each part with its count, and a neutral chip states the cut as a share of spoken words.

### 9.10 Illustrations as data

The paper fan on Words dictated draws one sheet per college essay (650 words), with the last sheet faded when partial. Illustrations always encode a real count; decoration that carries no data stays in empty states, tips and the suggestion card.

### 9.11 Inline diff outside History

The Polish review and the Polish card sample use the History diff (2.6) unchanged, at the Note body size: removed words struck in `diffRemoved`, added words medium and underlined in `diffAdded`, no washes. The counts legend shows a style sample before each count ("abc 22 removed", "abc 9 added").

## 10. Screens

### 10.1 Home

Greeting toolbar row and search. The hero row: the plate ("TODAY", the day's words in Display XL, "words dictated", talking time, a delta chip against the 7-day average, and words by hour) and three stat tiles (Time saved, Streak, Takes today). Below: Recent takes (today's takes newest first, the first one selected, footer actions Copy ⌘C, Insert again ⌘↩ and Paste last anywhere ⌃⌥V), the Groq card (headroom and the tightest allowance for Whisper Turbo, Whisper v3 and Qwen cleanup), and the tip card.

### 10.2 Insights

Range picker in the toolbar (7 days, 30 days, All time; the system segmented control in the app) beside an export button (the range's timings and counts as CSV, never text); the subtitle counts takes ("{count} takes since {date}"). Row 1: Speaking pace (gauge with the typing marker; the latest 20 takes' pace in its help tag), Words dictated (a paper stack, one sheet per college essay, a round number of essays per sheet past 12, and a peach time-saved chip), Fixes made (fillers removed, restarts and rewording, dictionary fixes; the parts add up to the words fixed; snippet uses as a fourth row outside the bar). Row 2: Streak (figure, stats and the calendar, a 13-week grid from five weeks), Where your words go (one row per kind of app with the busiest app's icon, its apps with browser sites by host, take count, share bar and word count; up to three kinds get rows, more fold into an "Also" line; unused messages, email and docs collapse into one muted line). Row 3: Key up to text (sparkline of the last 14 days with takes, and the median), By take length (bars), Where a typical take spends it (stage bar, legend, and a one-line insight in a well, "Long takes wait on cleanup to finish after you let go", with a link to clean long takes while you speak when that is off). Before the first take the page shows the shared empty state.

### 10.3 History

Toolbar: search ("Search words, apps or dates") and a Filter menu (status, app, style). List column: scope chips (All, each app, AI chat), then takes sectioned by day. Detail, top to bottom: header (app icon, app name, status chip, "Today at 2:40 PM · held right ⌥", Copy ⌘C, Insert again ⌘↩); take facts well (Audio, Words, Pace, Key up to text, then the player with time, waveform, length and a 1×, 1.5×, 2× speed control); the diff pane (segmented view picker and counts legend in its header, the whole take below, paragraphs kept, scrolling with a fade and a scroll indicator when long); stage timings (waterfall with total); action tiles (Clean again ⌘R, Correct a word, Retry from audio; on narrow windows all three drop to icon and title); an overflow menu beside Copy holds Copy what you said, Clean again in another style, Retry with another model, Show audio in Finder, What was sent to Groq and Delete take. Arrow keys move the selection; ⌘↩ inserts again, ⌘C copies, ⌘R cleans again; the same actions are in the row context menu, the Edit menu and accessibility actions.

### 10.4 Dictionary

Toolbar: "120 words · 9 heard-as spellings", search, Import menu, More menu (export, dismissed suggestions, show the file), prominent "Add word". The "Yapnip noticed" Teach Yapnip card (8.13), then the word table (heard-as variants as `inset` capsules) (filters: All, Starred, Heard-as, Added this week; sort menu) and a side column: "How Yapnip uses them" (Whisper prompt with a characters-used meter, heard-as spellings, cleanup glossary) and "Bring your words" (Wispr Flow, CSV file, text file, each a row with a chevron). Below 1100 wide the side column is 264, the Source column drops, the last filter reads "This week" and the sort menu becomes an icon; short side cards drop their captions first.

### 10.5 Settings

Pane strip: General, Shortcuts, Models, Notetaker, Privacy, Permissions (Styles is a Library page, 10.9). The toolbar subtitle says what the pane holds. **General:** Startup (Launch at login, Pause Yapnip), Sounds (cues switch, volume slider with Play), Recording (Microphone pop-up, Longest take, Start the mic after the minimum hold), The pill and the bar (a live preview of the listening pill, the cleaning pill and the idle bar over a tiny desktop; show the pill while dictating; show the Yapnip bar when idle; hide both for a while), Insights (typing speed). **Models:** Groq API key (masked key, "In your Keychain, sent only to Groq", Connected chip), Speech (two selectable model cards, upload format), Cleanup (AI cleanup, Clean long takes while you speak with a "New" tag, press enter), usage by model (requests left and audio or token totals), Free plan limits (a table of requests and tokens with A minute and A day columns, the audio limit as a caption, Edit limits). Shortcuts, Privacy and Permissions are 10.12 to 10.14; Notetaker is 10.18.

### 10.6 History, first run

The empty-state pattern (8.12): ghost take cards, the listening pill and a held "⌥ right" keycap; "Your takes will land here"; "Try a practice take" and "Change the trigger key"; starters "Hold to talk", "Go hands-free", "Paste the last take". The History badge disappears and the talk card reads "Groq 0% used".

### 10.7 Snippets

Toolbar: "Snippets", "9 snippets · used 41 times this month", search. The Library hero (8.15): "The stuff you shouldn't have to re-type", "Say a short trigger and Yapnip types the whole thing, word for word.", Add new and an Import menu (Wispr Flow, CSV file, JSON file; every import goes through a review sheet) with the caption "Wispr Flow, CSV or JSON"; the panel shows three trigger to expansion pairs and the variables `{date}`, `{time}`, `{clipboard}`. Below, the snippet table full width (8.16) with "Your snippets", filters and sort. Double-clicking a row, Return, or Edit… in its menu opens the editor sheet: what you say, what Yapnip types (multi-line, 4,000 characters), the fill-in menu ({date}, {time}, {clipboard}), the everyday-word warning, and Try it, a live preview from the rules pass of what lands when the trigger is said on its own or inside a sentence. The hero can be closed (a close button on hover, its context menu, or More in the toolbar); Add new and Import then sit in the toolbar beside More (Export as JSON, Show snippets.json in Finder). A CSV or JSON file dropped on the page opens the import review.

### 10.8 Snippets, empty

The empty-state pattern (8.12): a spoken "print checklist" chip with an arrow to a sheet of text; "The stuff you shouldn't have to re-type"; "Add new snippet" and "Import from Wispr Flow"; eyebrow "Try a sample snippet" and three starters with add buttons. The sidebar shows no Snippets badge.

### 10.9 Styles

Toolbar: "Styles", "How cleanup writes in each app · 3 rules of your own", search ("Search apps and sites"), prominent "Add a rule". Six style cards (8.17), then Your rules.

### 10.10 Scratchpad

Toolbar: "Scratchpad", "6 notes · saved on this Mac", search. The Library hero: "For quick thoughts you want to come back to", "Brain dumps, to-do lists, a message to polish before you send it. Dictate into a note like anywhere else.", Start new note ⌃⌥N and Open last note; the panel shows a checklist note, the listening pill and a Polish chip. Below: Recents (8.18), newest first, beside two side cards: On the resting bar (the switch for "Add to resting bar", the hovered bar with its New note button over a desktop sliver, and "Or press ⌃⌥N anywhere" with Change, which records new keys), and Polish (what it does, a one-line diff sample, "About 1 s and 600 tokens a polish", the ⇧⌘P and ⌘↩ keys).

### 10.11 Note editor and Polish review

The note editor window and the review state (8.18). Dictation into the note uses the normal trigger and lands at the insertion point like any app, with the window's own style (Dev and AI). Copy copies the whole note; Insert into names the last app before Yapnip and pastes there; Polish runs one cleanup call with the polish prompt and never replaces the note until the user keeps it.

### 10.12 Settings, Shortcuts

Talk: Trigger key pop-up, Minimum hold slider (150 to 300 ms) with its value, Double-tap for hands-free (keycaps ⌥ ⌥ and a switch), Command Mode (⇧ ⌥ and a switch); footer on the double-tap window. Anywhere: Paste last take ⌃⌥V, Copy last take ⌃⌥C, Undo cleanup ⌃⌥Z, New Scratchpad note ⌃⌥N, and Start or stop notes ⌃⌥M (indigo Notetaker tile, "Takes notes in the call you're on"), each with keycaps a click records again and a switch; footer "These work in every app, even with the Hub closed." In the Hub: a reference grid of keycaps (⌘1 Home, ⌘2 Insights, ⌘3 History, ⌘4 Notetaker, ⌘F, ⌘,, ⌘W, ⌘↩) and the line "⌘5 to ⌘8 open Dictionary, Snippets, Styles and Scratchpad; ⌘K searches too." Try it here: a practice field with a focus ring and the last attempt ("Hold, 1.4 s", "Pasted 9 words", latency).

### 10.13 Settings, Privacy

What Yapnip keeps: audio and text retention pop-ups, Suggest spellings from my history; footer "Counts and timings stay when text goes, so Insights keep working." Never dictate into: the denylisted apps with their icons, a line for the ones not installed, Add app; footer on password fields. What leaves your Mac: the data-flow card (8.21). Delete: Delete all history and Delete all notes as danger buttons; footer "Your dictionary and snippets always stay."

### 10.14 Settings, Permissions

The summary card, three permission cards (Microphone, Accessibility, Input Monitoring) with live proofs, then Secure input (state now, last holder today) and the Groq key in the Keychain (when it was read). A missing permission turns its chip to "Needed", its proof well to the steps, and the sidebar talk card to its warning state.

### 10.15 Pill and resting bar

Every pill state (8.19) and the resting bar at rest, hovered, and hovered after a cleaned take (8.20), shown over the desktop wallpaper (2.9) in both appearances; the pill itself looks the same in both.

### 10.16 Notetaker

Toolbar: "Meeting notes", "Notes from your calls, saved on this Mac.", search ("Search meetings").

- **Hero (the plate, 1.1 and 8.5):** at rest, the eyebrow "NOTETAKER" after a peach `person.2.wave.2.fill`, the headline "Take notes in any call" in 26 bold rounded white, "Transcribe both sides of the call. Groq uses the text to write your summary." in Callout at white 74%, and the You and Them bars as dots. Below: Start notes (the filled plate button: white 96% with `#3A22B8` text, 28 high) and "or press" with the chord's keycaps on the plate. Top right, the plate switch "Offer when a call starts" (peach when on, 32 x 19), shown while notes can start. Until setup is complete the setup card (10.17) takes the hero's place.
- **Hero while notes run:** the system red dot (8 pt, white 55% ring; a pause glyph while paused), "RECORDING" or "PAUSED" and the recorded time; the meeting's title as the headline; "Zoom · started 2:00 PM" (or "Started 2:00 PM"); You and Them as voice bars, You white to lilac and Them white to peach, 48 columns of 4 pt bars with 3 pt gaps in two 26 high rows, dots for silence, the whole at 45% while paused; then Stop (filled, a red stop glyph) and Open notes (the outline plate button: white 14% fill, white 24% edge).
- **Meetings card (indigo header "Meetings"):** pinned day headers ("Today {date}", "2 meetings · 1 h 22 min" trailing), newest first. A row is at least 52 high: the call app's icon (30), or the plate `waveform` tile for notes without an app; the title; "2:00 PM · 52 min" (the start time alone while recording); the status tag and "4 action items". Hover swaps the time for Open, Copy as Markdown and an overflow menu with Stop notes for a live meeting or Delete for a stopped meeting. Status tags: Recording with the system red dot (6 pt), Paused (neutral), Transcribing and Writing summary (accent), Summary ready (good), Transcript paused (`hourglass`), Mic only, Interrupted and Couldn't finish (warn). Problems are honey, never red: red is the recording dot.
- **Groq budget for meetings (mint).** Four rows show Whisper Turbo, Whisper v3, GPT-OSS 20B and GPT-OSS 120B separately. Each meter shows daily requests, with a warning at 90% of any allowance. Usage text gives audio minutes this hour and today or tokens today. The waiting state shows when a transcript can resume. The speech status link opens Settings > Notetaker.
- **Up next:** the calendar card; hidden while the calendar is unavailable, which is the case in this version.
- **Search:** results take the left column, a summary line on top ("5 matches in 2 meetings", "Searching", "No matches"), each hit with its source (Title, My thoughts, Summary, "Transcript · 12:31"). No results: "No meetings match “gallery”" with "Search looks at titles, My thoughts, summaries and transcripts."
- **Undo bar:** after a delete, a 36 high pill (pill ink, 2.8) at the bottom of the window, 14 above the edge: "Deleted “Gallery planning”" and a 22 high Undo capsule in white 14% (⌘Z). It slides up and fades in.
- **Reveal:** opening a meeting from elsewhere scrolls the list to its row and flashes the row `accentWash` for 1.2 s.

### 10.17 Notetaker, setup and empty

- **Setup card** (in the hero's place until setup is complete; indigo `checklist` tile, "Complete setup to start notes", "2 of 4 done" trailing). Four rows, each with a 24 pt step badge: the number, filled in the accent for the next step; a check on `good` when done; "!" on `warn` after a refusal; an ellipsis in an accent ring while checking. Rows: System audio "Capture what others say", Microphone "Capture what you say", the consent checkbox "I'll tell people when I take notes" with "Recording laws differ by place. In many places everyone on the call has to agree.", and Test both sides "Plays a short sound and listens for your voice". The next step's button is the prominent one; the test waits for both permissions. After a refusal the help line spans the row: "In System Settings, open Privacy & Security > Screen & System Audio Recording, and under System Audio Recording Only, turn on Yapnip. The setting may mention your screen; Yapnip records only sound." While the test runs, You and Them meters of 20 segments (5 x 10, You `accent`, Them `peachMark`); then one line per side ("Them: working", "You: blocked. <reason>"). Footer: "When Apple Speech is off, unavailable or fails, meeting audio goes to Groq. Groq uses text for notes and summaries. You can enable Zero Data Retention in the Groq console." with a "What leaves your Mac" link to Groq’s data controls.
- **Empty:** in the meetings card, "Your meeting notes will show up here." and "Start notes in any call, or let Yapnip offer when a call starts." with a bordered Start notes (the chord is already in the hero); before setup, "Finish setup above, then start notes in any call." and no button. Meetings that exist stay listed while setup is incomplete, for example after a permission is turned off.

### 10.18 Settings, Notetaker

Subtitle "Meeting notes: the shortcut, call offers, consent and what Notetaker keeps". Left column: **Starting notes** (Meeting shortcut ⌃⌥M with its switch, "Starts and stops notes in any app"; Offer to take notes when a call starts, "A card offers notes when a call app starts using your mic", or "Offers start once setup on the Notetaker page is complete"; Never offer for these apps, "None yet. Pick Never offer for an app on its offer card"), **Consent** (Remind me every time, "Shows the message to copy each time notes start" or "A short reminder shows in the meeting window instead"; Consent message, whose Edit… opens a sheet, at most 280 characters, "Copied when notes start, so you can paste it into the call's chat.", Restore default; Footer on copies and exports, "Ends them with “Notes taken with Yapnip”"; footer: the recording-laws line), **While notes run** (Prefer on-device transcription, on by default, with Download if the English speech model is missing and Try again after failure, Transcript timing: While you talk or After the meeting; Stop notes after, "Asks first. Keep going adds an hour"; Stop after silence, "Asks first when nobody has spoken for this long"). Right column: **Recording** (System Audio Recording with an Allowed chip, or Turn on, or Open System Settings after a refusal; Test both sides, Run test or Test again, "Both sides heard on Monday"; Meeting microphone pop-up), **Groq** (the four models as on the Notetaker page; a "Groq's data controls" link), **What Notetaker keeps** (Meeting audio: Until transcribed, 7 days, 30 days, Forever, with its size on this Mac; Meeting notes and transcripts: 30 days, 90 days, 1 year, Forever; Delete all meetings as a danger button, which confirms "Delete every meeting, with its notes, transcript and audio?" with "A meeting being recorded is kept. This cannot be undone."; footer "Audio waiting for its transcript is always kept."). Row tiles, in pane order: violet, coral, slate, amber, amber, slate, mint, blue, blue, slate, mint, mint, coral, mint, blue, violet, rose. On narrow windows the microphone pop-up and the Open System Settings link go under their row text.

### 10.19 Meeting window

The toolbar row (8.24), the title and meta line, one banner, the tabs (a segmented control: My thoughts with `pencil.line`, Transcript with `text.bubble`, Summary with `sparkles`) over one tactile card, the Ask bar, and the footer "Saved on this Mac · Audio kept 7 days · Yapnip can make mistakes." (the audio part follows the setting: "Audio deleted", "Audio deleted once transcribed", "Audio kept until you delete it"). My thoughts is the first tab while recording and Summary after Stop. Closing the window never stops the notes.

- **My thoughts:** the app's own editor, a plain text view that dictation pastes into like any app, with the placeholder "Jot rough notes. Yapnip fills them in from the transcript after the call."; it stays in place, hidden, on the other tabs so its cursor and undo survive. An Enhanced switch shows the enhanced notes (8.24) with "Your notes stay as you wrote them. Yapnip's additions are in grey, each with the time it comes from."; "Filling in your notes" while additions are written.
- **Transcript:** a search field and the hidden lines disclosure ("2 echo lines hidden", "Showing 2 hidden lines") in a 48 high row over the turns (8.24). "Transcript 30 s behind" while recording (minutes from 90 s). The list follows new lines until the user scrolls up; "Jump to now" brings it back. A line's menu: Copy, Play from here (while the audio is kept), Rename, Delete line ("This erases the saved transcript text. The recording and existing copies, summaries and answers can still contain it."). Renaming Them says "Every line from the other side of the call gets this name, here and in what Yapnip writes."
- **Summary:** before it exists, Summarize now with "Yapnip writes it when you stop. Summarize now reads what is transcribed so far." (or, after Stop with the transcript still coming, "It waits for the rest of the transcript. Summarize now uses the lines transcribed so far."); while it is written, "Writing the summary" over its steps with "Keep writing in My thoughts meanwhile; your notes go into the summary."; a failure offers Try again. Ready: TL;DR, Topics, Decisions, Action items (8.24), Open questions; "Update summary" with "Your notes or the transcript changed after this summary was written."; Edit as Markdown, "Markdown. Action items stay a checklist under the summary."
- **Banners** (one at a time, 8.24):

| Banner | Symbol, tone | Title | Detail | Buttons |
|---|---|---|---|---|
| Missing audio files | `externaldrive.badge.exclamationmark`, danger | Meeting files are missing | Yapnip can’t save new audio to this meeting. | None |
| Write failure | `externaldrive.badge.exclamationmark`, danger | Yapnip can’t save meeting audio | Shows how much audio could not be saved, when known, and asks the user to check free space. | None |
| Sync failed | `externaldrive.badge.exclamationmark`, danger | Audio may not be safely saved | Yapnip couldn’t confirm that the audio reached your disk. Remains available after Stop. | None |
| Final length failed | `externaldrive.badge.exclamationmark`, danger | The audio files couldn’t be finished | The end of this recording may be incomplete. Remains available after Stop. | None |
| Microphone | `mic.slash.fill`, warn | Yapnip can’t hear your microphone | Reports missing permission, a disconnected or stopped input, or a silent mic. | Turn on or Recording settings |
| Low disk | `externaldrive.badge.exclamationmark`, warn | Disk space is low | Estimates the recording time that still fits. | None |
| Audio missed or restored | `waveform.slash` or `externaldrive.badge.exclamationmark`, warn | Some meeting audio was missed or Meeting files were restored | Gaps are marked in the transcript. Restored files can save new audio. | Dismissable |
| Call audio silent | `speaker.slash`, warn | Yapnip can't hear the call | Other apps are playing sound, but the call's audio arrives silent. Your mic is still recorded. | Fix; dismissable |
| Consent | `megaphone.fill`, peach | Let everyone know you're taking notes. | The consent message | Copy message, Got it |
| Groq key | `key.fill`, warn | The transcript needs a working Groq key | Recording continues. Add or check the key in Settings, and the transcript catches up. | Open Settings |
| Quota pause | `gauge`, warn | Transcript paused: Groq's hourly speech limit (or daily) | Recording continues, and the rest will be transcribed by about 3:40 PM. (Or: the transcript resumes when the limit resets at 1:00 AM; or catches up once the limit allows.) | None |
| Offline | `wifi.slash`, neutral | Offline | Recording continues, and the transcript catches up when you're back online. | Retry now |
| Length limit | `timer`, warn | Notes stop in 5 min. (or "in less than a minute") | The meeting reached the length limit set in Settings. Keep going adds an hour. | Keep going; dismissable |
| Mic only | `mic.fill`, warn | You're recording your mic only | Turn on System Audio Recording so the notes include the other side. | Turn on; dismissable |
| Recovered | `checkmark.circle.fill`, good | Recovered after Yapnip quit or the Mac slept | Everything recorded before then is kept. | Dismissable |
| On-device quality (reserved for a future second pass) | `laptopcomputer`, neutral | Part of the transcript is on-device quality | Groq can transcribe those parts again for a cleaner transcript. | Improve transcript; dismissable |
| Speakers | `headphones`, neutral | Using speakers? Headphones give a cleaner transcript. | None | Dismissable |

### 10.20 Meeting pill and cards

The meeting pill (8.23) taking notes, paused, with the mic muted, and with the call's audio silent, over the desktop wallpaper (2.9) beside a call window; and each card (8.22) at its 360 width in both appearances.

## 11. Motion

| Moment | Animation |
|---|---|
| Hover on rows, tiles, buttons | 0.15 s ease out; tiles lift 1 pt and the contact shadow doubles |
| Selection change (sidebar, list, segmented, scopes) | spring, response 0.3, damping 0.85; the selection background moves with `matchedGeometryEffect` |
| Page change | 0.2 s cross-fade; cards rise 6 pt into place, staggered 30 ms |
| Figures on first appearance | count up over 0.6 s with `.contentTransition(.numericText())`; later updates use the numeric transition only |
| Charts on first appearance | bars and arcs grow from the baseline over 0.5 s, ease out; voice bars rise one after another |
| New take arriving | the row slides in at the top of Today, the plate figure ticks up, the hour bar grows, the sidebar badge bumps |
| Suggestion accepted | the card collapses (0.3 s) while the word row flashes `accentWash` once |
| Pill appears and changes state | spring, response 0.25, damping 0.9, width animates between states; the level bars follow the input at 0.09 s ease out |
| Transcribing and Cleaning | the label sheen sweeps left to right every 1.2 s; the symbol uses `.variableColor` (waveform) or `.pulse` (sparkles) |
| Resting bar hover | expands within 120 ms of entering, spring about 0.18 s; collapses 250 ms after the pointer leaves the expanded frame plus 4 pt |
| Polish | the toolbar button shows a spinner in place of its symbol; the review bar slides down 8 pt and fades in (0.25 s); Keep cross-fades the diff into the polished text |
| Snippet or note added | the new row slides in at the top and flashes `accentWash` once; the sidebar badge bumps |
| Meeting levels | the live levels arrive about 15 times a second; the meeting window's lit bars follow at 0.09 s ease out, and the plate's bars shift in one column per tick |
| Meeting card | appears and leaves without animation; the countdown bar empties in 100 ms steps |
| Citation jump | the transcript scrolls the cited line to the centre (0.3 s ease out) and flashes it `accentWash` for 1.6 s |
| Meeting reveal | the Notetaker list scrolls the row to the centre (0.3 s ease out) and flashes it `accentWash` for 1.2 s |
| Jump to now | the button fades in and out over 0.2 s; a click scrolls to the newest line over 0.25 s, ease out |
| Meeting deleted | the Undo bar slides up and fades in over 0.25 s, ease out |

Reduce Motion: cross-fades only, no count-ups, no growth, no stagger, no sheen; the resting bar swaps between its forms without the spring.

## 12. Accessibility

- **Contrast:** `text3` is 5.8:1 on light cards and 5.4:1 on dark cards (at least 4.8:1 on every surface it sits on, including wells and the sidebar); `text2` is above 7:1. Diff colours are above 4.9:1 on their pane.
- **Not colour alone:** diff kinds differ in line style and weight; statuses carry icons and words; the "waits on cleanup" bar has a legend key; every chart has values in text.
- **VoiceOver:** each take row reads "Xcode, 2:40 PM, 130 words, 0.94 seconds, inserted", followed by the text. Charts expose `AXChartDescriptor`s; the gauge reads "124 words per minute, 3.1 times typing at 40". Icon-only buttons have labels and help tags.
- **Keyboard:** Command-F focuses search on every page; arrow keys move list selections; every action has a shortcut or a menu item; focus rings use the system accent.
- **Text size:** all text uses text styles (3), so the macOS text-size setting and the sidebar icon size setting apply.
- **Reduce Transparency, Increase Contrast, Reduce Motion:** see 6, 7 and 11.
- **Targets:** clickable areas are at least 24 x 24 pt, including chevrons and stars. The pill's stop and cancel buttons are 22 pt drawn inside a 28 pt hit area.
- **Pill and resting bar:** the pill reads its state ("Listening", "Command Mode, 212 characters selected", "Recording hands-free, 1 minute 24 seconds") and its buttons have labels ("Stop and insert", "Cancel", "Undo"). The resting bar is "Yapnip. Click to dictate hands-free" with the action "Start dictating", plus "New note" and "Undo cleanup" when shown. Neither takes focus.
- **Snippets and notes:** a snippet row reads "print checklist, types: Check the size and margins…, used 9 times, today"; variables read as their names ("clipboard"). A note row reads its title, time, word count and tags. In the Polish review, removed and added words carry accessibility attributes so VoiceOver says "removed" and "added", and Keep and Discard are the first two controls in focus order.
- **Danger:** destructive buttons say what they delete in their accessibility label ("Delete all history, {count} takes", "Delete all meetings, {count} meetings").
- **Notetaker:** the meeting pill reads "Taking notes, 12 minutes, 31 seconds", adding "your mic is muted" and "the call's audio is silent" when they apply, and "Notes paused" while paused; the window's live status reads "Recording, 12 minutes, 31 seconds, your mic is muted". The sidebar row's value is "Taking notes, 2 transcribing". A card's countdown reads "Closes in 9 seconds" or "Countdown paused", and the consent message reads "Message:" before the text. A citation chip reads "Transcript at 12:31". The hero's chord reads as a shortcut ("Shortcut: Control Option M"). The track hues always come with the words You and Them.

## 13. Data rules behind the figures

| Figure | Definition |
|---|---|
| Today | Takes and words on the local calendar day; takes count inserted, copied and no-speech takes, as History does |
| 7-day average | Mean words per day over the previous seven local days, today excluded |
| Time saved | Words at 40 words per minute of typing, minus the minutes spoken |
| Pace | Words spoken divided by voiced minutes (pauses trimmed); "Too short" under 10 s of audio; none for Command Mode takes, and a take whose text is gone uses its stored spoken words |
| Streak | Consecutive local days with at least one take, ending today |
| Groq headroom | 1 minus the highest share used across dictation models, counting daily requests, hourly and daily Whisper audio and daily Qwen tokens. Requests left reflect both local counts and Groq's headers |
| Requests left | Smaller of the local daily allowance left and Groq's estimate for that model, allowing for pending requests. The footer gives the local reset time for the UTC ledger |
| Words fixed | Fillers, plus restarts and rewording (words corrected minus fillers minus dictionary fixes), plus dictionary fixes (dictionary uses of the measured dictation takes only; the Dictionary page's total counts every delivered take); the chip is their sum over spoken words |
| Words cut | Word diff of the raw transcript against the final text; fillers are um, uh, filler like, you know, I mean, kind of, sort of, basically, actually and literally |
| Share of words cut | Words cut divided by words spoken |
| Dictionary fixes | Heard-as replacements applied |
| Latency | Key up to text inserted; buckets by audio length |
| College essay, book page | 650 and 275 words |
| Snippets used this month | Expansions inserted since the first of the local month |
| Style take count | Takes resolved to that style, all time; a rule counts toward its target style |
| Note words | Words in the note now; a polish shows the counts of its own diff |
| Polish cost | Latency and total tokens of that one cleanup call |
| Recorded time | Time spent recording, pauses left out; the meeting timer, the length limit and the silence rule all use it |
| Meeting length | Recorded time at Stop; a day header adds up its meetings ("2 meetings · 1 h 22 min") |
| Whisper Turbo, Whisper v3 | Each model's requests left and billed minutes across dictation and cloud meeting chunks, up to 30 min in the rolling hour and 120 min per day on the free plan |
| GPT-OSS 20B, GPT-OSS 120B | Requests left and tokens used by notes, summaries and Ask against each model's own daily allowance of 100 requests and 200K tokens |
| Action items done | Checked items of the current summary ("2 of 4 done"); items the latest summary left out do not count |

Every screen shows the same take count (inserted plus no-speech takes) and the same word totals.

## 14. Copy

- Sentence case for every label, title and button.
- Units in words: "1 word", "130 words", "9.8K of 200K", "1m 12s", "0.94 s", "28 requests left".
- Dates: "Today", "Yesterday", then "Saturday 7 Mar"; times from the system locale.
- Keys as glyphs in keycaps: ⌥ right, ⌘F, ⌃⌥V.
- Captions state a fact and its consequence in one line. Claims always name their basis.
- Page heroes say what the page is for, in the user's terms ("The stuff you shouldn't have to re-type"), and their actions are verbs: "Add new", "Start new note", "Import".
- Style names are written out: "Dev and AI", "Code and terminal", "AI chat", "Chat", "Email", "Raw".
- Spoken triggers are shown in lower case as said; expansions are shown as typed.
- Notetaker names the two sides "You" and "Them" until the user renames Them; You is violet and Them peach on every surface (pill, meters, chips, bars).
- In Notetaker, red is the recording dot. Problems are honey with a symbol and words, in the list, banners and setup; the meeting window's Recording and Couldn't finish chips are the exceptions (8.24).
- Meeting times are meeting time, not clock time: "0:48", "12:31", "1:02:05". A transcript that lags reads "Transcript 30 s behind".
- Cards and banners say what happens next and when ("Stopping notes in 12 s.", "Recording continues, and the transcript catches up when you're back online."). Consent copy asks the user to tell people; it never claims that recording is allowed.
