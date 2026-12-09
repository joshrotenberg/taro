# taro: logo assets

The cut taro root forms a pair of Lisp parentheses, accompanied by a custom lowercase wordmark.

## Start here

- **Repository README or documentation:** `svg/taro-logo.svg`, or `svg/taro-logo-with-tagline.svg` for the version that reads “a lisp on luau.”
- **Repository avatar:** `icons/icon-512.png` has a solid ivory background.
- **Dark backgrounds:** use filenames ending in `-on-dark`; these have ivory lettering and lilac cut surfaces.
- **Single-color printing or tiny reproduction:** use `-mono` for aubergine or `-mono-ivory` for ivory. These simplify the root to its silhouette.
- **Browser tabs:** `icons/favicon.svg` and `icons/favicon.ico` use a simplified root on an ivory tile.

## Formats and sizes

| Folder | Contents |
| --- | --- |
| `svg/` | Scalable vector logo, logo with descriptor, icon, wordmark, and color variants. All artwork is paths; no embedded images or fonts. |
| `icons/` | SVG favicon, ICO containing 16/32/48 px images, individual PNG favicons, 180 px Apple touch icon, 192/512 px application icons, and a sample web manifest. |

## Production palette

| Color | Hex | Use |
| --- | --- | --- |
| Aubergine | `#500E40` | Primary artwork, text, dark background |
| Lilac | `#EAC7EB` | Root cut surfaces, accent |
| Ivory | `#FFF5E9` | Light background, reversed artwork |

Machine-readable equivalents are included in `palette.json` and `palette.css`.

## Using the logo

Keep the SVG viewBox and aspect ratio intact. Built-in clear space is included around each asset. Use the descriptor version at larger sizes; use the plain logo when the descriptor would be too small to read. Use the icon alone below roughly 160 px of available width. At favicon sizes, choose the simplified mark.

The application icons deliberately use an ivory background.

### README example

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/svg/taro-logo-on-dark.svg">
  <img src="assets/svg/taro-logo.svg" width="420" alt="taro">
</picture>
```

### Website icons

Copy the files from `icons/` to your public asset root, or adjust these paths.

```html
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="icon" href="/favicon.ico" sizes="any">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="manifest" href="/site.webmanifest">
<meta name="theme-color" content="#500E40">
```

The manifest is a starting point; add your application’s URL and other app-specific settings as needed. The included application icons are ordinary `any` icons, not maskable icons.

## Source and export notes

This pack is based on the approved generated taro concept. The SVGs are vector traces of the transparent production export, normalized to three flat brand colors. They preserve the distinctive lettering as paths, so no typeface installation is required. Curve smoothing and tiny-detail cleanup introduce small differences from the original raster concept. These are real vector files, not PNGs embedded inside SVG containers.
