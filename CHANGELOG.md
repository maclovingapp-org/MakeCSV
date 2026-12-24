# Changelog

## [2.1.2] — 2026-12-24

- Corrections you made in review are kept when you add another screenshot.
- Split no longer overwrites files that are already there.
- MakeCSV tells you when a file couldn't be read fully or an export failed.
- UTF-16 files, sideways PDF pages and rotated photos are read correctly.
- Splitting and combining very large files is much faster and uses far less memory.

## [2.1.1] — 2026-12-19

- Combine no longer empties a CSV when you save over one of the files you're combining.
- If combining fails part-way, the file you were replacing stays as it was.

## [2.1.0] — 2026-12-01

- Choose how text is read: Auto, Apple Vision, or PaddleOCR.
- Auto is the default: Apple Vision reads the screenshot, and PaddleOCR settles cells Vision is unsure of, so fewer cells need checking.
- The drop window's options are wider, so every choice shows in full.

## [2.0.0] — 2026-12-01

- A new window: the sections sit in a sidebar beside one rounded page, with the actions in a bar at the top.
- Settings has a category list with search.
- Setting explanations now sit under the setting they describe.
- Column names that don't fit fade at the edge and scroll sideways.

## [1.1.0] — 2026-11-30

- Choose Excel, CSV or JSON right next to Export.
- Copy a table to paste into Google Sheets, Numbers or Excel, or open it straight in a new Google Sheet.
- Screenshots that fail to read are retried automatically, and a Try Again button reads them again.
- Fixes the Combine menu for columns that only some files have: your choice now sticks.

## [1.0.0] — 2026-11-30

- Turns screenshots of tables, forms, lists and receipts into CSV, Excel or JSON, on your Mac.
- Reads hundreds of screenshots at once and merges similar ones into one file without repeated rows.
- Marks uncertain and cut-off values, and shows each one next to the matching part of the screenshot.
- Keep, rename or drop columns, with optional cleanup for phone numbers and dates; your choices are remembered.
- Combines CSV files by matching column names, and splits large CSV files by rows or by size.
