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
        var result: [(Int, Int)] = []
        for (f, input) in inputs.enumerated() {
            for (c, target) in input.mapping.enumerated() {
                guard let target else { continue }
                let usedBy = inputs.filter { $0.mapping.contains(target) }.count
                if usedBy == 1, inputs.count > 1 { result.append((f, c)) }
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

    public static func == (a: CombinePlan, b: CombinePlan) -> Bool {
        a.outputHeaders == b.outputHeaders && a.inputs == b.inputs && a.removeDuplicateRows == b.removeDuplicateRows && a.addSourceColumn == b.addSourceColumn
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(outputHeaders); hasher.combine(inputs) }
}

public enum Combiner {
    /// Reads each file's header row and matches columns by normalized name; new names become new output columns.
    public static func plan(for urls: [URL]) throws -> CombinePlan {
        var output: [String] = []
        var inputs: [CombineInput] = []
        for url in urls {
            let reader = try CSVReader(url: url)
            let headers = try reader.next()?.fields ?? []
            var mapping: [Int?] = []
            var usedInThisFile = Set<Int>()
            for h in headers {
                if let i = output.indices.first(where: { !usedInThisFile.contains($0) && HeaderMatcher.matches(output[$0], h) }) {
                    mapping.append(i)
                    usedInThisFile.insert(i)
                    if output[i].hasSuffix("…") && !h.hasSuffix("…") { output[i] = h }
                } else {
                    output.append(h)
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
        try handle.write(contentsOf: Data(writer.record(headers).utf8))

        let totalBytes = plan.inputs.reduce(0.0) { $0 + Double((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var doneBytes = 0.0
        var seen = Set<Int>()
        var written = 0, duplicates = 0
        var pending = Data()
        for input in plan.inputs {
            let reader = try CSVReader(url: input.url)
            _ = try reader.next()
            let position = Dictionary(uniqueKeysWithValues: liveColumns.enumerated().map { ($1, $0) })
            while let record = try reader.next() {
                if record.fields.count == 1 && record.fields[0].isEmpty { continue }
                var row = [String](repeating: "", count: liveColumns.count)
                for (c, value) in record.fields.enumerated() where c < input.mapping.count {
                    if let target = input.mapping[c], let p = position[target] { row[p] = value }
                }
                if plan.removeDuplicateRows {
                    guard seen.insert(row.hashValue).inserted else { duplicates += 1; continue }
                }
                if plan.addSourceColumn { row.append(input.url.lastPathComponent) }
                pending.append(Data(writer.record(row).utf8))
                written += 1
                doneBytes += Double(record.raw.count)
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
        return Result(rowsWritten: written, duplicatesRemoved: duplicates)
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
    public static func split(_ input: URL, rule: SplitRule, into folder: URL, baseName: String? = nil,
                             progress: (@Sendable (Double) -> Void)? = nil) throws -> Result {
        let reader = try CSVReader(url: input)
        guard let header = try reader.next() else { throw MakeCSVError.invalidCSV("“\(input.lastPathComponent)” is empty.") }
        var headerBytes = header.raw
        if !(headerBytes.last == UInt8(ascii: "\n") || headerBytes.last == UInt8(ascii: "\r")) { headerBytes.append(contentsOf: [13, 10]) }
        let bom = reader.hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
        let base = baseName ?? input.deletingPathExtension().lastPathComponent
        let total = Double((try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        if case .bytes(let limit) = rule, limit <= bom.count + headerBytes.count {
            throw MakeCSVError.invalidCSV("the size limit is smaller than the header row.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var files: [URL] = []
        var handle: FileHandle?
        var buffer = Data()
        var rowsInPart = 0, bytesInPart = 0, totalRows = 0, done = 0.0

        func flush() throws {
            if let handle, !buffer.isEmpty { try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
        }
        func startPart() throws {
            try flush()
            try handle?.close()
            let url = folder.appendingPathComponent(String(format: "%@-part-%03d.csv", base, files.count + 1))
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
            files.append(url)
            buffer.append(bom)
            buffer.append(headerBytes)
            rowsInPart = 0
            bytesInPart = bom.count + headerBytes.count
        }

        try startPart()
        while var record = try reader.next() {
            if !(record.raw.last == UInt8(ascii: "\n") || record.raw.last == UInt8(ascii: "\r")) {
                if record.raw.isEmpty { break }
                record.raw.append(contentsOf: [13, 10])
            }
            let needsNew: Bool
            switch rule {
            case .rows(let n): needsNew = rowsInPart >= max(1, n)
            case .bytes(let limit): needsNew = rowsInPart > 0 && bytesInPart + record.raw.count > limit
            }
            if needsNew { try startPart() }
            buffer.append(record.raw)
            rowsInPart += 1
            bytesInPart += record.raw.count
            totalRows += 1
            done += Double(record.raw.count)
            if buffer.count > 1 << 20 {
                try flush()
                if total > 0 { progress?(min(1, done / total)) }
            }
        }
        try flush()
        try handle?.close()
        progress?(1)
        return Result(files: files, rows: totalRows)
    }

    /// How many parts a rule would make, without writing anything. For the preview in the Split view.
    public static func estimate(_ input: URL, rule: SplitRule) throws -> (rows: Int, parts: Int) {
        let reader = try CSVReader(url: input)
        guard let header = try reader.next() else { return (0, 0) }
        var rows = 0, parts = 1, inPart = 0, bytes = header.raw.count
        while let r = try reader.next() {
            if r.raw.isEmpty { break }
            switch rule {
            case .rows(let n):
                if inPart >= max(1, n) { parts += 1; inPart = 0 }
            case .bytes(let limit):
                if inPart > 0 && bytes + r.raw.count > limit { parts += 1; inPart = 0; bytes = header.raw.count }
            }
            inPart += 1
            bytes += r.raw.count
            rows += 1
        }
        return (rows, rows == 0 ? 0 : parts)
    }
}
