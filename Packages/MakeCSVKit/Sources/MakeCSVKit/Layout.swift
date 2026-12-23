import Foundation

/// Which layout to read an image as.
public enum LayoutChoice: String, Sendable, Codable, CaseIterable, Identifiable {
    case automatic, table, form, cards, receipt
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .automatic: "Detect automatically"
        case .table: "Table"
        case .form: "Form (label and value)"
        case .cards: "Cards and lists"
        case .receipt: "Receipt or invoice"
        }
    }
}

/// A run of words on one line with no column-sized gap inside it.
struct Phrase {
    var words: [Word]
    var box: Box
}

/// A cell before verification: its words and the column it belongs to.
struct DraftCell {
    var words: [Word]
    var text: String { Layout.join(words.map(\.text)) }
    var box: Box? { Box.enclosing(words.map(\.box)) }
}

struct DraftTable {
    var kind: LayoutKind
    var headers: [String]
    var headerTruncated: [Bool]
    var rows: [[DraftCell]]
    var columns: [ClosedRange<Double>]
    var otherText: [String]
    var textHeight: Double
    /// Vertical extent of each row (tables only), for checking empty cells for unread ink.
    var rowBands: [ClosedRange<Double>] = []
}

enum Layout {
    /// Joins words with spaces, except before trailing punctuation that belongs to the word before (",...").
    static func join(_ words: [String]) -> String {
        var out = ""
        for w in words {
            if !out.isEmpty, !(w.first.map { ",;:.)…".contains($0) } ?? false) { out += " " }
            out += w
        }
        return out
    }

    // MARK: Lines

    static func lines(from words: [Word]) -> [TextLine] {
        let sorted = words.sorted { $0.box.midY < $1.box.midY }
        var groups: [[Word]] = []
        var boxes: [Box] = []
        var open: [Int] = []
        for word in sorted {
            open.removeAll { boxes[$0].maxY < word.box.minY - word.box.height }
            var best: (Int, Double)?
            for i in open {
                let overlap = boxes[i].verticalOverlap(word.box)
                let centreGap = abs(boxes[i].midY - word.box.midY) / max(1, min(boxes[i].height, word.box.height))
                guard overlap >= 0.5, centreGap < 0.6 else { continue }
                if overlap > (best?.1 ?? 0) { best = (i, overlap) }
            }
            if let (i, _) = best {
                groups[i].append(word)
                // Keep the line's box as tall as its typical word, not the union, so it can't swallow the next line.
                let b = boxes[i]
                let ny = (b.midY * Double(groups[i].count - 1) + word.box.midY) / Double(groups[i].count)
                let nh = max(b.height, word.box.height)
                boxes[i] = Box(x: min(b.minX, word.box.minX), y: ny - nh / 2, width: max(b.maxX, word.box.maxX) - min(b.minX, word.box.minX), height: nh)
            } else {
                groups.append([word])
                boxes.append(word.box)
                open.append(groups.count - 1)
            }
        }
        return groups.map(TextLine.init).sorted { $0.box.midY < $1.box.midY }
    }

    static func medianHeight(_ words: [Word]) -> Double {
        let h = words.map(\.box.height).sorted()
        return h.isEmpty ? 20 : h[h.count / 2]
    }

    static func phrases(_ line: TextLine, gap: Double) -> [Phrase] {
        var result: [Phrase] = []
        for word in line.words {
            if var last = result.last, word.box.minX - last.box.maxX < gap {
                last.words.append(word)
                last.box = last.box.union(word.box)
                result[result.count - 1] = last
            } else {
                result.append(Phrase(words: [word], box: word.box))
            }
        }
        return result
    }

    // MARK: Table region

    static func compatible(_ a: [Phrase], _ b: [Phrase], tolerance: Double) -> Bool {
        guard a.count >= 2, b.count >= 2 else { return false }
        var matched = 0
        for p in a where b.contains(where: {
            abs($0.box.minX - p.box.minX) <= tolerance || abs($0.box.maxX - p.box.maxX) <= tolerance
                || abs($0.box.midX - p.box.midX) <= tolerance
        }) {
            matched += 1
        }
        return Double(matched) / Double(max(a.count, b.count)) >= 0.5 || matched >= 3
    }

