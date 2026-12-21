# Utter brand assets

The Utter mark is the **Waveform U**: seven rounded voice bars cut by one bowl. The silhouette is a single bold U (for Utter), and the bar tops read as a spoken waveform: tall, mirrored arms and quieter speech in the bowl. It sits on a deep ultraviolet plate, white at the crown and warming to peach in the bowl.

The SVG files in this folder are the sources. Every PNG and the `.icns` are generated from them by `scripts/make-icons.sh`; never edit a rendered file by hand.

## Files

| File | What it is |
|---|---|
| `utter-icon.svg` | App icon master (1024 x 1024 canvas, 824 x 824 plate). Used for 64 px and up. |
| `utter-icon-32.svg` | Pixel-fitted 32 px master (`icon_16x16@2x`, the icon at 16 pt on Retina displays): solid 3 px arms, 2 px bowl bars, every vertical edge on a whole pixel. |
| `utter-menubar.svg` | Menu bar template, idle, vector (rendered at 36 px for @2x). |
| `utter-menubar-1x.svg` | The same glyph pixel-fitted for 18 px (@1x): flat tops, bowl stepped per pixel column. |
| `utter-menubar-listening.svg`, `utter-menubar-listening-1x.svg` | Menu bar template while a take records: the bowl bars rise into a full waveform. |
| `banner.svg`, `banner-dark.svg` | README banners for light and dark mode. |
| `utter-icon-1024.png`, `banner.png`, `banner-dark.png` | Rendered outputs, committed for the README and listings. |

Generated elsewhere in the repository: `Packaging/AppIcon.icns` and `Sources/UtterApp/Resources/MenuBarIcon*.png` (the template images the app loads).

The `.icns` holds every size from 16 pt @2x (32 px) to 512 pt @2x (1024 px). The 16 pt and 32 pt @1x slots are left empty on purpose: when an icon has them, macOS 26 draws it inside a grey squircle container at those sizes (Finder lists, Spotlight, the Privacy & Security panes), while without them it scales a larger image down cleanly.

## Palette

| Role | Hex | Notes |
|---|---|---|
| Plate, top | `#7F66F5` | Linear gradient, near vertical (x 0.35 to 0.65, y 0 to 1) |
| Plate, middle | `#4A2FD0` | Ultraviolet: the core brand colour, also the accent colour for type |
| Plate, base | `#1D1166` | Midnight |
| Plate light | `#FFFFFF` at 14% | Radial, centred above the plate (512, 180), radius 620 |
| Plate rim | `#FFFFFF` at 32%, fading to 7% | Top edge bright, a faint line holds the rest of the edge on dark backgrounds |
| Glyph, crown | `#FFFFFF` | |
| Glyph, middle | `#FFF1EA` | At 55% of the glyph height |
| Glyph, bowl | `#FFAE94` | Peach |
| Glyph shadow | `#12054A` at 40% | Blur 14, offset 12 down (1024 grid) |
| Plate shadow | `#000000` at 30% | Blur 5, offset 10 down (1024 grid), as in the macOS icon template |
| Ink (type on light) | `#16122E` | Wordmark on light backgrounds |
| Night (dark backgrounds) | `#17113A` to `#0C0A1E` | Dark banner background |
| Lilac (accent on dark) | `#B9A8FF` | Tagline on dark backgrounds |

The menu bar glyph is a template image: black on transparent, and macOS tints it for light, dark and highlighted menu bars. Never ship it in colour.

## Geometry

- **Icon grid:** the macOS layout. A 1024 x 1024 canvas with an 824 x 824 continuous-corner plate at (100, 100), so the icon lines up with system icons in the Dock, Finder and Launchpad.
- **Glyph:** bars 60 units wide on a 78-unit pitch, cut by a bowl centred on (512, 504) with radius 264. Arm cap centres sit at 272 and 304 (mirrored); bowl bars at 628, 684 and 604. Bar tops have r=30 caps, and every corner the bowl cuts has an r=8 fillet. The glyph is scaled to 0.92 about (512, 509), which leaves it about 486 units wide (59% of the plate).
- **Menu bar:** an 18 x 18 pt box with a 14 x 14 pt glyph, five 2 pt bars on a 3 pt pitch, cut by a bowl of radius 7 centred in the box. Every bar edge lands on a whole pixel at @1x and @2x.

## Clear space and minimum size

- Keep clear space around the plate of at least a quarter of the plate width on every side (206 units on the 1024 grid, about 26 px for a 128 px icon). Nothing else sits inside that space: no text, edges or other marks.
- In a lockup, the wordmark starts a quarter of the plate width to the right of the plate, its cap height is about 3/8 of the plate height, and the type block (wordmark, tagline, subline) is centred vertically on the plate. `banner.svg` is the reference lockup.
- The icon's smallest size is 16 pt, which uses the pixel-fitted 32 px master on Retina displays. The glyph alone (without the plate) appears only as the menu bar template, at 14 pt or larger.

## Usage

- Use the icon as rendered: do not recolour the plate, swap the glyph colours, stretch, rotate, outline or add effects.
- Do not crop the glyph out of the plate for use in colour. Outside the plate, the glyph is monochrome only, in black or white.
- The wordmark is set in **Avenir Next Demi Bold** with tight tracking (-3 at 136 px); taglines use Avenir Next Medium. Both ship with macOS.
- On light backgrounds, use ink `#16122E` for the wordmark and ultraviolet `#4A2FD0` for accents. On dark backgrounds, use white and lilac `#B9A8FF`.

To show the banner in a Markdown file with the right version for each GitHub theme:

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/banner-dark.png">
  <img alt="Utter: hold Option, speak, and it types" src="Assets/Brand/banner.png" width="100%">
</picture>
```

## Regenerating

```bash
brew install librsvg            # once: provides rsvg-convert
scripts/make-icons.sh           # renders the .icns, the menu bar templates and the PNGs in this folder
scripts/build-app.sh            # bundles the new icon and menu bar images into dist/Utter.app
```

`make-icons.sh` uses only `rsvg-convert` and `iconutil` (which ships with macOS). The banners use fonts that ship with macOS, so render them on a Mac.
