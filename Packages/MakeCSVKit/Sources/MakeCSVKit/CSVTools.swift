import Foundation

// MARK: - Combine

public struct CombineInput: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public var url: URL
    public var headers: [String]
    /// For each source column: the output column it goes to, or nil to drop it.
    public var mapping: [Int?]

    public init(url: URL, headers: [String], mapping: [Int?]) {
        self.url = url; self.headers = headers; self.mapping = mapping
    }
}

/// Where one source column goes in the combined file. Each choice has a fixed identity, so a menu showing them
/// keeps its selection when the mapping changes.
public enum ColumnTarget: Hashable, Sendable {
    case own, leaveOut, column(Int)
}

public struct CombinePlan: Sendable, Hashable {
    public var outputHeaders: [String]
    public var inputs: [CombineInput]
    public var removeDuplicateRows = false
    public var addSourceColumn = false

    /// Source columns that matched no other file's column by name. Shown to the user to map or drop.
    public var unmatched: [(file: Int, column: Int)] {
        guard inputs.count > 1 else { return [] }
        var filesUsing: [Int: Int] = [:]
        for input in inputs {
            for target in Set(input.mapping.compactMap { $0 }) { filesUsing[target, default: 0] += 1 }
        }
        var result: [(Int, Int)] = []
        for (f, input) in inputs.enumerated() {
            for (c, target) in input.mapping.enumerated() {
                if let target, filesUsing[target] == 1 { result.append((f, c)) }
            }
        }
        return result
    }

    /// The output column a source column gets when it keeps its own: the output column with its name.
    public func ownColumn(file f: Int, column c: Int) -> Int? {
        let name = HeaderMatcher.normalize(inputs[f].headers[c])
        return outputHeaders.indices.first { HeaderMatcher.normalize(outputHeaders[$0]) == name }
    }

    public func target(file f: Int, column c: Int) -> ColumnTarget {
        guard let mapped = inputs[f].mapping[c] else { return .leaveOut }
        return mapped == ownColumn(file: f, column: c) ? .own : .column(mapped)
    }

    public mutating func setTarget(_ target: ColumnTarget, file f: Int, column c: Int) {
        switch target {
        case .own: inputs[f].mapping[c] = ownColumn(file: f, column: c)
        case .leaveOut: inputs[f].mapping[c] = nil
        case .column(let i): inputs[f].mapping[c] = i
        }
    }

    /// Carries over what the user chose in an earlier plan for files that are in both: left-out columns, columns
    /// sent to another one, and the options.
    public func keepingChoices(from old: CombinePlan) -> CombinePlan {
        var plan = self
        plan.removeDuplicateRows = old.removeDuplicateRows
        plan.addSourceColumn = old.addSourceColumn
        let normalizedOutput = outputHeaders.map(HeaderMatcher.normalize)
        for f in plan.inputs.indices {
            guard let before = old.inputs.first(where: { $0.url == plan.inputs[f].url }),
                  before.headers == plan.inputs[f].headers else { continue }
            for (c, target) in before.mapping.enumerated() {
                guard let target else { plan.inputs[f].mapping[c] = nil; continue }
                let name = HeaderMatcher.normalize(old.outputHeaders[target])
                guard name != HeaderMatcher.normalize(before.headers[c]),
                      let now = normalizedOutput.firstIndex(of: name) else { continue }
                plan.inputs[f].mapping[c] = now
            }
        }
        return plan
    }

    public static func == (a: CombinePlan, b: CombinePlan) -> Bool {
        a.outputHeaders == b.outputHeaders && a.inputs == b.inputs && a.removeDuplicateRows == b.removeDuplicateRows && a.addSourceColumn == b.addSourceColumn
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(outputHeaders); hasher.combine(inputs) }
}

public enum Combiner {
    /// Reads each file's header row and matches columns by normalized name; new names become new output columns.
    public static func plan(for urls: [URL]) throws -> CombinePlan {
        var output: [String] = []
        var normalizedOutput: [String] = []
        var inputs: [CombineInput] = []
        for url in urls {
            let reader = try CSVReader(url: url)
            let headers = try reader.next()?.fields ?? []
            var mapping: [Int?] = []
            var usedInThisFile = Set<Int>()
            for h in headers {
                let name = HeaderMatcher.normalize(h)
                if let i = output.indices.first(where: {
                    !usedInThisFile.contains($0) && HeaderMatcher.matches(output[$0], normalized: normalizedOutput[$0], h, normalized: name)
                }) {
                    mapping.append(i)
                    usedInThisFile.insert(i)
                    if output[i].hasSuffix("…") && !h.hasSuffix("…") { output[i] = h; normalizedOutput[i] = name }
                } else {
                    output.append(h)
                    normalizedOutput.append(name)
                    mapping.append(output.count - 1)
                    usedInThisFile.insert(output.count - 1)
                }
            }
            inputs.append(CombineInput(url: url, headers: headers, mapping: mapping))
        }
        return CombinePlan(outputHeaders: output, inputs: inputs)
    }