    /// The longest run of lines sharing a column structure.
    static func tableRun(_ phrased: [[Phrase]], tolerance: Double) -> Range<Int>? {
        var best: (Range<Int>, Double)?
        var start = 0
        while start < phrased.count {
            guard phrased[start].count >= 2 else { start += 1; continue }
            var end = start + 1
            while end < phrased.count {
                if compatible(phrased[end], phrased[end - 1], tolerance: tolerance) {
                    end += 1
                } else if end + 1 < phrased.count, compatible(phrased[end + 1], phrased[end - 1], tolerance: tolerance) {
                    // One odd line (a wrapped cell, a group label) inside the table.
                    end += 2
                } else {
                    break
                }
            }
            let count = end - start
            if count >= 2 {
                let avg = Double(phrased[start..<end].map(\.count).reduce(0, +)) / Double(count)
                let score = Double(count) * avg
                if score > (best?.1 ?? 0) { best = (start..<end, score) }
            }
            start = max(start + 1, end)
        }
        return best?.0
    }

    /// Column intervals from the gaps that stay empty across the rows.
    static func columns(_ phrased: [[Phrase]], width: Double, minGap: Double) -> [ClosedRange<Double>] {
        let bins = max(1, Int(width.rounded(.up)) + 1)
        var occupancy = [Int](repeating: 0, count: bins)
        for line in phrased {
            for p in line {
                let a = max(0, Int(p.box.minX)), b = min(bins - 1, Int(p.box.maxX))
                if a <= b { for i in a...b { occupancy[i] += 1 } }
            }
        }
        let limit = max(0, Int(Double(phrased.count) * 0.08))
        var columns: [ClosedRange<Double>] = []
        var i = 0
        var colStart: Int?
        var gapStart: Int?
        while i < bins {
            if occupancy[i] > limit {
                if colStart == nil { colStart = i }
                // A gap narrower than minGap doesn't separate columns: the current one keeps going.
                gapStart = nil
            } else if colStart != nil {
                if gapStart == nil { gapStart = i }
                if let g = gapStart, Double(i - g) >= minGap, let c = colStart {
                    columns.append(Double(c)...Double(g))
                    colStart = nil
                    gapStart = nil
                }
            }
            i += 1
        }
        if let c = colStart { columns.append(Double(c)...Double(gapStart ?? bins - 1)) }
        return columns
    }

    static func columnIndex(for box: Box, in columns: [ClosedRange<Double>]) -> Int {
        var best = 0
        var bestOverlap = -Double.infinity
        for (i, c) in columns.enumerated() {
            let overlap = min(box.maxX, c.upperBound) - max(box.minX, c.lowerBound)
            let score = overlap > 0 ? overlap : -min(abs(box.midX - c.lowerBound), abs(box.midX - c.upperBound))
            if score > bestOverlap { bestOverlap = score; best = i }
        }
        return best
    }

    // MARK: Decorations

    static let keepSymbols: Set<String> = ["--", "-", "—", "–", "$", "%", "#", "&", "+", "*", "€", "£", "¥", "@", "?", "!", "0"]

    /// Icons, avatars and chevrons that Vision reads as stray glyphs.
    static func isGlyphNoise(_ word: Word) -> Bool {
        let t = word.text
        if keepSymbols.contains(t) { return false }
        if t.count <= 2, !t.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        // Mostly odd characters: "<≥.", "«", "•-".
        let odd = FieldType.oddness(t)
        return odd > 0 && Double(odd) >= Double(t.count) / 2
    }

    static let sortGlyphs: Set<String> = ["↑", "↓", "↕", "⇅", "▲", "▼", "▾", "▴", "^", "v", "1", "t", "l", "I", "|", "-", "•"]

