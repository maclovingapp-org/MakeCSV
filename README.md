<p align="center">
  <a href="https://macloving.app/apps/makecsv"><img src="Docs/icon.png" width="128" height="128" alt="MakeCSV app icon"></a>
</p>

<h1 align="center">MakeCSV for Mac</h1>

<p align="center"><strong>Turn screenshots of tables into CSV and Excel files.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/makecsv"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/makecsv">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Reads the tables, forms, lists and receipts in your screenshots and saves them as CSV, Excel or JSON, entirely on your Mac.

<!-- screenshot: Docs/screenshot-light.png and Docs/screenshot-dark.png go here once they exist -->

## What it does

Drop a screenshot of a CRM list, an admin table, a report or a receipt, and MakeCSV turns it into rows and columns. It finds the table, its header and its columns by itself, and leaves out toolbars, avatars, logos and link icons, so only real text ends up in your file.

Accuracy comes first. Every screenshot is read several times at different sizes and every cell is checked again on its own. Values the readings disagree on are marked, and the review shows each one next to the matching part of the screenshot, so you can fix it in a second instead of comparing by eye.

Lists that don't fit on one screen are no problem: drop all the screenshots and MakeCSV merges them in order and removes the rows repeated where they overlap. Text that is cut off on screen ("Nov 2…") is marked, and completed automatically when another screenshot shows it in full.

Choose which columns to keep, rename them, and turn on cleanup for phone numbers, dates or placeholders if you want it. MakeCSV remembers your choices for screenshots with the same columns. For CSV files you already have, Combine merges files by matching column names and Split breaks a large file into parts by rows or by size.

Use it to:

- Get a CSV or Excel file from a screenshot in seconds
- Merge dozens of scrolled screenshots into one file without repeated rows
- See every uncertain value next to the screenshot before you save
- Combine or split CSV files of any size

## Features

- **Tables, forms, lists and receipts:** Reads rows and columns, label-and-value forms, repeated cards and receipt line items with their totals.
- **Read on your Mac:** Recognition runs on Apple silicon with Apple's Vision framework and PaddleOCR, both on your Mac. Screenshots never leave it.
- **Two recognizers:** Auto reads with Apple Vision and asks PaddleOCR about cells Vision is unsure of. You can also choose either one on its own.
- **Several readings per cell:** Each screenshot is read at three sizes and every cell is checked again, so small misreads are caught.
- **Uncertain values marked:** The review jumps from one uncertain value to the next and shows the matching part of the screenshot.
- **Cut-off text handled:** Values that end in "…" on screen are marked, and completed from another screenshot that shows them in full.
- **Hundreds at once:** Drop a folder of screenshots. Similar ones merge into one file, in order, with overlapping rows removed.
- **Choose your columns:** Keep, rename or drop each column, with optional cleanup for phones and dates. Your choices are remembered.
- **CSV, Excel and JSON:** Save as CSV, CSV for Excel, an Excel workbook or JSON.
- **Combine and split CSV files:** Merge files by matching column names, or split a large file by rows or by size. Every part keeps the header row.

## Install

1. [Download MakeCSV](https://macloving.app/download/makecsv) from macloving.app.
2. Open the disk image and drag MakeCSV to Applications.
3. Open it. MakeCSV checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

## Privacy

- **Network:** Only to check for and download updates from macloving.app (Sparkle), and to send a problem report when you choose Report a Problem. Screenshots and files are never uploaded.
- **Your data:** Works on this Mac only. Reads the screenshots and CSV files you open, drop or open with it, and writes only where you choose to save. Saved column choices and settings stay in the app's own folder.
- **AI:** Text recognition uses Apple's on-device Vision framework. There is no generative AI and no cloud service.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Does MakeCSV upload my screenshots?

No. Everything is read on your Mac with Apple's Vision framework. MakeCSV only goes online to check for updates.

### How accurate is it?

Each screenshot is read several times and every cell is checked again. Anything the readings disagree on is marked for review, with the matching part of the screenshot next to it.

### What happens to text that is cut off on screen?

It is marked as cut off. If another screenshot in the same batch shows the full value, MakeCSV fills it in automatically.

### Which files can it read?

PNG, JPEG, HEIC, WebP, TIFF, GIF, BMP and PDF, one at a time or whole folders. Combine and Split work with CSV, TSV and text files.

### Does it need an Intel Mac version?

MakeCSV needs a Mac with Apple silicon and macOS 26 or later.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/MakeCSV.git
cd MakeCSV
open MakeCSV.xcodeproj
```

Pick the **MakeCSV** scheme, choose your own team under Signing & Capabilities, and press Run.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/MakeCSV/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [Capture Duo](https://macloving.app/apps/captureduo): Record your screen and yourself, then edit or share it.
- [ChatBase](https://macloving.app/apps/chatbase): Messenger and Instagram messages in one Mac window.
- [ClipboardPop](https://github.com/maclovingapp-org/ClipboardPop): A fast, private clipboard history in your menu bar.
- [Laterly](https://github.com/maclovingapp-org/Laterly): Save links to read later, and keep a clean copy of every article on your Mac.

See [all apps](https://macloving.app/apps).

## License

MakeCSV is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and MakeCSV names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
