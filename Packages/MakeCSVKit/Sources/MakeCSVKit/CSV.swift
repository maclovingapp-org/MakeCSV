import Foundation

public enum HeaderMatcher {
    /// "Phone Number", "phone_number" and " PHONE-NUMBER " all become "phonenumber".
    public static func normalize(_ header: String) -> String {
        Truncation.stripEllipsis(header)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// True when two headers name the same field. A truncated header ("Last Acti…") matches its full name.
    public static func matches(_ a: String, _ b: String) -> Bool {
        matches(a, normalized: normalize(a), b, normalized: normalize(b))
    }

    /// The same comparison with both names already normalized, for matching many columns.
    static func matches(_ a: String, normalized na: String, _ b: String, normalized nb: String) -> Bool {
        if na == nb { return !na.isEmpty }
        let aCut = a.hasSuffix("…"), bCut = b.hasSuffix("…")
        if aCut, na.count >= 3, nb.hasPrefix(na) { return true }
        if bCut, nb.count >= 3, na.hasPrefix(nb) { return true }
        return false
    }
}

public enum CSVEncoding: String, Sendable, Codable, CaseIterable, Identifiable {
    case utf8, utf8BOM
    public var id: String { rawValue }
    public var title: String { self == .utf8 ? "UTF-8" : "UTF-8 with BOM (Excel)" }
}

public struct CSVWriter {
    public var delimiter: Character = ","
    public var lineEnding = "\r\n"

    public init(delimiter: Character = ",") { self.delimiter = delimiter }