    /// Removes per-column decorations: leading icons left of where the text starts and trailing link glyphs.
    static func clean(rows: inout [[DraftCell]], textHeight h: Double) {
        guard let columnCount = rows.first?.count else { return }
        for col in 0..<columnCount {
            // Standalone glyph noise.
            for r in rows.indices {
                rows[r][col].words.removeAll(where: isGlyphNoise)
            }
            // Vision sometimes returns a merged token plus its own tail ("+1776-392-5845", "776-392-5845"):
            // split the merged one back into its head.
            for r in rows.indices {
                var w = rows[r][col].words
                var i = 0
                while i + 1 < w.count {
                    let a = w[i].text, b = w[i + 1].text
                    if a.count > b.count, b.count >= 3, a.hasSuffix(b) {
                        w[i].text = String(a.dropLast(b.count))
                        w[i].box = Box(x: w[i].box.minX, y: w[i].box.minY, width: max(1, min(w[i].box.width, w[i + 1].box.minX - w[i].box.minX)), height: w[i].box.height)
                    }
                    i += 1
                }
                rows[r][col].words = w
            }
            let columnType = FieldType.dominant(rows.map { $0[col].text })
            let numericColumn = [.phone, .number, .money, .percent, .date, .dateTime].contains(columnType)
            // Leading icons: the left edge most rows share is where the text starts.
            let tol = h * 0.6
            var edges: [Double] = []
            for row in rows { edges += row[col].words.map(\.box.minX) }
            edges.sort()
            var mode: (x: Double, support: Int)?
            for e in edges {
                let support = rows.filter { $0[col].words.contains { abs($0.box.minX - e) <= tol } }.count
                if support > (mode?.support ?? 0) || (support == mode?.support && e < (mode?.x ?? .infinity)) { mode = (e, support) }
            }
            let filled = rows.filter { !$0[col].words.isEmpty }.count
            if let mode, filled > 0, Double(mode.support) >= Double(filled) * 0.5 {
                for r in rows.indices {
                    let words = rows[r][col].words
                    guard words.count > 1 else { continue }
                    // Words that sit entirely left of the column's text edge are icons, avatars and logo captions.
                    // A word that starts left but runs on past the edge is real text with a logo glued to it.
                    // In number-like columns, "+1" prefixes and digits are content, never icons.
                    let kept = words.filter { w in
                        let numeric = numericColumn && w.text.contains { $0.isNumber || $0 == "+" || $0 == "$" }
                        return numeric || !(w.box.minX < mode.x - tol && w.box.maxX <= mode.x + h * 0.5)
                    }
                    if !kept.isEmpty, kept.count < words.count { rows[r][col].words = kept }
                }
            }
            // Short leading tokens that only one pass read are icon readings ("&", "MN", "•").
            for r in rows.indices {
                while rows[r][col].words.count >= 2, let w = rows[r][col].words.first, w.confidence < 0.5,
                      w.text.count <= 3, !w.text.contains(where: { $0.isNumber || $0 == "+" || $0 == "(" || $0 == "$" }),
                      // Real short words ("Aug", "Dr") have lower-case letters; icon readings rarely do.
                      !w.text.contains(where: \.isLowercase) || w.text.contains(where: { !$0.isASCII }) {
                    rows[r][col].words.removeFirst()
                }
            }
            // Trailing link glyphs: the value is a valid email, link or phone without the last short token.
            var trailingShort = 0
            var gaps: [Double] = []
            for row in rows {
                let w = row[col].words
                guard w.count >= 2 else { continue }
                if w.last!.text.count <= 2 { trailingShort += 1 }
                for i in 1..<w.count { gaps.append(w[i].box.minX - w[i - 1].box.maxX) }
            }
            gaps.sort()
            let typicalGap = gaps.isEmpty ? h * 0.3 : gaps[gaps.count / 2]
            let majority = filled > 0 && Double(trailingShort) >= Double(filled) * 0.5
            for r in rows.indices {
                let w = rows[r][col].words
                guard w.count >= 2, let last = w.last, last.text.count <= 2 else { continue }
                let without = w.dropLast().map(\.text).joined(separator: " ")
                let with = w.map(\.text).joined(separator: " ")
                let typedWithout = FieldType.classify(without)
                let fixesType = [.email, .url, .phone].contains(typedWithout) && FieldType.classify(with) != typedWithout
                let gap = last.box.minX - w[w.count - 2].box.maxX
                if fixesType || (majority && gap >= typicalGap * 0.9 && !last.text.allSatisfy(\.isNumber)) {
                    rows[r][col].words.removeLast()
                }
            }
        }
    }