    public struct Result: Sendable {
        public var rowsWritten: Int
        public var duplicatesRemoved: Int
        /// Values in rows that have more fields than their file's header row, so no column to go to.
        public var valuesWithoutColumn: Int
    }

    /// Streams every file into one output. Memory stays flat for files of any size (duplicate removal keeps a
    /// 64-bit hash per row). The output file is replaced only once everything is written, so it can be one of the
    /// inputs, and a failure leaves it as it was.
    public static func combine(_ plan: CombinePlan, to output: URL, encoding: CSVEncoding = .utf8,
                               progress: (@Sendable (Double) -> Void)? = nil) throws -> Result {
        // The system's replacement folder: a sandboxed app may not create files next to the output.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: output, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(output.lastPathComponent)
        try Data().write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        let writer = CSVWriter()
        if encoding == .utf8BOM { try handle.write(contentsOf: Data([0xEF, 0xBB, 0xBF])) }
        var headers = plan.outputHeaders
        let usedColumns = Set(plan.inputs.flatMap { $0.mapping.compactMap { $0 } })
        let liveColumns = headers.indices.filter { usedColumns.contains($0) }
        headers = liveColumns.map { headers[$0] }
        if plan.addSourceColumn { headers.append("Source file") }
        var pending: [UInt8] = []
        writer.append(record: headers, to: &pending)

        let totalBytes = plan.inputs.reduce(0.0) { $0 + Double((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var doneBytes = 0.0
        var seen = Set<Int>()
        var written = 0, duplicates = 0, withoutColumn = 0
        for input in plan.inputs {
            let reader = try CSVReader(url: input.url)
            _ = try reader.nextFields()
            let position = Dictionary(uniqueKeysWithValues: liveColumns.enumerated().map { ($1, $0) })
            let places = input.mapping.map { $0.flatMap { position[$0] } }
            while let (fields, byteCount) = try reader.nextFields() {
                doneBytes += Double(byteCount)
                if fields.count == 1 && fields[0].isEmpty { continue }
                var row = [String](repeating: "", count: liveColumns.count)
                for (c, value) in fields.enumerated() where !value.isEmpty {
                    if c >= places.count { withoutColumn += 1 } else if let p = places[c] { row[p] = value }
                }
                if plan.removeDuplicateRows {
                    guard seen.insert(row.hashValue).inserted else { duplicates += 1; continue }
                }
                if plan.addSourceColumn { row.append(input.url.lastPathComponent) }
                writer.append(record: row, to: &pending)
                written += 1
                if pending.count > 1 << 20 {
                    try handle.write(contentsOf: pending)
                    pending.removeAll(keepingCapacity: true)
                    if totalBytes > 0 { progress?(min(1, doneBytes / totalBytes)) }
                }
            }
        }
        try handle.write(contentsOf: pending)
        try handle.synchronize()
        try handle.close()
        if FileManager.default.fileExists(atPath: output.path) {
            _ = try FileManager.default.replaceItemAt(output, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: output)
        }
        progress?(1)
        return Result(rowsWritten: written, duplicatesRemoved: duplicates, valuesWithoutColumn: withoutColumn)
    }
}

// MARK: - Split

public enum SplitRule: Sendable, Hashable, Codable {
    /// Data rows per file (the header row is added to every file and not counted).
    case rows(Int)
    /// Largest file size in bytes, header included.
    case bytes(Int)
}

public enum Splitter {
    public struct Result: Sendable {
        public var files: [URL]
        public var rows: Int
    }

    /// Splits a CSV file of any size, streaming. Every part starts with the header row and keeps each record's
    /// original bytes, so joining the parts (minus repeated headers) gives back the original exactly.
    /// Never replaces a file: when the folder already has parts with this name, the new ones get another number.
    /// If anything fails, the parts written so far are removed.
    public static func split(_ input: URL, rule: SplitRule, into folder: URL, baseName: String? = nil,
                             progress: (@Sendable (Double) -> Void)? = nil) throws -> Result {
        let reader = try CSVReader(url: input)
        guard let header = try reader.nextRaw() else { throw MakeCSVError.invalidCSV("“\(input.lastPathComponent)” is empty.") }
        let prefix = partHeader(header, hasBOM: reader.hasBOM)
        let total = Double((try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        if case .bytes(let limit) = rule, limit <= prefix.count {
            throw MakeCSVError.invalidCSV("the size limit is smaller than the header row.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = try freeBaseName(baseName ?? input.deletingPathExtension().lastPathComponent, in: folder)

        var files: [URL] = []
        var handle: FileHandle?
        var buffer: [UInt8] = []
        var rowsInPart = 0, bytesInPart = 0, totalRows = 0, done = 0.0

        func flush() throws {
            if let handle, !buffer.isEmpty { try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
        }
        func startPart() throws {
            try flush()
            try handle?.close()
            handle = nil
            let url = folder.appendingPathComponent("\(base)-part-\(String(format: "%03d", files.count + 1)).csv")
            try Data().write(to: url, options: .withoutOverwriting)
            files.append(url)
            handle = try FileHandle(forWritingTo: url)
            buffer.append(contentsOf: prefix)
            rowsInPart = 0
            bytesInPart = prefix.count
        }

        do {
            try startPart()
            while let raw = try reader.nextRaw() {
                let ending = missingLineEnding(raw)
                if needsNewPart(rule, rows: rowsInPart, bytes: bytesInPart, adding: raw.count + ending.count) { try startPart() }
                buffer.append(contentsOf: raw)
                buffer.append(contentsOf: ending)
                rowsInPart += 1
                bytesInPart += raw.count + ending.count
                totalRows += 1
                done += Double(raw.count)
                if buffer.count > 1 << 20 {
                    try flush()
                    if total > 0 { progress?(min(1, done / total)) }
                }
            }
            try flush()
            try handle?.close()
        } catch {
            try? handle?.close()
            for url in files { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        progress?(1)
        return Result(files: files, rows: totalRows)
    }

    /// What every part starts with.
    private static func partHeader(_ header: ArraySlice<UInt8>, hasBOM: Bool) -> [UInt8] {
        (hasBOM ? [0xEF, 0xBB, 0xBF] : []) + header + missingLineEnding(header)
    }

    private static func missingLineEnding(_ raw: ArraySlice<UInt8>) -> [UInt8] {
        raw.last == 0x0A || raw.last == 0x0D ? [] : [0x0D, 0x0A]
    }

    private static func needsNewPart(_ rule: SplitRule, rows: Int, bytes: Int, adding: Int) -> Bool {
        switch rule {
        case .rows(let n): rows >= max(1, n)
        case .bytes(let limit): rows > 0 && bytes + adding > limit
        }
    }

    /// `base`, or `base 2`, `base 3`… when the folder already has parts with that name.
    private static func freeBaseName(_ base: String, in folder: URL) throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        func taken(_ name: String) -> Bool {
            names.contains { $0.range(of: "\(name)-part-", options: [.anchored, .caseInsensitive]) != nil }
        }
        var candidate = base
        var n = 2
        while taken(candidate) { candidate = "\(base) \(n)"; n += 1 }
        return candidate
    }

    /// How many parts a rule would make, without writing anything. For the preview in the Split view. Stops with
    /// CancellationError when its task is cancelled.
    public static func estimate(_ input: URL, rule: SplitRule) throws -> (rows: Int, parts: Int) {
        let reader = try CSVReader(url: input)
        guard let header = try reader.nextRaw() else { return (0, 0) }
        let prefix = partHeader(header, hasBOM: reader.hasBOM).count
        var rows = 0, parts = 1, inPart = 0, bytes = prefix
        while let raw = try reader.nextRaw() {
            if rows % 4096 == 0 { try Task.checkCancellation() }
            let size = raw.count + missingLineEnding(raw).count
            if needsNewPart(rule, rows: inPart, bytes: bytes, adding: size) { parts += 1; inPart = 0; bytes = prefix }
            inPart += 1
            bytes += size
            rows += 1
        }
        return (rows, rows == 0 ? 0 : parts)
    }
}