    public func field(_ value: String) -> String {
        var out: [UInt8] = []
        append(field: value, to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    public func record(_ fields: [String]) -> String {
        var out: [UInt8] = []
        append(record: fields, to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    public func append(record fields: [String], to out: inout [UInt8]) {
        for (i, value) in fields.enumerated() {
            if i > 0 { out.append(contentsOf: delimiter.utf8) }
            append(field: value, to: &out)
        }
        out.append(contentsOf: lineEnding.utf8)
    }

    /// Works on bytes, as readers do: Swift joins a comma or quote with a following accent into one Character,
    /// and comparing Characters would miss it.
    func append(field value: String, to out: inout [UInt8]) {
        let quote = UInt8(ascii: "\""), space = UInt8(ascii: " ")
        let separator = delimiter.asciiValue
        var value = value
        value.withUTF8 { bytes in
            guard let first = bytes.first, let last = bytes.last else { return }
            var needsQuotes = first == space || last == space
            var hasQuote = false
            for b in bytes {
                if b == quote { hasQuote = true }
                if b == separator || b == 0x0A || b == 0x0D { needsQuotes = true }
            }
            guard needsQuotes || hasQuote else { out.append(contentsOf: bytes); return }
            out.append(quote)
            if hasQuote {
                for b in bytes {
                    if b == quote { out.append(quote) }
                    out.append(b)
                }
            } else {
                out.append(contentsOf: bytes)
            }
            out.append(quote)
        }
    }

    public func document(headers: [String], rows: [[String]], encoding: CSVEncoding = .utf8) -> Data {
        var out: [UInt8] = encoding == .utf8BOM ? [0xEF, 0xBB, 0xBF] : []
        append(record: headers, to: &out)
        for row in rows { append(record: row, to: &out) }
        return Data(out)
    }
}

/// A streaming RFC 4180 reader for CSV files of any size. Keeps each record's original bytes so splitting
/// reproduces the file exactly. UTF-16 files (Excel's "Unicode Text") are converted to UTF-8 as they are read.
public final class CSVReader {
    public struct Record {
        public var fields: [String]
        /// The record's bytes as they are in the file, including its line ending.
        public var raw: Data
    }

    /// A record this long is a stray quote that swallows the rest of the file, not data. Without a limit, reading
    /// would load the whole file into memory.
    static let maxRecordBytes = 256 << 20

    public let url: URL
    public private(set) var delimiter: UInt8 = UInt8(ascii: ",")
    public private(set) var hasBOM = false
    private let handle: FileHandle
    private var buffer: [UInt8] = []
    private var position = 0
    private var eof = false
    private let chunkSize = 4 << 20

    private enum UTF16Order { case little, big }
    private var utf16: UTF16Order?
    /// Bytes of a UTF-16 character whose other half is in the next chunk.
    private var carry: [UInt8] = []

    /// The current record's fields, as offsets from its start. `quoted` fields still have their quotes.
    private struct FieldRange { var start: Int, end: Int, quoted: Bool }
    private var ranges: [FieldRange] = []
    private var recordStart = 0
    private var recordLength = 0

    public init(url: URL, delimiter: Character? = nil) throws {
        self.url = url
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw MakeCSVError.unreadableFile(url, error.localizedDescription)
        }
        try fill()
        if buffer.starts(with: [0xEF, 0xBB, 0xBF]) {
            hasBOM = true; position = 3
        } else if buffer.starts(with: [0xFF, 0xFE]) || buffer.starts(with: [0xFE, 0xFF]) {
            utf16 = buffer[0] == 0xFF ? .little : .big
            hasBOM = true
            let first = Array(buffer[2...])
            buffer = []
            appendUTF16(first)
        }
        if let delimiter, let ascii = delimiter.asciiValue {
            self.delimiter = ascii
        } else {
            self.delimiter = Self.sniff(buffer[position...])
        }
    }

    deinit { try? handle.close() }

    static func sniff(_ data: ArraySlice<UInt8>) -> UInt8 {
        // Count candidates in the first line, outside quotes. A tie goes to the first in this list.
        let candidates = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"), UInt8(ascii: "|")]
        var counts = [0, 0, 0, 0]
        var quoted = false
        for b in data.prefix(64 * 1024) {
            if b == UInt8(ascii: "\"") { quoted.toggle() }
            if !quoted, b == UInt8(ascii: "\n") { break }
            if !quoted, let i = candidates.firstIndex(of: b) { counts[i] += 1 }
        }
        let most = counts.max() ?? 0
        return most > 0 ? candidates[counts.firstIndex(of: most)!] : candidates[0]
    }

    /// Reads the next chunk. A read error is an error, never the end of the file: rows would be lost silently.
    private func fill() throws {
        guard !eof else { return }
        if position > 0 && position >= buffer.count / 2 {
            buffer.removeSubrange(0..<position)
            position = 0
        }
        let descriptor = handle.fileDescriptor
        var failure: Int32 = 0
        let chunk = [UInt8](unsafeUninitializedCapacity: chunkSize) { space, count in
            var n = 0
            repeat { n = read(descriptor, space.baseAddress!, chunkSize) } while n < 0 && errno == EINTR
            if n < 0 { failure = errno }
            count = max(0, n)
        }
        if failure != 0 { throw MakeCSVError.unreadableFile(url, String(cString: strerror(failure))) }
        if chunk.isEmpty { eof = true }
        if utf16 != nil { appendUTF16(chunk) } else { buffer.append(contentsOf: chunk) }
    }

    private func appendUTF16(_ chunk: [UInt8]) {
        let bytes = carry + chunk
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        for i in stride(from: 0, to: bytes.count - 1, by: 2) {
            let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
            units.append(utf16 == .little ? b << 8 | a : a << 8 | b)
        }
        carry = bytes.count % 2 == 1 ? [bytes[bytes.count - 1]] : []
        if !eof, let last = units.last, UTF16.isLeadSurrogate(last) {
            units.removeLast()
            carry = Array(bytes[(units.count * 2)...])
        }
        buffer.append(contentsOf: String(decoding: units, as: UTF16.self).utf8)
    }

    /// Finds the next record and its fields. False at the end of the file.
    private func advance() throws -> Bool {
        ranges.removeAll(keepingCapacity: true)
        let quote = UInt8(ascii: "\""), cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")
        let delimiter = self.delimiter
        var offset = 0, fieldStart = 0
        var quoted = false, wasQuoted = false
        while true {
            // Scan what is loaded; `offset` is where to go on after the next fill.
            let atEnd = eof
            let length: Int? = buffer.withUnsafeBufferPointer { all in
                let available = all.count - position
                guard available > 0 else { return nil }
                let b = all.baseAddress! + position
                while offset < available {
                    let c = b[offset]
                    if quoted {
                        if c == quote {
                            if offset + 1 >= available && !atEnd { return nil }
                            if offset + 1 < available && b[offset + 1] == quote { offset += 2; continue }
                            quoted = false
                        }
                        offset += 1
                    } else if c == quote && offset == fieldStart {
                        quoted = true; wasQuoted = true
                        offset += 1
                    } else if c == delimiter {
                        ranges.append(FieldRange(start: fieldStart, end: offset, quoted: wasQuoted))
                        offset += 1
                        fieldStart = offset; wasQuoted = false
                    } else if c == lf || c == cr {
                        if c == cr && offset + 1 >= available && !atEnd { return nil }
                        ranges.append(FieldRange(start: fieldStart, end: offset, quoted: wasQuoted))
                        return offset + (c == cr && offset + 1 < available && b[offset + 1] == lf ? 2 : 1)
                    } else {
                        offset += 1
                    }
                }
                return nil
            }
            if let length {
                recordStart = position
                recordLength = length
                position += length
                return true
            }
            if atEnd { break }
            if offset > Self.maxRecordBytes {
                throw MakeCSVError.invalidCSV("“\(url.lastPathComponent)” has a row longer than 256 MB, most likely because a quote is never closed.")
            }
            try fill()
        }
        if offset == 0 { return false }
        if quoted { throw MakeCSVError.invalidCSV("a quoted field in “\(url.lastPathComponent)” is never closed.") }
        ranges.append(FieldRange(start: fieldStart, end: offset, quoted: wasQuoted))
        recordStart = position
        recordLength = offset
        position += offset
        return true
    }

    private var currentFields: [String] {
        buffer.withUnsafeBufferPointer { all in
            ranges.map { r in
                let bytes = UnsafeBufferPointer(rebasing: all[(recordStart + r.start)..<(recordStart + r.end)])
                return r.quoted ? Self.decode(Self.unquote(bytes)) : Self.decode(bytes)
            }
        }
    }

    /// The next record, or nil at the end of the file.
    public func next() throws -> Record? {
        guard try advance() else { return nil }
        return Record(fields: currentFields, raw: Data(buffer[recordStart..<(recordStart + recordLength)]))
    }

    /// The next record's fields and its size in the file, without copying its bytes.
    func nextFields() throws -> (fields: [String], byteCount: Int)? {
        guard try advance() else { return nil }
        return (currentFields, recordLength)
    }

    /// The next record's bytes, without decoding its fields. Valid until the next call.
    func nextRaw() throws -> ArraySlice<UInt8>? {
        guard try advance() else { return nil }
        return buffer[recordStart..<(recordStart + recordLength)]
    }

    /// A quoted field's value: the quotes around it removed, doubled quotes halved, anything after it kept.
    private static func unquote(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        let quote = UInt8(ascii: "\"")
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 1
        while i < bytes.count {
            if bytes[i] == quote {
                guard i + 1 < bytes.count, bytes[i + 1] == quote else { i += 1; break }
                i += 1
            }
            out.append(bytes[i])
            i += 1
        }
        if i < bytes.count { out.append(contentsOf: bytes[i...]) }
        return out
    }

    static func decode(_ bytes: some Collection<UInt8>) -> String {
        if let s = String(validating: bytes, as: UTF8.self) { return s }
        let data = Data(bytes)
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// Reads a whole (small) file. For previews and tests.
    public static func readAll(_ url: URL) throws -> [[String]] {
        let reader = try CSVReader(url: url)
        var rows: [[String]] = []
        while let r = try reader.next() { rows.append(r.fields) }
        return rows
    }
}

// MARK: - Exporting a table

public enum ExportFormat: String, Sendable, Codable, CaseIterable, Identifiable {
    case csv, csvExcel, xlsx, json
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .csv: "CSV (UTF-8)"
        case .csvExcel: "CSV for Excel (UTF-8 with BOM)"
        case .xlsx: "Excel workbook (.xlsx)"
        case .json: "JSON"
        }
    }
    public var fileExtension: String {
        switch self {
        case .csv, .csvExcel: "csv"
        case .xlsx: "xlsx"
        case .json: "json"
        }
    }
}

public enum Exporter {
    public static func data(headers: [String], rows: [[String]], format: ExportFormat) throws -> Data {
        switch format {
        case .csv: return CSVWriter().document(headers: headers, rows: rows)
        case .csvExcel: return CSVWriter().document(headers: headers, rows: rows, encoding: .utf8BOM)
        case .json: return try json(headers: headers, rows: rows)
        case .xlsx: return try XLSXWriter.workbook(headers: headers, rows: rows)
        }
    }

    /// Tab-separated text, as spreadsheets (Google Sheets, Numbers, Excel) expect on the pasteboard. Fields with a
    /// tab, quote or line break are quoted like CSV so they stay in one cell.
    public static func tabSeparated(headers: [String], rows: [[String]]) -> String {
        func field(_ s: String) -> String {
            let needsQuotes = s.unicodeScalars.contains { $0 == "\t" || $0 == "\"" || $0 == "\n" || $0 == "\r" }
            return needsQuotes ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        let width = headers.count
        return ([headers] + rows).map { row in
            (0..<max(width, row.count)).map { $0 < row.count ? field(row[$0]) : "" }.joined(separator: "\t")
        }.joined(separator: "\n") + "\n"
    }

    /// An HTML table of plain text cells. Spreadsheets prefer it over tab-separated text when pasting, and it
    /// keeps line breaks inside cells.
    public static func htmlTable(headers: [String], rows: [[String]]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "\r\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
        }
        var out = "<meta charset=\"utf-8\"><table>\n<tr>" + headers.map { "<th>\(esc($0))</th>" }.joined() + "</tr>\n"
        for row in rows {
            out += "<tr>" + (0..<max(headers.count, row.count)).map { "<td>\(esc($0 < row.count ? row[$0] : ""))</td>" }.joined() + "</tr>\n"
        }
        return out + "</table>\n"
    }

    static func json(headers: [String], rows: [[String]]) throws -> Data {
        var keys: [String] = []
        // Every key must be unique: a reader keeps only one value of a repeated key.
        var used = Set<String>()
        let names = Set(headers)
        for h in headers {
            let base = h.isEmpty ? "column" : h
            var key = base
            var n = 2
            while used.contains(key) || (key != h && names.contains(key)) { key = "\(base) \(n)"; n += 1 }
            used.insert(key)
            keys.append(key)
        }
        var out = "[\n"
        let encoder = JSONEncoder()
        for (i, row) in rows.enumerated() {
            let pairs = keys.enumerated().map { idx, key -> String in
                let k = String(data: try! encoder.encode(key), encoding: .utf8)!
                let v = String(data: try! encoder.encode(idx < row.count ? row[idx] : ""), encoding: .utf8)!
                return "\(k): \(v)"
            }
            out += "  {" + pairs.joined(separator: ", ") + "}" + (i == rows.count - 1 ? "\n" : ",\n")
        }
        out += "]\n"
        return Data(out.utf8)
    }
}