    static func cleanHeader(_ words: [Word], textHeight h: Double) -> [Word] {
        var w = words.filter { !isGlyphNoise($0) }
        // Sort arrows and dropdown chevrons after a header name.
        if w.count >= 2, let last = w.last, sortGlyphs.contains(last.text) {
            w.removeLast()
        }
        return w
    }

    // MARK: Building tables

    static func analyze(words: [Word], imageWidth: Double, choice: LayoutChoice) -> DraftTable {
        let h = medianHeight(words)
        let allLines = lines(from: words)
        let gap = h * 0.85
        let phrased = allLines.map { phrases($0, gap: gap) }

        if choice == .form { return form(allLines, phrased: phrased, h: h) }
        if choice == .cards { return cards(allLines, h: h) }

        if let run = tableRun(phrased, tolerance: h * 1.0) {
            let lineCount = run.count
            let tableCandidate = lineCount >= 3 || choice == .table || choice == .receipt
            if tableCandidate {
                var table = table(allLines, phrased: phrased, run: run, h: h, width: imageWidth)
                if choice == .receipt || (choice == .automatic && looksLikeReceipt(allLines, table: table)) {
                    table = receipt(table, lines: allLines)
                }
                if table.headers.count >= 2 || choice != .automatic { return table }
            }
        }
        if choice == .automatic {
            let f = form(allLines, phrased: phrased, h: h)
            if f.headers.count >= 3 { return f }
            let c = cards(allLines, h: h)
            if c.rows.count >= 3, c.headers.count >= 2 { return c }
            return plainLines(allLines, h: h)
        }
        return plainLines(allLines, h: h)
    }

    static func table(_ lines: [TextLine], phrased: [[Phrase]], run: Range<Int>, h: Double, width: Double) -> DraftTable {
        var runRange = run
        var columns = Self.columns(Array(phrased[runRange]), width: width, minGap: h * 0.6)
        if columns.isEmpty { columns = [0...width] }

        func cells(for line: TextLine) -> [DraftCell] {
            var row = [DraftCell](repeating: DraftCell(words: []), count: columns.count)
            for word in line.words { row[columnIndex(for: word.box, in: columns)].words.append(word) }
            return row
        }

        // Header: the first line of the run when it reads like one, else the line just above the run.
        var headerCells: [DraftCell]?
        let first = cells(for: lines[runRange.lowerBound])
        let bodyAfterFirst = lines[(runRange.lowerBound + 1)..<runRange.upperBound].map(cells(for:))
        if isHeaderLike(first, body: bodyAfterFirst) {
            headerCells = first
            runRange = (runRange.lowerBound + 1)..<runRange.upperBound
        } else if runRange.lowerBound > 0 {
            let above = lines[runRange.lowerBound - 1]
            let gapAbove = lines[runRange.lowerBound].box.minY - above.box.maxY
            let candidate = cells(for: above)
            let aligned = candidate.filter { !$0.words.isEmpty }.count
            if gapAbove < h * 3, aligned >= max(2, columns.count / 2), isHeaderLike(candidate, body: bodyAfterFirst + [first]) {
                headerCells = candidate
            }
        }

        // Rows, merging wrapped continuation lines into the row above.
        let bodyLines = Array(lines[runRange])
        let pitches = zip(bodyLines.dropFirst(), bodyLines).map { $0.box.midY - $1.box.midY }.sorted()
        let pitch = pitches.isEmpty ? h * 2 : pitches[pitches.count / 2]
        var rows: [[DraftCell]] = []
        var bands: [ClosedRange<Double>] = []
        var lastMidY: Double?
        for line in bodyLines {
            let c = cells(for: line)
            if let lastMidY, line.box.midY - lastMidY < pitch * 0.62, !rows.isEmpty {
                for i in c.indices { rows[rows.count - 1][i].words += c[i].words }
                bands[bands.count - 1] = bands[bands.count - 1].lowerBound...max(bands[bands.count - 1].upperBound, line.box.maxY)
            } else {
                rows.append(c)
                bands.append(line.box.minY...line.box.maxY)
            }
            lastMidY = line.box.midY
        }
        clean(rows: &rows, textHeight: h)

        // Header text.
        var headers: [String] = []
        var headerTruncated: [Bool] = []
        for i in columns.indices {
            let words = headerCells.map { cleanHeader($0[i].words, textHeight: h) } ?? []
            var text = words.map(\.text).joined(separator: " ")
            let truncated = Truncation.isClearlyTruncated(text)
            if truncated { text = Truncation.normalize(text) }
            headers.append(text)
            headerTruncated.append(truncated)
        }

        // Drop columns that ended up empty and unnamed (checkbox columns, icon-only columns).
        var keep: [Int] = []
        for i in columns.indices {
            let hasData = rows.contains { !$0[i].words.isEmpty }
            if hasData || !headers[i].isEmpty { keep.append(i) }
        }
        let otherLines = lines.enumerated().filter { idx, _ in
            !run.contains(idx) && !(headerCells != nil && idx == run.lowerBound - 1)
        }.map(\.element.text)

        var draft = DraftTable(
            kind: .table,
            headers: keep.map { headers[$0] },
            headerTruncated: keep.map { headerTruncated[$0] },
            rows: rows.map { r in keep.map { r[$0] } },
            columns: keep.map { columns[$0] },
            otherText: otherLines,
            textHeight: h,
            rowBands: bands
        )
        nameColumns(&draft)
        return draft
    }

