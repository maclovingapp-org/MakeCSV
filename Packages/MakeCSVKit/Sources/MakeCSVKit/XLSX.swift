import Compression
import Foundation

/// Writes a minimal, valid .xlsx workbook (Office Open XML) with inline strings. Tables longer than Excel's
/// row limit continue on further sheets.
public enum XLSXWriter {
    static let maxRows = 1_048_575

    public static func workbook(headers: [String], rows: [[String]]) throws -> Data {
        let chunks = stride(from: 0, to: max(rows.count, 1), by: maxRows).map { Array(rows[$0..<min(rows.count, $0 + maxRows)]) }
        var zip = ZipWriter()
        let sheetCount = chunks.count
        zip.add("[Content_Types].xml", contentTypes(sheetCount))
        zip.add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        let sheets = (1...sheetCount).map { "<sheet name=\"Sheet\($0)\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined()
        zip.add("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheets)</sheets></workbook>
        """)
        let rels = (1...sheetCount).map {
            "<Relationship Id=\"rId\($0)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>"
        }.joined() + "<Relationship Id=\"rId\(sheetCount + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        zip.add("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """)
        zip.add("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="12"/><name val="Calibri"/></font><font><b/><sz val="12"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs></styleSheet>
        """)
        for (i, chunk) in chunks.enumerated() {
            zip.add("xl/worksheets/sheet\(i + 1).xml", sheet(headers: headers, rows: chunk))
        }
        return try zip.finish()
    }

    static func contentTypes(_ sheets: Int) -> String {
        let overrides = (1...sheets).map {
            "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\(overrides)</Types>
        """
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1
        var s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(65 + r)!) + s
            n = (n - 1) / 26
        }
        return s
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                // XML 1.0 forbids most control characters and these two: Excel calls the whole workbook damaged.
                if scalar.value >= 0x20, scalar.value != 0xFFFE, scalar.value != 0xFFFF { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    static func sheet(headers: [String], rows: [[String]]) -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        s += "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><sheetData>"
        func row(_ index: Int, _ values: [String], style: Int) {
            s += "<row r=\"\(index)\">"
            for (c, v) in values.enumerated() where !v.isEmpty {
                let ref = columnName(c) + String(index)
                let space = v.first?.isWhitespace == true || v.last?.isWhitespace == true ? " xml:space=\"preserve\"" : ""
                s += "<c r=\"\(ref)\" t=\"inlineStr\"\(style > 0 ? " s=\"\(style)\"" : "")><is><t\(space)>\(escape(v))</t></is></c>"
            }
            s += "</row>"
        }
        row(1, headers, style: 1)
        for (i, r) in rows.enumerated() { row(i + 2, r, style: 0) }
        s += "</sheetData></worksheet>"
        return s
    }
}

/// A small ZIP writer (deflate via the Compression framework) for .xlsx files.
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    mutating func add(_ name: String, _ text: String) {
        let raw = Data(text.utf8)
        let crc = CRC32.checksum(raw)
        let compressed = Self.deflate(raw)
        let useDeflate = compressed != nil && compressed!.count < raw.count
        let stored = useDeflate ? compressed! : raw
        let nameData = Data(name.utf8)
        let offset = UInt32(body.count)

        var local = Data()
        local.le(UInt32(0x04034b50)); local.le(UInt16(20)); local.le(UInt16(0x0800))
        local.le(UInt16(useDeflate ? 8 : 0)); local.le(UInt16(0)); local.le(UInt16(0x21))
        local.le(crc); local.le(UInt32(stored.count)); local.le(UInt32(raw.count))
        local.le(UInt16(nameData.count)); local.le(UInt16(0))
        body.append(local); body.append(nameData); body.append(stored)

        var entry = Data()
        entry.le(UInt32(0x02014b50)); entry.le(UInt16(20)); entry.le(UInt16(20)); entry.le(UInt16(0x0800))
        entry.le(UInt16(useDeflate ? 8 : 0)); entry.le(UInt16(0)); entry.le(UInt16(0x21))
        entry.le(crc); entry.le(UInt32(stored.count)); entry.le(UInt32(raw.count))
        entry.le(UInt16(nameData.count)); entry.le(UInt16(0)); entry.le(UInt16(0)); entry.le(UInt16(0)); entry.le(UInt16(0))
        entry.le(UInt32(0)); entry.le(offset)
        central.append(entry); central.append(nameData)
        count += 1
    }

    func finish() throws -> Data {
        var out = body
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.le(UInt32(0x06054b50)); out.le(UInt16(0)); out.le(UInt16(0))
        out.le(count); out.le(count); out.le(UInt32(central.count)); out.le(centralOffset); out.le(UInt16(0))
        return out
    }

    /// Raw DEFLATE (COMPRESSION_ZLIB in Apple's Compression framework has no zlib header).
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 1024
        var out = Data(count: capacity)
        let size = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard size > 0 else { return nil }
        out.count = size
        return out
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { buf in
            for b in buf { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFFFFFF
    }
}

extension Data {
    mutating func le(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
