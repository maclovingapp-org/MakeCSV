import Foundation

/// What to do with many images. Chosen in the drop window.
public enum BatchOutput: String, Sendable, Codable, CaseIterable, Identifiable {
    /// One CSV per table layout: images with the same columns are merged in order, overlaps removed.
    case mergeSimilar
    /// One CSV per image.
    case perImage
    /// Recognize first, then show the groups and let the user decide.
    case ask

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .mergeSimilar: "Merge similar into one file"
        case .perImage: "One file per screenshot"
        case .ask: "Ask after reading"
        }
    }
    public var detail: String {
        switch self {
        case .mergeSimilar: "Screenshots with the same columns become one file, in order, without rows repeated where they overlap."
        case .perImage: "Every screenshot becomes its own file."
        case .ask: "MakeCSV shows the groups it found and you choose for each."
        }
    }
}

/// Images that share a table layout.
public struct TableGroup: Sendable, Identifiable {
    public var id: String { signature + "#" + String(memberIndexes.first ?? 0) }
    public var signature: String
    public var kind: LayoutKind
    public var headers: [String]
    /// Indexes into the batch's extractions, in batch order.
    public var memberIndexes: [Int]

    public init(signature: String, kind: LayoutKind, headers: [String], memberIndexes: [Int]) {
        self.signature = signature; self.kind = kind; self.headers = headers; self.memberIndexes = memberIndexes
    }
}

public struct MergeReport: Sendable, Hashable {
    public var overlapRowsRemoved = 0
    public var duplicateRowsRemoved = 0
    public var truncatedFilled = 0
    public init() {}
}

public enum BatchMerger {
    /// Groups tables by their normalized headers. Headers that differ only by truncation still match.
    public static func groups(_ tables: [ExtractedTable]) -> [TableGroup] {
        var groups: [TableGroup] = []
        for (i, t) in tables.enumerated() {
            if let g = groups.firstIndex(where: { sameLayout($0.headers, t.headers) && $0.kind == t.kind }) {
                groups[g].memberIndexes.append(i)
                // Prefer the fullest header names ("Last Activity" over "Last Acti…").
                for (c, h) in t.headers.enumerated() where c < groups[g].headers.count && groups[g].headers[c].hasSuffix("…") && !h.hasSuffix("…") {
                    groups[g].headers[c] = h
                }
            } else {
                groups.append(TableGroup(signature: t.signature, kind: t.kind, headers: t.headers, memberIndexes: [i]))
            }
        }
        return groups
    }

    static func sameLayout(_ a: [String], _ b: [String]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        let matching = zip(a, b).filter { x, y in
            HeaderMatcher.matches(x, y) || (x.hasPrefix("Column ") && y.hasPrefix("Column "))
        }.count
        return Double(matching) >= Double(a.count) * 0.8
    }

    /// Merges tables of one group: keeps order, removes rows repeated where consecutive screenshots overlap,
    /// optionally removes every exact duplicate, and completes cut-off values from other screenshots.
    public static func merge(_ tables: [ExtractedTable], sourceIndexes: [Int], removeAllDuplicates: Bool = false) -> (ExtractedTable, MergeReport) {
        var report = MergeReport()
        guard var merged = tables.first else { return (ExtractedTable(kind: .table, headers: [], rows: []), report) }
        merged.rows = merged.rows.map { var r = $0; r.sourceIndex = sourceIndexes[0]; return r }
        for (k, table) in tables.enumerated().dropFirst() {
            let rows = table.rows.map { var r = $0; r.sourceIndex = sourceIndexes[k]; return r }
            let overlap = overlapLength(merged.rows, rows)
            report.overlapRowsRemoved += overlap
            // Where rows overlap, keep the more complete reading of each cell.
            for i in 0..<overlap {
                let target = merged.rows.count - overlap + i
                merged.rows[target] = better(merged.rows[target], rows[i])
            }
            merged.rows += rows.dropFirst(overlap)
            merged.otherText += table.otherText.filter { !merged.otherText.contains($0) }
            for (c, h) in table.headers.enumerated() where c < merged.headers.count && merged.headers[c].hasSuffix("…") && !h.hasSuffix("…") {
                merged.headers[c] = h
            }
        }
        if removeAllDuplicates {
            var seen = Set<[String]>()
            let before = merged.rows.count
            merged.rows = merged.rows.filter { seen.insert(key($0)).inserted }
            report.duplicateRowsRemoved = before - merged.rows.count
        }
        report.truncatedFilled = fillTruncated(&merged)
        return (merged, report)
    }