    static func isHeaderLike(_ cells: [DraftCell], body: [[DraftCell]]) -> Bool {
        let texts = cells.map(\.text).filter { !$0.isEmpty }
        guard texts.count >= 2 else { return false }
        let textual = texts.filter { t in
            let type = FieldType.classify(t)
            return (type == .text || type == .empty) && !t.contains("@")
        }.count
        guard Double(textual) >= Double(texts.count) * 0.8 else { return false }
        guard !body.isEmpty else { return true }
        // Evidence: a column whose body is typed (emails, dates, numbers) but whose candidate header is text.
        var evidence = 0
        var repeats = 0
        for i in cells.indices where !cells[i].text.isEmpty {
            let column = body.map { $0[i].text }
            let type = FieldType.dominant(column)
            if type != .text, type != .empty { evidence += 1 }
            if column.contains(cells[i].text) { repeats += 1 }
        }
        if evidence >= 1 { return repeats <= texts.count / 3 }
        // All-text tables: accept short, unique labels.
        let short = texts.allSatisfy { $0.split(separator: " ").count <= 4 }
        return short && repeats == 0
    }

    /// Unnamed columns get a name from their content type; duplicates get a number.
    static func nameColumns(_ draft: inout DraftTable) {
        var used: [String: Int] = [:]
        for i in draft.headers.indices {
            var name = draft.headers[i]
            if name.isEmpty {
                let type = FieldType.dominant(draft.rows.map { $0[i].text })
                name = (type == .text || type == .empty) ? "Column \(i + 1)" : type.title
            }
            let key = name.lowercased()
            if let n = used[key] {
                used[key] = n + 1
                name += " \(n + 1)"
            } else {
                used[key] = 1
            }
            draft.headers[i] = name
        }
    }

    // MARK: Other layouts

