import CoreGraphics
import Foundation

public struct ExtractionOptions: Sendable, Hashable {
    public var recognition = RecognitionOptions()
    public var layout: LayoutChoice = .automatic

    public init(recognition: RecognitionOptions = RecognitionOptions(), layout: LayoutChoice = .automatic) {
        self.recognition = recognition; self.layout = layout
    }
}

/// Reads one image into a table. Uses the GPU for scaling, the Neural Engine for text and every CPU core for the rest.
public enum Extractor {
    public static func extract(_ item: ImageItem, options: ExtractionOptions = ExtractionOptions()) async throws -> ImageExtraction {
        let start = Date()
        let image = try ImageLoader.load(item)
        let result = try await extract(image: image, url: item.url, pageIndex: item.pageIndex, options: options)
        return ImageExtraction(sourceURL: item.url, pageIndex: item.pageIndex, pixelSize: CGSize(width: image.width, height: image.height),
                               table: result.table, lines: result.lines, duration: Date().timeIntervalSince(start))
    }

    /// Pass scales. Vision reads best with text roughly 25–70 px tall: small text is enlarged, large text reduced.
    static func scales(textHeight h: Double, thoroughness: Thoroughness) -> [Double] {
        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }
        if h >= 44 {
            return thoroughness == .maximum ? [1, 0.7, 1.5] : [1, 0.7]
        }
        let mid = clamp(44 / h, 1.4, 4)
        let high = clamp(66 / h, mid + 0.6, 5)
        return thoroughness == .maximum ? [1, mid, high] : [1, mid]
    }

    /// Re-read sizes for cell verification, matched to the text size.
    static func verifyTargets(textHeight h: Double) -> (Double, Double) {
        h >= 44 ? (66, 40) : (56, 36)
    }

    public static func extract(image: CGImage, url: URL, pageIndex: Int = 0, options: ExtractionOptions) async throws -> (table: ExtractedTable, lines: [TextLine]) {
        var ro = options.recognition
        ro.autoLanguageEverywhere = true
        // Pass 0 at native size: finds the text and its size, which sets the other passes' scales.
        let first = try await Recognizer.read(image, scale: 1, pass: 0, options: ro, lineHeightHint: nil)
        guard !first.isEmpty else { throw MakeCSVError.nothingRecognized(url) }
        let heights = first.map(\.box.height).sorted()
        let textHeight = heights[heights.count / 2]
        let passScales = scales(textHeight: textHeight, thoroughness: ro.thoroughness)
        // Large text: automatic detection sometimes picks the wrong alphabet ("2021" → "202lł"), so only the last
        // pass and one re-read use it; the rest read in the Mac's preferred languages.
        ro.autoLanguageEverywhere = textHeight < 32
        let passOptions = ro

        var passes: [[RawWord]] = Array(repeating: [], count: passScales.count)
        passes[0] = first
        try await withThrowingTaskGroup(of: (Int, [RawWord]).self) { group in
            for (i, s) in passScales.enumerated().dropFirst() {
                // Small UI text reads best with automatic language detection; for large text it occasionally picks
                // the wrong alphabet, so only the last pass uses it there.
                let auto = i == passScales.count - 1 && passScales.count >= 3
                group.addTask { (i, try await Recognizer.read(image, scale: s, pass: i, options: passOptions, lineHeightHint: textHeight, autoLanguage: auto)) }
            }
            // Keep pass order fixed so results don't depend on which pass finishes first.
            for try await (i, p) in group { passes[i] = p }
        }

        let words = Voting.merge(passes, passCount: passScales.count)
        let draft = Layout.analyze(words: words, imageWidth: Double(image.width), choice: options.layout)
        let table = try await finish(draft, image: image, passCount: passScales.count, options: ro)
        return (table, Layout.lines(from: words))
    }

    // MARK: Cell verification

    static func finish(_ draft: DraftTable, image: CGImage, passCount: Int, options: RecognitionOptions) async throws -> ExtractedTable {
        let columnTypes = draft.headers.indices.map { i in FieldType.dominant(draft.rows.map { $0[i].text }) }
        let h = draft.textHeight

        struct Job: Sendable {
            var row: Int
            var col: Int
            var text: String
            var confidence: Double
            var alternatives: [String]
            var box: Box?
            var limit: ClosedRange<Double>?
            var type: FieldType
        }
        var jobs: [Job] = []
        for (r, row) in draft.rows.enumerated() {
            for (c, cell) in row.enumerated() {
                let conf = cell.words.map(\.confidence).min() ?? 1
                let alts = cell.words.count == 1 ? cell.words[0].alternatives : []
                jobs.append(Job(row: r, col: c, text: cell.text, confidence: conf, alternatives: alts, box: cell.box,
                                limit: c < draft.columns.count ? draft.columns[c] : nil, type: columnTypes[c]))
            }
        }

        var cells = draft.rows.map { $0.map { _ in Cell.empty } }
        let verifyAll = options.thoroughness == .maximum
        try await withThrowingTaskGroup(of: (Int, Int, Cell).self) { group in
            var next = 0
            func add() {
                let job = jobs[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    let cell = try await verify(job.text, confidence: job.confidence, alternatives: job.alternatives, box: job.box,
                                                limit: job.limit, type: job.type, image: image, textHeight: h,
                                                passCount: passCount, always: verifyAll, options: options)
                    return (job.row, job.col, cell)
                }
            }
            while next < jobs.count && next < Recognizer.concurrency * 2 { add() }
            while let (r, c, cell) = try await group.next() {
                cells[r][c] = cell
                if next < jobs.count { add() }
            }
        }

        // Empty cells with ink: placeholders Vision skips ("--") and anything it missed.
        if draft.rowBands.count == cells.count, draft.columns.count == columnTypes.count {
            try await withThrowingTaskGroup(of: (Int, Int, Cell?).self) { group in
                for r in cells.indices {
                    for c in cells[r].indices where cells[r][c].text.isEmpty {
                        let column = draft.columns[c], band = draft.rowBands[r]
                        group.addTask {
                            (r, c, try await Recovery.emptyCell(image: image, column: column, band: band, textHeight: h, options: options))
                        }
                    }
                }
                for try await (r, c, cell) in group {
                    if let cell { cells[r][c] = cell }
                }
            }
        }

        // Type-guided fixes: glued link icons, I/l in emails.
        for c in columnTypes.indices {
            let type = FieldType.dominant(cells.map { $0[c].text })
            for r in cells.indices where !cells[r][c].text.isEmpty {
                var cell = cells[r][c]
                if let fitted = Recovery.fitType(cell.text, type: type) {
                    cell.alternatives.insert(cell.text, at: 0)
                    cell.text = fitted
                }
                if type == .email { cell.text = Recovery.fixEmail(cell.text) }
                cells[r][c] = cell
            }
        }

        Recovery.stripLeadingJunk(&cells)
        Recovery.harmonizeVocabulary(&cells)
        Recovery.harmonizeShapes(&cells)
        flagTruncation(&cells, textHeight: h, image: image)
        var headers = draft.headers
        // One "…" for a cut-off header, however the reading ended it ("Contact ...", "Contact ...…").
        for i in headers.indices where (draft.headerTruncated.indices.contains(i) && draft.headerTruncated[i]) || Truncation.isClearlyTruncated(headers[i]) {
            headers[i] = Truncation.normalize(headers[i])
        }
        return ExtractedTable(kind: draft.kind, headers: headers, rows: cells.map { ExtractedRow(cells: $0, sourceIndex: 0) },
                              otherText: draft.otherText)
    }

    static func normalized(_ s: String) -> String {
        let collapsed = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Truncation.isClearlyTruncated(collapsed) ? Truncation.normalize(collapsed) : collapsed
    }

    /// The words of a cell re-read: inside the cell, left to right, without icons the crop caught on either side.
    static func cellWords(_ words: [RawWord], box: Box, textHeight h: Double) -> [String] {
        let inside = box.insetBy(dx: -h * 0.5, dy: -h * 0.5)
        var kept = words
            .filter { inside.minX <= $0.box.midX && $0.box.midX <= inside.maxX && inside.minY <= $0.box.midY && $0.box.midY <= inside.maxY }
            .sorted { $0.box.minX < $1.box.minX }
            .map { Word(text: $0.text, box: $0.box, confidence: 1) }
            .filter { !Layout.isGlyphNoise($0) }
        // Drop leading words that sit left of the cell (icons the crop caught).
        while kept.count > 1, kept[0].box.maxX < box.minX - h * 0.1 { kept.removeFirst() }
        if kept.count >= 2, let last = kept.last, last.text.count <= 2 {
            let without = kept.dropLast().map(\.text).joined(separator: " ")
            if [.email, .url, .phone].contains(FieldType.classify(without)) || last.box.minX > box.maxX - h * 0.1 {
                kept.removeLast()
            }
        }
        return kept.map(\.text)
    }

    static func verify(_ text: String, confidence: Double, alternatives: [String], box: Box?, limit: ClosedRange<Double>?,
                       type: FieldType, image: CGImage, textHeight h: Double, passCount: Int, always: Bool,
                       options: RecognitionOptions) async throws -> Cell {
        guard let box, !text.isEmpty else { return Cell(text: text, confidence: 1, box: box) }
        let needs = always || confidence < 0.999
        guard needs else { return Cell(text: text, confidence: confidence, box: box, alternatives: alternatives) }

        // Little padding on the left: icons and logos sit there.
        var crop = Box(x: box.minX - h * 0.15, y: box.minY - h * 0.4, width: box.width + h * 0.5, height: box.height + h * 0.8)
        if let limit {
            let lo = crop.minX
            let hi = min(crop.maxX, max(box.maxX, limit.upperBound) + h * 0.2)
            crop = Box(x: lo, y: crop.minY, width: hi - lo, height: crop.height)
        }
        crop = Box(x: max(0, crop.minX), y: max(0, crop.minY),
                   width: min(Double(image.width), crop.maxX) - max(0, crop.minX),
                   height: min(Double(image.height), crop.maxY) - max(0, crop.minY))

        func reading(target: Double, auto: Bool) async throws -> String {
            let words = try await Recognizer.readCrop(image, crop: crop, textHeight: box.height, targetHeight: target, options: options, autoLanguage: auto)
            return Layout.join(cellWords(words, box: box, textHeight: h))
        }

        func paddleReading(crop: Box, box: Box, textHeight h: Double, target: Double, options: RecognitionOptions) async throws -> String {
            let words = try await Recognizer.readCrop(image, crop: crop, textHeight: box.height, targetHeight: target, options: options)
            return normalized(Layout.join(cellWords(words, box: box, textHeight: h)))
        }

        let original = normalized(text)
        let targets = verifyTargets(textHeight: h)
        let first = normalized(try await reading(target: targets.0, auto: false))
        if first == original {
            let conf = (confidence * Double(passCount) + 1) / Double(passCount + 1)
            return Cell(text: original, confidence: max(conf, 0.75), box: box, alternatives: alternatives)
        }
        // Disagreement: a third reading at another size, then a majority vote with type checks for ties.
        let second = normalized(try await reading(target: targets.1, auto: true))
        var votes: [String: Int] = [:]
        // A re-read in another script than the original ("L." read as Arabic digits) is a misread.
        let originalForeign = FieldType.foreignCount(original)
        for v in [original, first, second] where !v.isEmpty && (FieldType.foreignCount(v) <= originalForeign || v == original) {
            votes[v, default: 0] += 1
        }
        let ranked = votes.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            let pa = FieldType.plausibility(a.key, expected: type), pb = FieldType.plausibility(b.key, expected: type)
            if pa != pb { return pa > pb }
            if (a.key == original) != (b.key == original) { return a.key == original }
            return a.key < b.key
        }
        guard !ranked.isEmpty else {
            return Cell(text: original, confidence: confidence * 0.5, flags: [.uncertain], box: box, alternatives: alternatives)
        }
        func settled(_ ranked: [(key: String, value: Int)]) -> Bool {
            guard let winner = ranked.first else { return false }
            let typedWin = type != .text && type != .empty && FieldType.classify(winner.key) == type
                && ranked.dropFirst().allSatisfy { FieldType.classify($0.key) != type }
            return (winner.value >= 2 && FieldType.oddness(winner.key) == 0) || typedWin
        }
        var final = ranked
        var voters = 3
        // Auto: Vision's readings didn't settle the cell, so PaddleOCR reads the same crop. Its reading only counts
        // when it matches one of Vision's; otherwise the cell stays flagged. Never a new value on its own.
        if options.engine == .auto, !settled(ranked) {
            var paddleOptions = options
            paddleOptions.engine = .paddle
            if let paddle = try? await paddleReading(crop: crop, box: box, textHeight: h, target: targets.0, options: paddleOptions),
               votes[paddle] != nil {
                votes[paddle, default: 0] += 1
                voters = 4
                final = votes.sorted { a, b in
                    if a.value != b.value { return a.value > b.value }
                    let pa = FieldType.plausibility(a.key, expected: type), pb = FieldType.plausibility(b.key, expected: type)
                    if pa != pb { return pa > pb }
                    if (a.key == original) != (b.key == original) { return a.key == original }
                    return a.key < b.key
                }
                // A tie that PaddleOCR only joined (2 against 2) is still a tie.
                if final.count > 1, final[0].value == final[1].value { final = ranked; voters = 3 }
            }
        }
        let winner = final[0]
        let others = Array(Set(final.dropFirst().map(\.key) + alternatives).subtracting([winner.key]))
        let conf = Double(winner.value) / Double(voters)
        var flags: Set<CellFlag> = []
        if !settled(final) { flags.insert(.uncertain) }
        return Cell(text: winner.key, confidence: flags.isEmpty ? max(conf, 0.67) : min(conf, 0.5), flags: flags, box: box, alternatives: others)
    }

    /// Flags cut-off values. Ambiguous endings ("Non-") count only in columns where clear ellipses also appear.
    static func flagTruncation(_ cells: inout [[Cell]], textHeight h: Double, image: CGImage? = nil) {
        guard let width = cells.first?.count else { return }
        for c in 0..<width {
            let values = cells.map { $0[c].text }
            let filled = values.filter { !$0.isEmpty }.count
            let clearRows = cells.indices.filter { Truncation.isClearlyTruncated(values[$0]) || values[$0].hasSuffix("…") }
            let columnTruncates = clearRows.count >= max(1, Int(Double(filled) * 0.1))
            // Where the column clips its text: the right edge most cut-off values reach.
            let cutRows = columnTruncates ? cells.indices.filter { Truncation.isPossiblyTruncated(values[$0]) || values[$0].hasSuffix("…") } : clearRows
            let edges = cutRows.compactMap { cells[$0][c].box?.maxX }.sorted()
            let clipEdge: Double? = edges.count >= max(2, filled / 3) ? edges[edges.count / 2] : nil
            for r in cells.indices {
                let t = cells[r][c].text
                guard !t.isEmpty else { continue }
                var truncated = t.hasSuffix("…") || Truncation.isClearlyTruncated(t) || (columnTruncates && Truncation.isPossiblyTruncated(t))
                // A value that reaches the clip edge is cut off even if the dots weren't read ("L" for "L..").
                // In a column where nearly everything is cut off, a value that stops just short of the edge is too:
                // the dots are often too small for Vision to box.
                let mostlyCut = Double(cutRows.count) >= Double(filled) * 0.7
                let reach = mostlyCut ? h * 1.4 : h * 0.6
                if !truncated, let clipEdge, let box = cells[r][c].box {
                    if let image, columnTruncates, hasEllipsisDots(image, after: box, until: clipEdge, textHeight: h) {
                        // The dots are on screen; Vision just didn't box them.
                        truncated = true
                    } else if box.maxX >= clipEdge - reach {
                        truncated = true
                        cells[r][c].flags.insert(.uncertain)
                    }
                }
                if truncated {
                    cells[r][c].text = t.hasSuffix("…") ? t : Truncation.normalize(t)
                    cells[r][c].flags.insert(.truncated)
                }
            }
        }
    }

    /// Small dot-shaped marks right after the text, in its lower half: an ellipsis.
    static func hasEllipsisDots(_ image: CGImage, after box: Box, until edge: Double, textHeight h: Double) -> Bool {
        let right = max(edge + h * 0.3, box.maxX + h * 0.9)
        let area = Box(x: box.maxX + 0.5, y: box.minY, width: right - box.maxX - 0.5, height: box.height)
        guard area.width > 1 else { return false }
        let blobs = Ink.blobs(in: image, rect: area, textHeight: h)
        let dots = blobs.filter { $0.box.width <= h * 0.35 && $0.box.height <= h * 0.35 && $0.box.midY > box.midY - h * 0.1 }
        return dots.count >= 2 || (dots.count == 1 && dots[0].box.width >= h * 0.25)
    }
}