    static func key(_ row: ExtractedRow) -> [String] {
        row.cells.map { Truncation.stripEllipsis($0.text).lowercased() }
    }

    /// Two rows are the same record when every cell agrees, allowing a cut-off value to match its full form.
    static func sameRow(_ a: ExtractedRow, _ b: ExtractedRow) -> Bool {
        guard a.cells.count == b.cells.count else { return false }
        var nonEmpty = 0
        for (x, y) in zip(a.cells, b.cells) {
            if !x.text.isEmpty || !y.text.isEmpty { nonEmpty += 1 }
            if !cellsAgree(x, y) { return false }
        }
        return nonEmpty > 0
    }

    static func cellsAgree(_ x: Cell, _ y: Cell) -> Bool {
        if x.text == y.text { return true }
        let a = Truncation.stripEllipsis(x.text), b = Truncation.stripEllipsis(y.text)
        if x.flags.contains(.truncated) && b.hasPrefix(a) { return true }
        if y.flags.contains(.truncated) && a.hasPrefix(b) { return true }
        // Uncertain cells may differ by a misread; don't let them break an otherwise identical row.
        if x.flags.contains(.uncertain) || y.flags.contains(.uncertain) {
            return a.count == b.count && zip(a, b).filter { $0 != $1 }.count <= 1
        }
        return false
    }

    /// Longest suffix of `a` that equals a prefix of `b`.
    static func overlapLength(_ a: [ExtractedRow], _ b: [ExtractedRow]) -> Int {
        let maxK = min(a.count, b.count)
        guard maxK > 0 else { return 0 }
        for k in stride(from: maxK, through: 1, by: -1) {
            var ok = true
            for i in 0..<k where !sameRow(a[a.count - k + i], b[i]) { ok = false; break }
            if ok { return k }
        }
        return 0
    }

    static func better(_ a: ExtractedRow, _ b: ExtractedRow) -> ExtractedRow {
        var out = a
        for i in out.cells.indices where i < b.cells.count {
            let x = a.cells[i], y = b.cells[i]
            let xScore = (x.flags.contains(.truncated) ? 0 : 2) + (x.flags.contains(.uncertain) ? 0 : 1)
            let yScore = (y.flags.contains(.truncated) ? 0 : 2) + (y.flags.contains(.uncertain) ? 0 : 1)
            if yScore > xScore { out.cells[i] = y }
        }
        return out
    }

    /// Completes cut-off values with the full value of the same record seen elsewhere. Returns how many were filled.
    static func fillTruncated(_ table: inout ExtractedTable) -> Int {
        // Identify a record by its most distinctive untruncated values (an email column if there is one).
        let width = table.headers.count
        let types = (0..<width).map { c in FieldType.dominant(table.rows.map { $0.cells[c].text }) }
        let keyColumns: [Int] = {
            if let e = types.firstIndex(of: .email) { return [e] }
            let candidates = (0..<width).filter { c in
                let values = table.rows.map { $0.cells[c] }.filter { !$0.text.isEmpty && !$0.flags.contains(.truncated) }
                return Set(values.map(\.text)).count >= max(2, values.count * 9 / 10)
            }
            return Array(candidates.prefix(2))
        }()
        guard !keyColumns.isEmpty else { return 0 }
        func recordKey(_ row: ExtractedRow) -> String? {
            let parts = keyColumns.map { row.cells[$0] }
            guard parts.allSatisfy({ !$0.text.isEmpty && !$0.flags.contains(.truncated) }) else { return nil }
            return parts.map { $0.text.lowercased() }.joined(separator: "\u{1F}")
        }
        var full: [String: [Int: String]] = [:]
        for row in table.rows {
            guard let k = recordKey(row) else { continue }
            for (c, cell) in row.cells.enumerated() where !cell.flags.contains(.truncated) && !cell.text.isEmpty {
                full[k, default: [:]][c] = cell.text
            }
        }
        // Full values by column, for values that are unique enough to complete without a key.
        var filled = 0
        for r in table.rows.indices {
            guard let k = recordKey(table.rows[r]), let known = full[k] else { continue }
            for c in table.rows[r].cells.indices where table.rows[r].cells[c].flags.contains(.truncated) {
                let visible = Truncation.prefix(table.rows[r].cells[c].text)
                if let value = known[c], value.hasPrefix(visible) {
                    table.rows[r].cells[c].alternatives.insert(table.rows[r].cells[c].text, at: 0)
                    table.rows[r].cells[c].text = value
                    table.rows[r].cells[c].flags.remove(.truncated)
                    table.rows[r].cells[c].flags.insert(.filledFromOtherImage)
                    filled += 1
                }
            }
        }
        return filled
    }
}

