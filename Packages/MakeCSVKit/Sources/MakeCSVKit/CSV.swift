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
        let na = normalize(a), nb = normalize(b)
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
        // "\r\n" is one Character in Swift, so check scalars for line breaks.
        let needsQuotes = value.contains(delimiter) || value.contains("\"")
            || value.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
            || value.hasPrefix(" ") || value.hasSuffix(" ")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public func record(_ fields: [String]) -> String {
        fields.map(field).joined(separator: String(delimiter)) + lineEnding
    }

    public func document(headers: [String], rows: [[String]], encoding: CSVEncoding = .utf8) -> Data {
        var s = record(headers)
        for row in rows { s += record(row) }
        var data = encoding == .utf8BOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(Data(s.utf8))
        return data
    }
}

/// A streaming RFC 4180 reader for CSV files of any size. Keeps each record's original bytes so splitting
/// reproduces the file exactly.
public final class CSVReader {
    public struct Record {
        public var fields: [String]
        /// The record's bytes as they are in the file, including its line ending.
        public var raw: Data
    }

    public let url: URL
    public private(set) var delimiter: UInt8 = UInt8(ascii: ",")
    public private(set) var hasBOM = false
    private let handle: FileHandle
    private var buffer = Data()
    private var position = 0
    private var eof = false
    private let chunkSize = 4 << 20

    public init(url: URL, delimiter: Character? = nil) throws {
        self.url = url
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw MakeCSVError.unreadableFile(url, error.localizedDescription)
        }
        fill()
        if buffer.starts(with: [0xEF, 0xBB, 0xBF]) { hasBOM = true; position = 3 }
        if let delimiter, let ascii = delimiter.asciiValue {
            self.delimiter = ascii
        } else {
            self.delimiter = Self.sniff(buffer[position...])
        }
    }

    deinit { try? handle.close() }

    static func sniff(_ data: Data) -> UInt8 {
        // Count candidates in the first line, outside quotes.
        var counts: [UInt8: Int] = [UInt8(ascii: ","): 0, UInt8(ascii: ";"): 0, UInt8(ascii: "\t"): 0, UInt8(ascii: "|"): 0]
        var quoted = false
        for b in data.prefix(64 * 1024) {
            if b == UInt8(ascii: "\"") { quoted.toggle() }
            if !quoted, b == UInt8(ascii: "\n") { break }
            if !quoted, counts[b] != nil { counts[b]! += 1 }
        }
        return counts.max { a, b in a.value < b.value || (a.value == b.value && b.key == UInt8(ascii: ",")) }.flatMap { $0.value > 0 ? $0.key : nil } ?? UInt8(ascii: ",")
    }

    private func fill() {
        guard !eof else { return }
        if position > 0 && position >= buffer.count / 2 {
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + position))
            position = 0
        }
        if let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty {
            buffer.append(chunk)
        } else {
            eof = true
        }
    }

    /// The next record, or nil at the end of the file.
    public func next() throws -> Record? {
        var fields: [String] = []
        var field = Data()
        var quoted = false
        var fieldStarted = false
        let quote = UInt8(ascii: "\""), cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")

        // Work in absolute offsets from `position`; re-read position after fills.
        var offset = 0
        func at(_ o: Int) -> UInt8? {
            while buffer.startIndex + position + o >= buffer.endIndex {
                if eof { return nil }
                fill()
            }
            return buffer[buffer.startIndex + position + o]
        }
        if at(0) == nil { return nil }
        while let b = at(offset) {
            if quoted {
                if b == quote {
                    if at(offset + 1) == quote {
                        field.append(quote); offset += 2; continue
                    }
                    quoted = false; offset += 1; continue
                }
                field.append(b); offset += 1; continue
            }
            if b == quote && !fieldStarted {
                quoted = true; fieldStarted = true; offset += 1; continue
            }
            if b == delimiter {
                fields.append(Self.decode(field)); field.removeAll(keepingCapacity: true); fieldStarted = false
                offset += 1; continue
            }
            if b == lf || b == cr {
                var end = offset + 1
                if b == cr, at(end) == lf { end += 1 }
                fields.append(Self.decode(field))
                let raw = buffer.subdata(in: (buffer.startIndex + position)..<(buffer.startIndex + position + end))
                position += end
                return Record(fields: fields, raw: raw)
            }
            field.append(b); fieldStarted = true; offset += 1
        }
        if quoted { throw MakeCSVError.invalidCSV("a quoted field in “\(url.lastPathComponent)” is never closed.") }
        fields.append(Self.decode(field))
        let raw = buffer.subdata(in: (buffer.startIndex + position)..<(buffer.startIndex + position + offset))
        position += offset
        return Record(fields: fields, raw: raw)
    }

    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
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
        var used: [String: Int] = [:]
        for h in headers {
            let base = h.isEmpty ? "column" : h
            let n = used[base, default: 0]
            used[base] = n + 1
            keys.append(n == 0 ? base : "\(base) \(n + 1)")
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
