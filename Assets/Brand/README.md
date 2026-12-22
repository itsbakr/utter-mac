# Yapnip brand assets

Yapnip’s icon is an ivory cat with a five-bar voice waveform on a violet square. In the menu bar the cat rests between takes. When it listens, the ears lift and the five bars appear.

## Source files

Edit the SVG masters in this folder and run `scripts/make-icons.sh` from the repository root to regenerate the PNGs and app icon.

| File | Use |
| --- | --- |
| `yapnip-icon.svg` | App icon at 64 px and up, with an 824 × 824 plate on a 1024 × 1024 canvas |
| `yapnip-icon-32.svg` | Pixel-fitted Retina icon for 16 pt. Each waveform bar is two pixels wide with a one-pixel gap. |
| `yapnip-menubar.svg`, `yapnip-menubar-1x.svg` | Idle menu bar template at 36 px and 18 px |
| `yapnip-menubar-listening.svg`, `yapnip-menubar-listening-1x.svg` | Listening menu bar template at the same sizes |
| `banner.svg`, `banner-dark.svg` | Light and dark README banners. Both reference `yapnip-icon.svg`. |

The script writes `yapnip-icon-1024.png`, `banner.png` and `banner-dark.png` here, `Packaging/AppIcon.icns` for Finder and the Dock, and `Sources/UtterApp/Resources/MenuBarIcon*.png` for the menu bar. The screenshot renderer loads `yapnip-icon-1024.png` for the sidebar.

The icon set starts at 16 pt @2x and goes up to 512 pt @2x. The 16 pt and 32 pt @1x slots stay empty so macOS 26 can scale the higher-resolution icons without adding a grey container.

## Colour and spacing

| Element | Colours |
| --- | --- |
| Violet plate, top to bottom | `#7F66F5`, `#4A2FD0`, `#1D1166` |
| Cat, ears to chin | `#FFFFFF`, `#FFF8F1`, `#FFE3D2` |
| Waveform | `#6749DF` to `#321B92` or solid `#442AA5` at 32 px |
| Wordmark and tagline on light backgrounds | `#16122E` and `#4A2FD0` |
| Wordmark and tagline on dark backgrounds | `#FFFFFF` and `#B9A8FF` |

Use the full icon at its original aspect ratio. Keep text and other marks at least a quarter of the plate width away from it. The menu bar templates use black on transparency so macOS can tint them for each appearance.

The banners use Avenir Next Demi Bold for the name and Avenir Next Medium for the tagline. Use the committed PNGs in Markdown to show the right banner for each GitHub theme.

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/banner-dark.png">
  <img alt="Yapnip — You yap. It types. Dictation and meeting notes for Mac." src="Assets/Brand/banner.png" width="100%">
</picture>
```

## Regenerate on macOS

```sh
brew install librsvg      # provides rsvg-convert
scripts/make-icons.sh     # uses rsvg-convert and macOS iconutil
scripts/build-app.sh      # bundles the new icon and menu bar templates in dist/Yapnip.app
```