    static func form(_ lines: [TextLine], phrased: [[Phrase]], h: Double) -> DraftTable {
        var headers: [String] = []
        var values: [DraftCell] = []
        var other: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let text = line.text
            if let colon = line.words.firstIndex(where: { $0.text.hasSuffix(":") }), colon < 6 {
                var labelWords = Array(line.words[...colon])
                labelWords[labelWords.count - 1].text.removeLast()
                headers.append(labelWords.map(\.text).joined(separator: " "))
                values.append(DraftCell(words: Array(line.words[(colon + 1)...])))
            } else if phrased[i].count == 2, FieldType.classify(phrased[i][0].words.map(\.text).joined(separator: " ")) == .text,
                      phrased[i][0].words.count <= 5 {
                headers.append(phrased[i][0].words.map(\.text).joined(separator: " "))
                values.append(DraftCell(words: phrased[i][1].words))
            } else if i + 1 < lines.count, line.words.count <= 4, FieldType.classify(text) == .text,
                      abs(lines[i + 1].box.minX - line.box.minX) < h, lines[i + 1].box.minY - line.box.maxY < h * 0.9,
                      phrased[i].count == 1 {
                headers.append(text)
                values.append(DraftCell(words: lines[i + 1].words))
                i += 1
            } else {
                other.append(text)
            }
            i += 1
        }
        var draft = DraftTable(kind: .form, headers: headers, headerTruncated: headers.map { _ in false },
                               rows: values.isEmpty ? [] : [values], columns: [], otherText: other, textHeight: h)
        nameColumns(&draft)
        return draft
    }

    static func cards(_ lines: [TextLine], h: Double) -> DraftTable {
        guard lines.count > 1 else { return plainLines(lines, h: h) }
        let gaps = zip(lines.dropFirst(), lines).map { $0.box.minY - $1.box.maxY }
        let sorted = gaps.sorted()
        let typical = sorted[sorted.count / 2]
        let split = max(typical * 1.8, h * 1.2)
        var blocks: [[TextLine]] = [[lines[0]]]
        for (i, line) in lines.dropFirst().enumerated() {
            if gaps[i] > split { blocks.append([line]) } else { blocks[blocks.count - 1].append(line) }
        }
        let width = blocks.map(\.count).max() ?? 1
        let rows: [[DraftCell]] = blocks.map { block in
            (0..<width).map { i in i < block.count ? DraftCell(words: block[i].words) : DraftCell(words: []) }
        }
        var draft = DraftTable(kind: .cards, headers: Array(repeating: "", count: width), headerTruncated: Array(repeating: false, count: width),
                               rows: rows, columns: [], otherText: [], textHeight: h)
        for i in 0..<width where FieldType.dominant(rows.map { $0[i].text }) == .text {
            draft.headers[i] = "Line \(i + 1)"
        }
        nameColumns(&draft)
        return draft
    }

    /// Fallback that never loses text: one row per line.
    static func plainLines(_ lines: [TextLine], h: Double) -> DraftTable {
        DraftTable(kind: .table, headers: ["Text"], headerTruncated: [false], rows: lines.map { [DraftCell(words: $0.words)] },
                   columns: [], otherText: [], textHeight: h)
    }

    static let totalWords = ["total", "subtotal", "sub-total", "tax", "vat", "tip", "discount", "balance", "amount due", "grand total", "change", "cash", "visa", "mastercard"]

    static func looksLikeReceipt(_ lines: [TextLine], table: DraftTable) -> Bool {
        let hasTotal = lines.contains { l in totalWords.contains { l.text.lowercased().hasPrefix($0) } }
        let moneyColumn = table.rows.isEmpty ? false : table.headers.indices.contains { col in
            let t = FieldType.dominant(table.rows.map { r in r[col].text })
            return t == .money || t == .number
        }
        return hasTotal && moneyColumn && table.headers.count <= 5
    }

    /// Line items plus the receipt's totals and date, repeated on every item row.
    static func receipt(_ table: DraftTable, lines: [TextLine]) -> DraftTable {
        var t = table
        t.kind = .receipt
        var items: [[DraftCell]] = []
        var summary: [(String, DraftCell)] = []
        for row in t.rows {
            let first = row.first?.text.lowercased() ?? ""
            if let key = totalWords.first(where: { first.hasPrefix($0) }) {
                let value = row.dropFirst().last(where: { !$0.words.isEmpty }) ?? DraftCell(words: [])
                summary.append((key.capitalized, value))
            } else {
                items.append(row)
            }
        }
        for line in lines where !line.words.isEmpty {
            let lower = line.text.lowercased()
            if let key = totalWords.first(where: { lower.hasPrefix($0) }), !summary.contains(where: { $0.0.lowercased() == key }) {
                let amount = line.words.last.map { DraftCell(words: [$0]) } ?? DraftCell(words: [])
                summary.append((key.capitalized, amount))
            }
        }
        if let dateLine = lines.first(where: { [.date, .dateTime].contains(FieldType.classify($0.text)) || $0.text.firstMatch(of: /\d{1,2}[\/.\-]\d{1,2}[\/.\-]\d{2,4}/) != nil }) {
            summary.insert(("Date", DraftCell(words: dateLine.words)), at: 0)
        }
        if let vendor = lines.first {
            summary.insert(("Vendor", DraftCell(words: vendor.words)), at: 0)
        }
        t.headers += summary.map(\.0)
        t.headerTruncated += summary.map { _ in false }
        t.rows = items.map { $0 + summary.map(\.1) }
        return t
    }
}
