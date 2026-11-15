# DropConvert

A small macOS desktop drop target that converts files locally. Drag files onto the translucent squircle, pick a format, and the output lands next to the originals.

## Build & run

Requires macOS 14+ and Swift 6 (Command Line Tools are enough).

```bash
scripts/build_app.sh --open
```

This builds a release binary, wraps it in `build/DropConvert.app` (an accessory app with no Dock icon), ad-hoc signs it and launches it. Copy the app to `/Applications` if you want Launch at Login to work.

For development, `swift build` and `swift run DropConvert` also work.

## Using it

| Action | Result |
| --- | --- |
| Drop files on the widget | Format popover opens; click a pill or press `1`–`6`, then `Return` |
| `⌥ Option` + drop | Skips the popover and uses the per-category defaults from Settings |
| Drag the widget | Moves it (position saved per screen resolution, optional edge snapping) |
| Double-click | File picker (Quick Convert) |
| Click while converting | Progress + Cancel |
| Right-click | Keep on Top, Hide, Settings, Quit |
| Drop files on the app icon / Open With | Same popover |

The menu bar icon has Recent Conversions, Quick Convert, Show/Hide widget, Settings (`⌘,`) and Quit.

## Formats

| Category | Input | Output | Engine |
| --- | --- | --- | --- |
| Images | HEIC, HEIF, PNG, JPG, WEBP, TIFF, BMP, GIF, SVG | JPG, PNG, HEIC, TIFF, PDF (single or merged), WEBP* | ImageIO, PDFKit |
| Audio | MP3, M4A, WAV, AIFF, FLAC, AAC, CAF (+ OGG*) | M4A, WAV, AIFF (+ MP3*, FLAC*) | AVFoundation |
| Video | MOV, MP4, M4V (+ MKV*, WEBM*, AVI*) | MP4 (H.264/HEVC), MOV, GIF, M4A (+ MP3*) | AVFoundation, ImageIO |
| Documents | PDF | PNG/JPG pages, TXT | PDFKit |
| | TXT, MD, RTF, HTML | PDF, HTML, RTF, TXT, MD | NSAttributedString, CoreText (pandoc if installed) |
| Data | JSON, CSV, TSV, YAML, XML, PLIST | JSON (pretty/min), CSV, TSV, YAML, PLIST | Built-in parsers |

\* Needs an optional tool. ffmpeg unlocks the extra audio/video formats. WEBP output uses ImageIO when the OS can encode it, otherwise ffmpeg built with libwebp, otherwise `cwebp` (`brew install webp`). Formats with no available encoder aren't offered.

Notes:
- A multi-page PDF exported to images goes into a `<name> pages/` folder.
- Without pandoc, Markdown is rendered with basic inline styling and headings, and "→ MD" writes the plain text.
- XML maps to data as: attributes → `@name`, repeated elements → arrays, mixed text → `#text`.
- The YAML parser covers block/flow collections, quoted and plain scalars, and `|`/`>` blocks. It doesn't handle anchors, tags or multiple documents.
- Name conflicts get ` (1)`, ` (2)`… appended unless Overwrite is enabled. The input file is never overwritten.

## Layout

```
Sources/DropConvertCore/   conversion engine (no UI): FormatConverter protocol, Image/Media/Document/Data converters, codecs
Sources/DropConvert/       AppKit + SwiftUI app: widget panel, popover, toast, menu bar, settings
Tests/                     Swift Testing suite for the codecs and engine
scripts/build_app.sh       .app bundling (Info.plist with CFBundleDocumentTypes, LSUIElement)
```

## Tests

```bash
swift test
```

The test suite needs Xcode's toolchain (Command Line Tools don't include the Swift Testing macros), so run `sudo xcodebuild -license` once and point `DEVELOPER_DIR` at Xcode, or run `sudo xcode-select -s /Applications/Xcode.app`.

## Not yet done (from the spec roadmap)

- v1.2: watch folders, Finder Quick Action, Shortcuts, conversion history log
- Mac App Store sandboxing (security-scoped bookmarks for custom output folders)
- An app icon