// MARK: - Field choices and templates

/// What the user decided for one detected field.
public struct FieldChoice: Sendable, Codable, Hashable, Identifiable {
    public var id: Int { index }
    public var index: Int
    public var detectedName: String
    public var keep: Bool
    public var name: String
    public var cleanup: Cleanup

    public init(index: Int, detectedName: String, keep: Bool = true, name: String? = nil, cleanup: Cleanup = []) {
        self.index = index; self.detectedName = detectedName; self.keep = keep; self.name = name ?? detectedName; self.cleanup = cleanup
    }
}

public struct FieldTemplate: Sendable, Codable, Hashable, Identifiable {
    public var id: String { signature }
    public var signature: String
    public var name: String
    public var fields: [FieldChoice]
    public var updated: Date

    public init(signature: String, name: String, fields: [FieldChoice], updated: Date = Date()) {
        self.signature = signature; self.name = name; self.fields = fields; self.updated = updated
    }

    /// Applies the template to detected headers: matching names keep their saved choice.
    public func choices(for headers: [String]) -> [FieldChoice] {
        headers.enumerated().map { i, h in
            if let saved = fields.first(where: { HeaderMatcher.matches($0.detectedName, h) }) {
                var c = saved
                c.index = i
                c.detectedName = h
                return c
            }
            return FieldChoice(index: i, detectedName: h)
        }
    }
}

/// Saved templates, stored as JSON.
public final class TemplateStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var cache: [String: FieldTemplate]

    public init(url: URL) {
        self.url = url
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url), let list = try? decoder.decode([FieldTemplate].self, from: data) {
            cache = Dictionary(list.map { ($0.signature, $0) }, uniquingKeysWith: { a, b in a.updated > b.updated ? a : b })
        } else {
            cache = [:]
        }
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MakeCSV", isDirectory: true).appendingPathComponent("Templates.json")
    }

    public var all: [FieldTemplate] {
        lock.withLock { cache.values.sorted { $0.updated > $1.updated } }
    }

    public func template(for signature: String) -> FieldTemplate? {
        lock.withLock { cache[signature] }
    }

    public func save(_ template: FieldTemplate) throws {
        try lock.withLock {
            cache[template.signature] = template
            try persist()
        }
    }

    public func remove(_ signature: String) throws {
        try lock.withLock {
            cache[signature] = nil
            try persist()
        }
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Array(cache.values)).write(to: url, options: .atomic)
    }
}

extension ExtractedTable {
    /// The values to export after field choices: kept columns, renamed, cleaned up.
    public func exportRows(choices: [FieldChoice]) -> (headers: [String], rows: [[String]]) {
        let kept = choices.filter(\.keep).sorted { $0.index < $1.index }
        let headers = kept.map(\.name)
        let rows = self.rows.map { row in
            kept.map { choice in
                choice.index < row.cells.count ? choice.cleanup.apply(to: row.cells[choice.index].text) : ""
            }
        }
        return (headers, rows)
    }
}
