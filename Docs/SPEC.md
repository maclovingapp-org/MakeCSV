# MakeCSV spec

Native macOS app (Apple silicon only, macOS 26+) that turns screenshots into CSV, combines CSV files and splits
them. Sold through macloving.app (Developer ID, notarized, Sparkle). Bundle ID `com.macloving.makecsv`, slug
`makecsv`. Owner decisions from the first session (2026-11-30) are recorded here.

## Owner decisions

| Topic | Decision |
| --- | --- |
| Input | Import image files and folders only (PNG, JPEG, HEIC, WebP, TIFF, GIF, BMP, PDF pages). No in-app capture. |
| Recognition | On-device only. Nothing leaves the Mac. |
| Recognizer (2026-12-01) | Three choices, remembered: **Auto** (default: Apple Vision reads everything, PaddleOCR breaks ties only on cells Vision's readings disagree on), **Apple Vision** only, **PaddleOCR** only (the full pipeline: passes, voting, cell re-reads). Latest PaddleOCR (3.7.0, PP-OCRv6 small, Latin and CJK in one model), bundled, converted to Core ML. Auto must not fall below Vision on the HubSpot sample. Shown next to Accuracy in Settings and the drop popover. |
| Distribution | Direct from macloving.app, sandboxed, hardened runtime. |
| Minimum OS | macOS 26 Tahoe, arm64 only. |
| Truncated cells | Flag them, and fill the full value automatically when another screenshot shows the same row untruncated. |
| Many images | The user chooses in the drop window (like Diet Image's empty state options popover): merge into one CSV per table layout, one CSV per image, or ask after recognition. |
| Field review | Once per group of similar images; choices are saved as templates and applied next time. |
| Icons, avatars, logos, link glyphs | Ignored; only real text goes into cells. |
| Content kinds | Tables and grids, forms (label: value), cards and lists, receipts and invoices. |
| Output | CSV (UTF-8), CSV with BOM for Excel, Excel .xlsx, JSON. |
| Values | Exactly as shown by default; optional per-column cleanup (phone, date to ISO 8601, trim). |
| Combine | Match columns by normalized header name; the user maps or drops unmatched columns. |
| Split | By row count and by file size; every part repeats the header row. |
| Low confidence | Highlighted in review next to a zoomed crop of the source; never blocks export. |
| Price | Free (owner decision, 2026-11-30). MaclovingKit access `.free`. |
| Open source | Permissive licences only (MIT, BSD, Apache 2.0), credited in LICENSES. |

## Recognition engine (MakeCSVKit)

Findings from prototyping on the sample HubSpot screenshot (1940 × 1372):

- Vision `RecognizeDocumentsRequest` finds no table in UI screenshots (no ruling lines) and took 74 s. Not used
  for structure.
- Vision `RecognizeTextRequest` (accurate, no language correction) reads the image in about 0.2 s, but makes
  small errors that it still scores 1.0: `name.x¿company.com`, link glyphs read as `Z`/`L`/`l`, avatars read as
  `WW`, `MN`, `<≥.`. Different scales make different errors, so confidence alone can't be trusted.

PaddleOCR (see Scripts/paddleocr/README.md) plugs in at `Recognizer.recognize`: DB detection, CTC recognition per
line, word boxes snapped to the line's ink, dropped spaces and merged repeats ("--", "...") restored from ink gaps and
runs, and word heights evened to a line height so the layout's thresholds hold. On the HubSpot sample PaddleOCR-only
reads 260/261 cells (its miss, "--" as "---", is flagged); Auto reads 260/261 like Vision with 15 cells left uncertain
instead of 25.

Pipeline per image:

1. **Load** with ImageIO without decoding twice; huge images are cut into overlapping tiles.
2. **Multi-scale passes** (1×, 2×, 3× Lanczos upscale on the GPU through Core Image/Metal; Vision runs on the
   Neural Engine). Passes and tiles run concurrently across all cores.
3. **Word alignment and voting**: words from every pass are matched by position and voted on; ties are broken
   by type validators (email, phone, URL, date, number, money).
4. **Layout**: words form lines (rows by vertical overlap), the table region is the longest run of lines sharing a
   column structure, columns come from x-gaps across those rows, the header is the line above.
5. **Decorations**: per column, tokens starting left of the column's text edge (avatars, chevrons, logos) and
   trailing short glyph tokens most rows share (link icons) are removed.
6. **Cell verification**: every cell is cropped, upscaled and read again; disagreement lowers confidence and
   flags the cell for review.
7. **Truncation**: values ending in an ellipsis-like mark (`...`, `…`, `_`, `-.`) are flagged; merge fills them
   from another screenshot of the same row.
8. **Other layouts**: forms become one row per image (labels as columns), cards and lists become one row per
   repeated block, receipts become line items plus totals.

Batch: images are grouped by table layout (normalized header signature). Merging keeps image order, removes
rows repeated where consecutive screenshots overlap, and fills truncated cells.

## App

- Sidebar: **Extract**, **Combine**, **Split**.
- Extract: drop window (app icon, title, options popover for output mode and format), queue with live progress,
  field review per group (keep, rename, cleanup), review grid with highlighted uncertain or truncated cells and a
  zoomed source crop, export.
- Combine: add CSV files, header matching and mapping, export.
- Split: choose a CSV, rows per file or size per file, export to a folder.
- MaclovingKit 0.8.0+: About window, updates, Report a Problem.
